import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2
import IdbProto
import Synchronization

final class QuiescenceMonitor: Sendable {
    typealias Service = Idb_CompanionService.Client<HTTP2ClientTransport.Posix>

    private enum Phase {
        case busy
        case settling
        case quiet
    }

    private struct State {
        var phase: Phase?
        var available = true
        var activity: UInt64 = 0
        var revision: UInt64 = 0
        var unquietSince: ContinuousClock.Instant?
        var waiters: [UInt64: CheckedContinuation<Void, Never>] = [:]
        var lastWaiter: UInt64 = 0
    }

    private struct Reading {
        let phase: Phase?
        let available: Bool
        let activity: UInt64
        let revision: UInt64
        let unquietSince: ContinuousClock.Instant?
    }

    private static let grace = Duration.milliseconds(500)
    private static let chronic = Duration.seconds(2)
    private static let steadyRetry = Duration.seconds(10)

    private let service: Service
    private let state = Mutex(State())
    private let stream = Mutex<Task<Void, Never>?>(nil)

    init(service: Service) {
        self.service = service
    }

    var quiet: Bool? {
        state.withLock { state in state.phase.map { $0 == .quiet } }
    }

    func start() {
        stream.withLock { task in
            guard task == nil else { return }
            task = Task { await self.follow() }
        }
    }

    func stop() async {
        let task = stream.withLock { task -> Task<Void, Never>? in
            defer { task = nil }
            return task
        }
        task?.cancel()
        await task?.value
    }

    func mark() -> QuietMark {
        QuietMark(activity: state.withLock { $0.activity })
    }

    func settle(after mark: QuietMark?, timeout: Duration) async -> Settled {
        let start = ContinuousClock.now
        while true {
            let reading = read()
            let elapsed = start.duration(to: .now)
            guard reading.available else { return .unknown }
            let graceOver = mark == nil || elapsed >= Self.grace
            if reading.phase == .quiet, graceOver { return .quiet }
            if elapsed >= timeout { return .timeout }
            let unchanged = mark.map { reading.activity == $0.activity } ?? false
            let stuck = unchanged && (reading.unquietSince.map { $0.duration(to: start) >= Self.chronic } ?? false)
            if stuck, graceOver { return .unknown }
            let limit = reading.phase == .quiet || stuck ? min(Self.grace, timeout) : timeout
            await change(after: reading.revision, within: limit - elapsed)
        }
    }

    private func follow() async {
        var backoff = RestartBackoff()
        while !Task.isCancelled {
            let started = ContinuousClock.now
            do {
                try await service.accessibility_quiescence(Idb_AccessibilityQuiescenceRequest()) { response in
                    for try await message in response.messages { self.apply(message) }
                }
            } catch {}
            let delay = backoff.next(afterRunning: started.duration(to: .now))
            update { $0.phase = nil; $0.unquietSince = nil; $0.available = delay != nil }
            guard !Task.isCancelled, (try? await Task.sleep(for: delay ?? Self.steadyRetry)) != nil else { break }
        }
        update { $0.phase = nil; $0.unquietSince = nil; $0.available = false }
    }

    private func apply(_ message: Idb_AccessibilityQuiescenceResponse) {
        switch message.event {
        case .state(let change):
            update { state in
                state.available = true
                switch change.state {
                case .quiet:
                    state.phase = .quiet
                    state.unquietSince = nil
                case .busy, .settling:
                    state.phase = change.state == .busy ? .busy : .settling
                    state.activity += 1
                    if state.unquietSince == nil { state.unquietSince = .now }
                case .unspecified, .UNRECOGNIZED:
                    state.phase = nil
                    state.unquietSince = nil
                }
            }
        case .targetChanged, .targetExited:
            update { state in
                state.available = true
                state.phase = nil
                state.unquietSince = nil
                state.activity += 1
            }
        case .touchesCompleted, nil:
            break
        }
    }

    private func update(_ change: (inout State) -> Void) {
        let woken = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            change(&state)
            state.revision += 1
            defer { state.waiters.removeAll(keepingCapacity: true) }
            return Array(state.waiters.values)
        }
        for waiter in woken { waiter.resume() }
    }

    private func read() -> Reading {
        state.withLock {
            Reading(phase: $0.phase, available: $0.available, activity: $0.activity, revision: $0.revision, unquietSince: $0.unquietSince)
        }
    }

    private func change(after revision: UInt64, within limit: Duration) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { _ = try? await Task.sleep(for: limit) }
            group.addTask { await self.nextRevision(after: revision) }
            await group.next()
            group.cancelAll()
        }
    }

    private func nextRevision(after revision: UInt64) async {
        let id = state.withLock { state -> UInt64 in
            state.lastWaiter += 1
            return state.lastWaiter
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let parked = state.withLock { state -> Bool in
                    guard state.revision == revision, !Task.isCancelled else { return false }
                    state.waiters[id] = continuation
                    return true
                }
                if !parked { continuation.resume() }
            }
        } onCancel: {
            state.withLock { $0.waiters.removeValue(forKey: id) }?.resume()
        }
    }
}
