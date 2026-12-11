import Foundation
import SimRexCore

enum LaunchState: Sendable, Equatable {
    enum Screen: String {
        case quiet, timeout, unknown
    }

    case ready(Screen)
    case launching
    case unverified
    case exited

    var readiness: String {
        switch self {
        case .ready: "ready"
        case .launching: "launching"
        case .unverified: "unverified"
        case .exited: "exited"
        }
    }

    var settled: String {
        switch self {
        case .ready(let screen): screen.rawValue
        case .launching: "timeout"
        case .unverified, .exited: "unknown"
        }
    }

    func hint(for pid: Int32) -> String? {
        switch self {
        case .ready(.quiet): nil
        case .ready(.timeout): "call ui_wait with no selector before reading the screen"
        case .ready(.unknown): "call ui_wait for an element you expect before acting"
        case .launching: "pid \(pid) did not come to the front; call ui_wait for an app element or check logs_query"
        case .unverified: "could not confirm pid \(pid) is in front; call ui_wait for an app element before acting"
        case .exited: "pid \(pid) exited during launch; check logs_query and logs_crashes for that pid"
        }
    }
}

struct LaunchSettle: Sendable {
    private static let window = Duration.milliseconds(150)
    private static let reaction = Duration.milliseconds(300)
    private static let visualBudget = Duration.milliseconds(750)
    private static let limit = Duration.seconds(10)
    private static let probeBudget = Duration.seconds(1)
    private static let probePause = Duration.milliseconds(100)

    let frontmost: (any FrontmostReporting)?
    let lastFrameAge: @Sendable () async -> Duration?

    func wait(for pid: Int32, deadline: Deadline) async throws -> LaunchState {
        let end = deadline.sooner(of: Self.limit)
        let grace = end.sooner(of: Self.reaction)
        var state = LaunchState.unverified
        while !end.expired {
            try Task.checkCancellation()
            if exited(pid) { return .exited }
            let front = await frontmost?.frontmostApp(deadline: end.sooner(of: Self.probeBudget)) ?? .unknown
            try Task.checkCancellation()
            if exited(pid) { return .exited }
            switch front {
            case .unknown:
                if !grace.expired { try await Task.sleep(until: grace.instant, clock: .continuous) }
                return exited(pid) ? .exited : .unverified
            case .app(let seen) where seen == Int(pid):
                if case .ready = state { return state }
                let measured = try await stillness(of: pid, until: end.sooner(of: Self.visualBudget))
                if exited(pid) { return .exited }
                state = .ready(measured)
            case .app, .none:
                state = .launching
                try await Task.sleep(for: min(Self.probePause, end.remaining))
            }
        }
        return exited(pid) ? .exited : state
    }

    private func exited(_ pid: Int32) -> Bool {
        kill(pid, 0) == -1 && errno == ESRCH
    }

    private func stillness(of pid: Int32, until end: Deadline) async throws -> LaunchState.Screen {
        try await Task.sleep(for: min(Self.reaction, end.remaining))
        while !exited(pid) {
            guard let age = await lastFrameAge() else { return .unknown }
            if age >= Self.window { return .quiet }
            let delay = Self.window - age
            guard delay <= end.remaining else { return .timeout }
            try await Task.sleep(for: delay)
        }
        return .unknown
    }
}
