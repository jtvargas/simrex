import SimRexCore
import Synchronization

enum EngineState: String, Sendable {
    case starting
    case up
    case degraded
    case down
}

struct EngineHealth: Sendable {
    var state = EngineState.starting
    var rung = JSONValue.null
    var detail = ""
    var startFailure: String?
    var startMilliseconds: Int?
    var selfReported = false
}

final class EngineRoster: Sendable {
    private let health: Mutex<[String: EngineHealth]>

    init(names: [String]) {
        health = Mutex(Dictionary(names.map { ($0, EngineHealth()) }, uniquingKeysWith: { first, _ in first }))
    }

    func markStarted(_ name: String, after duration: Duration) -> EngineHealth? {
        health.withLock { health in
            guard var entry = health[name] else { return nil }
            if entry.state == .starting { entry.state = .up }
            entry.startMilliseconds = duration.milliseconds
            health[name] = entry
            return entry.selfReported ? nil : entry
        }
    }

    func markFailed(_ name: String, reason: String, after duration: Duration) {
        health.withLock { health in
            health[name] = EngineHealth(state: .down, detail: reason, startFailure: reason, startMilliseconds: duration.milliseconds)
        }
    }

    func record(_ report: JSONValue) {
        guard let name = report["engine"].stringValue else { return }
        health.withLock { health in
            guard var entry = health[name] else { return }
            if let state = report["state"].stringValue.flatMap(EngineState.init(rawValue:)) {
                entry.state = state
                if state != .down { entry.startFailure = nil }
            }
            entry.rung = report["rung"]
            entry.detail = report["detail"].stringValue ?? ""
            entry.selfReported = true
            health[name] = entry
        }
    }

    func startFailure(of name: String) -> String? {
        health.withLock { $0[name]?.startFailure }
    }

    func snapshot() -> [String: EngineHealth] {
        health.withLock { $0 }
    }
}
