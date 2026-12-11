import SimRexCore
import Synchronization

final class ToolJob: Sendable {
    typealias Outcome = Result<JSONValue, ToolFailure>

    private enum Phase {
        case queued
        case running(Task<Void, Never>, CheckedContinuation<Void, Never>)
        case settled
    }

    private struct State {
        var phase = Phase.queued
        var timer: Task<Void, Never>?
    }

    private let call: ToolCall
    private let limit: Duration
    private let grace: Duration
    private let operation: ToolHandler
    private let report: @Sendable (Outcome) -> Void
    private let state = Mutex(State())

    init(call: ToolCall, limit: Duration, grace: Duration, operation: @escaping ToolHandler, report: @escaping @Sendable (Outcome) -> Void) {
        self.call = call
        self.limit = limit
        self.grace = grace
        self.operation = operation
        self.report = report
        state.withLock { state in
            state.timer = Task {
                try? await Task.sleep(for: limit)
                if !Task.isCancelled { self.expire() }
            }
        }
    }

    func run() async {
        await withCheckedContinuation { waiter in
            let started = state.withLock { state -> Bool in
                guard case .queued = state.phase else { return false }
                state.phase = .running(Task { await self.perform() }, waiter)
                return true
            }
            if !started { waiter.resume() }
        }
    }

    func abandon() {
        conclude(interrupting: true) { _ in .failure(HostFailure.abandoned(call.name)) }
    }

    func cancel() {
        conclude(interrupting: true) { _ in .failure(HostFailure.cancelled(call.name)) }
    }

    private func perform() async {
        let outcome: Outcome
        do {
            outcome = .success(try await operation(call))
        } catch {
            outcome = .failure(ToolFailure(error))
        }
        conclude(interrupting: false) { _ in outcome }
    }

    private func expire() {
        conclude(interrupting: true) { started in .failure(HostFailure.timedOut(call.name, after: limit, started: started)) }
    }

    private func conclude(interrupting: Bool, _ outcome: (Bool) -> Outcome) {
        let previous = state.withLock { state -> State? in
            if case .settled = state.phase { return nil }
            defer { state = State(phase: .settled) }
            return state
        }
        guard let previous else { return }
        previous.timer?.cancel()
        guard case .running(let work, let waiter) = previous.phase else {
            report(outcome(false))
            return
        }
        report(outcome(true))
        guard interrupting else {
            waiter.resume()
            return
        }
        work.cancel()
        Task { [grace] in
            _ = await Race.run(within: grace) { await work.value }
            waiter.resume()
        }
    }
}
