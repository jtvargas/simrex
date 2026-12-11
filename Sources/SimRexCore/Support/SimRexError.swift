import Foundation

public enum SimRexError: Error, Sendable, Equatable {
    case timedOut(String)
    case commandFailed(command: String, status: Int32, detail: String)
    case launchFailed(command: String, detail: String)
    case notFound(String)
    case invalid(String)
    case unavailable(String)
    case conflict(String)
    case leftovers([String])
}

extension SimRexError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .timedOut(let operation): "timed out: \(operation)"
        case .commandFailed(let command, let status, let detail):
            detail.isEmpty ? "\(command) exited \(status)" : "\(command) exited \(status): \(detail)"
        case .launchFailed(let command, let detail): "could not start \(command): \(detail)"
        case .notFound(let what): "not found: \(what)"
        case .invalid(let what): "invalid: \(what)"
        case .unavailable(let what): "unavailable: \(what)"
        case .conflict(let what): "conflict: \(what)"
        case .leftovers(let paths): "leftovers remain: \(paths.joined(separator: ", "))"
        }
    }

    public var code: String {
        switch self {
        case .timedOut: "timed_out"
        case .commandFailed: "command_failed"
        case .launchFailed: "launch_failed"
        case .notFound: "not_found"
        case .invalid: "invalid"
        case .unavailable: "unavailable"
        case .conflict: "conflict"
        case .leftovers: "leftovers"
        }
    }
}
