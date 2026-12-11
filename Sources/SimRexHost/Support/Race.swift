import Synchronization

final class Race<Output: Sendable>: Sendable {
    private struct State {
        var waiter: CheckedContinuation<Output?, Never>?
        var work: Task<Void, Never>?
        var timer: Task<Void, Never>?
        var finished = false
    }

    private let state = Mutex(State())

    static func run(within limit: Duration, _ operation: @escaping @Sendable () async -> Output) async -> Output? {
        let race = Race()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { race.start($0, limit: limit, operation) }
        } onCancel: {
            race.finish(nil)
        }
    }

    private func start(_ waiter: CheckedContinuation<Output?, Never>, limit: Duration, _ operation: @escaping @Sendable () async -> Output) {
        let alreadyFinished = state.withLock { state -> Bool in
            guard !state.finished else { return true }
            state.waiter = waiter
            state.work = Task { self.finish(await operation()) }
            state.timer = Task {
                try? await Task.sleep(for: limit)
                if !Task.isCancelled { self.finish(nil) }
            }
            return false
        }
        if alreadyFinished { waiter.resume(returning: nil) }
    }

    private func finish(_ output: Output?) {
        let settled = state.withLock { state -> State in
            defer { state = State(finished: true) }
            return state
        }
        settled.work?.cancel()
        settled.timer?.cancel()
        settled.waiter?.resume(returning: output)
    }
}
