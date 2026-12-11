import Foundation
import SimRexCore
import Synchronization

struct RestartBackoff: Sendable {
    static let delays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4)]
    static let healthyRun = Duration.seconds(10)

    static let exhausted = RestartBackoff(failures: delays.count)

    private var failures = 0

    init() {}

    private init(failures: Int) {
        self.failures = failures
    }

    mutating func next(afterRunning ran: Duration) -> Duration? {
        if ran >= Self.healthyRun { failures = 0 }
        guard failures < Self.delays.count else { return nil }
        defer { failures += 1 }
        return Self.delays[failures]
    }
}

enum EngineState: String, Sendable {
    case up
    case degraded
    case down
}

final class RungReporter: Sendable {
    static let engineName = "automation"

    private struct Report: Equatable {
        var rung: AutomationRung
        var state: EngineState
    }

    private let events: any EventSink
    private let last = Mutex(Report(rung: .down, state: .down))

    init(events: any EventSink) {
        self.events = events
    }

    var rung: AutomationRung { last.withLock { $0.rung } }

    func report(_ rung: AutomationRung, detail: String, recovering: Bool = false) {
        let state: EngineState = switch rung {
        case .grpc: .up
        case .cli: .degraded
        case .down: recovering ? .degraded : .down
        }
        let report = Report(rung: rung, state: state)
        let changed = last.withLock { current -> Bool in
            guard current != report else { return false }
            current = report
            return true
        }
        guard changed else { return }
        events.publish(HostEvent(EventName.engine, [
            "engine": .string(Self.engineName), "state": .string(state.rawValue), "rung": .string(rung.rawValue), "detail": .string(detail),
        ]))
    }
}
