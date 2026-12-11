import Foundation
import SimRexCore

struct Undelivered: Error {
    let failure: ToolFailure
}

enum HostFailure {
    static let unreachableCode = "host_unreachable"
    static let connectionLostCode = "connection_lost"
    static let timedOutCode = "timed_out"
    static let notRunningCode = "not_running"

    static func meansNoHost(_ failure: ToolFailure) -> Bool {
        failure.code == unreachableCode || failure.code == connectionLostCode
    }

    static func oversized(_ bytes: Int) -> ToolFailure {
        ToolFailure("result_too_large", "the result is \(bytes) bytes and one frame carries at most \(LineFramer.maximumLineBytes)",
                    hint: "ask for less: a smaller max_width, limit or max_bytes")
    }

    static func oversizedArguments(_ method: String, bytes: Int) -> ToolFailure {
        ToolFailure("invalid", "the arguments of \(method) are \(bytes) bytes and one frame carries at most \(LineFramer.maximumLineBytes)",
                    hint: "pass a file path instead of inline data")
    }

    static func unknownMethod(_ method: String, known: [String]) -> ToolFailure {
        ToolFailure("unknown_method", "this host has no method named \(method)", hint: Suggestion.hint(for: method, among: known))
    }

    static func unknownTool(_ name: String, known: [String]) -> ToolFailure {
        ToolFailure("unknown_tool", "there is no tool named \(name)", hint: Suggestion.hint(for: name, among: known))
    }

    static func notServed(_ name: String) -> ToolFailure {
        ToolFailure("unavailable", "\(name) has no handler in this process", hint: "call it through the simrex command line or the simrex MCP server")
    }

    static let engineRestartHint = "call sim_status to see every engine; sim_down with policy keep followed by sim_up restarts them"

    static func engineDown(_ engine: String, reason: String) -> ToolFailure {
        ToolFailure("engine_down", "the \(engine) engine is down: \(reason)", hint: engineRestartHint)
    }

    static func timedOut(_ method: String, after limit: Duration, started: Bool) -> ToolFailure {
        started
            ? ToolFailure(timedOutCode, "\(method) did not finish within \(limit.brief) and was cancelled",
                          hint: "call sim_status to check the engines, then call \(method) again", retryable: true)
            : ToolFailure(timedOutCode, "\(method) waited \(limit.brief) for its turn and never started",
                          hint: "the host was busy with another tool or still starting its engines; call sim_status, then call \(method) again",
                          retryable: true)
    }

    static func abandoned(_ method: String) -> ToolFailure {
        ToolFailure("cancelled", "\(method) was cancelled because its client disconnected")
    }

    static func cancelled(_ method: String) -> ToolFailure {
        ToolFailure("cancelled", "\(method) was cancelled by its client")
    }

    static let busy = ToolFailure("busy", "the simulator host or this client has reached its pending request or byte limit",
                                  hint: "wait for earlier calls to finish or cancel them, then retry with fewer parallel calls or smaller arguments", retryable: true)

    static let humanControl = ToolFailure("human_control", "a person is using the simulator in a pane",
                                          hint: "wait for the gesture to finish, then call ui_describe before acting again", retryable: true)

    static func homeTooLong(_ socket: URL, allowed: Int) -> ToolFailure {
        ToolFailure("invalid", "SIMREX_HOME is too long: a host socket would be \(socket.path.utf8.count) bytes (\(socket.path)) and macOS allows \(allowed)",
                    hint: "set SIMREX_HOME to a shorter folder, then call sim_up again")
    }

    static func unreachable(_ socket: URL, detail: String) -> ToolFailure {
        ToolFailure(unreachableCode, "no host answers at \(socket.path): \(detail)", hint: "call sim_up", retryable: true)
    }

    static func connectionLost(_ socket: URL, reason: String) -> ToolFailure {
        ToolFailure(connectionLostCode, "the connection to the host at \(socket.path) closed: \(reason)",
                    hint: "call sim_up, then call the tool again", retryable: true)
    }

    static func interrupted(_ tool: String, on simulator: String) -> ToolFailure {
        ToolFailure(connectionLostCode, "the host of \(simulator) stopped while \(tool) was running, so \(tool) may or may not have been applied",
                    hint: "call sim_status to see that \(simulator) is still running and ui_describe to see what changed, before calling \(tool) again")
    }

    static let unreadableFrame = ToolFailure(
        "invalid_frame", "the host could not read a frame from this client and closed the connection: it was not one JSON object of wire version \(SimRex.wireVersion) on one line of at most \(LineFramer.maximumLineBytes) bytes",
        hint: "send hello first, then requests such as {\"t\":\"req\",\"p\":{\"id\":1,\"method\":\"sim_status\",\"params\":{}}}, each on its own line")

    static let outOfTurn = ToolFailure(
        "invalid_frame", "the host closed the connection: it expects exactly one hello, sent before any request",
        hint: "send {\"t\":\"hello\",\"p\":{\"name\":…,\"kind\":\"cli\",\"pid\":…,\"subscribe\":[],\"wire\":\(SimRex.wireVersion)}} once, wait for welcome, then send requests")

    static func noAnswer(_ operation: String, after limit: Duration) -> ToolFailure {
        ToolFailure(timedOutCode, "the host did not answer \(operation) within \(limit.brief)",
                    hint: "call sim_status; if that hangs too, call sim_down and then sim_up", retryable: true)
    }

    static func notRunning(_ name: String, detail: String) -> ToolFailure {
        ToolFailure(notRunningCode, "simulator \(name) is not running: \(detail)", hint: "call sim_up")
    }

    static func refused(_ said: String) -> ToolFailure {
        guard said.hasSuffix(")"), let hint = said.range(of: " (", options: .backwards) else {
            return ToolFailure(notRunningCode, said, hint: "call sim_up")
        }
        return ToolFailure(notRunningCode, String(said[..<hint.lowerBound]), hint: String(said[hint.upperBound...].dropLast()))
    }

    static func missingSim(_ tool: String) -> ToolFailure {
        ToolFailure("invalid", "\(tool) needs the 'sim' argument", hint: "pass the handle returned by sim_up or sim_list")
    }

    static func wireMismatch(host: Int, client: Int) -> ToolFailure {
        ToolFailure("wire_mismatch", "the host speaks wire version \(host) and this client speaks \(client)",
                    hint: "call sim_down with policy keep and then sim_up so both sides run the same simrex build")
    }

    static func unexpectedReply(_ operation: String) -> ToolFailure {
        ToolFailure("protocol", "the host answered \(operation) with the wrong kind of frame", hint: "call sim_down and then sim_up", retryable: true)
    }

    static func unencodable(_ what: String) -> ToolFailure {
        ToolFailure("internal", "\(what) could not be written as JSON", hint: "report this: a number in it is not finite")
    }
}

enum Suggestion {
    static func hint(for name: String, among known: [String]) -> String {
        let family = name.split(separator: "_").first.map { $0 + "_" } ?? name
        let related = known.filter { $0.hasPrefix(family) }
        let listed = (related.isEmpty ? known : related).sorted().prefix(12)
        return "call one of: " + listed.joined(separator: ", ")
    }
}

extension Duration {
    var brief: String {
        self < .seconds(1) ? "\(milliseconds) ms" : "\(Int(seconds.rounded())) s"
    }
}
