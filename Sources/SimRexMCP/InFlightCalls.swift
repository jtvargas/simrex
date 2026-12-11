import Synchronization

final class InFlightCalls: Sendable {
    enum Start {
        case started
        case duplicate
        case busy
        case closed
    }

    private struct Call {
        let task: Task<Void, Never>
        let interruptible: Bool
        let bytes: Int
        var cancelled = false
    }

    private struct State {
        var answerable: [String: Int] = [:]
        var running: [Int: Call] = [:]
        var nextToken = 0
        var bytes = 0
        var closed = false
        var drains: [CheckedContinuation<Void, Never>] = []

        mutating func resumeIfDrained() {
            guard !drains.isEmpty, running.values.allSatisfy(\.cancelled) else { return }
            for drain in drains { drain.resume() }
            drains.removeAll()
        }
    }

    private let state = Mutex(State())
    private static let maximumCalls = 32
    private static let maximumBytes = 32 << 20

    var isClosed: Bool { state.withLock { $0.closed } }

    func begin(_ key: String, bytes: Int, interruptible: Bool, _ operation: @escaping @Sendable (Int) async -> Void) -> Start {
        state.withLock { state in
            guard !state.closed else { return .closed }
            guard state.answerable[key] == nil else { return .duplicate }
            guard state.running.count < Self.maximumCalls, state.bytes + bytes <= Self.maximumBytes else { return .busy }
            let token = state.nextToken
            state.nextToken += 1
            state.answerable[key] = token
            state.bytes += bytes
            let task = Task { [self] in
                if !Task.isCancelled { await operation(token) }
                finish(token)
            }
            state.running[token] = Call(task: task, interruptible: interruptible, bytes: bytes)
            return .started
        }
    }

    func claimAnswer(_ key: String, token: Int) -> Bool {
        state.withLock { state in
            guard state.answerable[key] == token else { return false }
            state.answerable[key] = nil
            return true
        }
    }

    func awaitsAnswer(_ key: String, token: Int) -> Bool {
        state.withLock { $0.answerable[key] == token }
    }

    func cancel(_ key: String) {
        let task = state.withLock { state -> Task<Void, Never>? in
            guard let token = state.answerable.removeValue(forKey: key), let call = state.running[token], call.interruptible else { return nil }
            state.running[token]?.cancelled = true
            state.resumeIfDrained()
            return call.task
        }
        task?.cancel()
    }

    func close() {
        let tasks = state.withLock { state -> [Task<Void, Never>] in
            guard !state.closed else { return [] }
            state.closed = true
            state.answerable = [:]
            var tasks: [Task<Void, Never>] = []
            for (token, call) in state.running where call.interruptible && !call.cancelled {
                state.running[token]?.cancelled = true
                tasks.append(call.task)
            }
            state.resumeIfDrained()
            return tasks
        }
        for task in tasks { task.cancel() }
    }

    func drain() async {
        await withCheckedContinuation { drain in
            state.withLock { state in
                state.drains.append(drain)
                state.resumeIfDrained()
            }
        }
    }

    private func finish(_ token: Int) {
        state.withLock { state in
            if let call = state.running.removeValue(forKey: token) { state.bytes -= call.bytes }
            state.resumeIfDrained()
        }
    }
}
