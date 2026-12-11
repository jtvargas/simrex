import Synchronization

final class InFlightCalls: Sendable {
    enum Start {
        case started
        case duplicate
        case closed
    }

    private struct Call {
        let task: Task<Void, Never>
        let interruptible: Bool
    }

    private struct State {
        var answerable: [String: Int] = [:]
        var running: [Int: Call] = [:]
        var nextToken = 0
        var closed = false
    }

    private let state = Mutex(State())

    func begin(_ key: String, interruptible: Bool, _ operation: @escaping @Sendable () async -> Void) -> Start {
        state.withLock { state in
            guard !state.closed else { return .closed }
            guard state.answerable[key] == nil else { return .duplicate }
            let token = state.nextToken
            state.nextToken += 1
            state.answerable[key] = token
            let task = Task { [self] in
                await operation()
                finish(token)
            }
            state.running[token] = Call(task: task, interruptible: interruptible)
            return .started
        }
    }

    func claimAnswer(_ key: String) -> Bool {
        state.withLock { $0.answerable.removeValue(forKey: key) != nil }
    }

    func awaitsAnswer(_ key: String) -> Bool {
        state.withLock { $0.answerable[key] != nil }
    }

    func cancel(_ key: String) {
        let task = state.withLock { state -> Task<Void, Never>? in
            guard let token = state.answerable.removeValue(forKey: key), let call = state.running[token], call.interruptible else { return nil }
            state.running[token] = nil
            return call.task
        }
        task?.cancel()
    }

    func close() {
        let tasks = state.withLock { state -> [Task<Void, Never>] in
            state.closed = true
            state.answerable = [:]
            let interrupted = state.running.filter(\.value.interruptible)
            for token in interrupted.keys { state.running[token] = nil }
            return interrupted.values.map(\.task)
        }
        tasks.forEach { $0.cancel() }
    }

    func drain() async {
        while let task = state.withLock({ $0.running.values.first?.task }) {
            await task.value
        }
    }

    private func finish(_ token: Int) {
        state.withLock { $0.running[token] = nil }
    }
}
