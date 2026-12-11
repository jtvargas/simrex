import Foundation
import SimRexCore

struct CLIBackend: AutomationBackend {
    private static let transportMarkers = ["Failed to connect to companion", "StreamTerminatedError", "ConnectionRefusedError", "Connection lost", "Connection reset"]
    private static let waitSlack = Duration.seconds(5)
    private static let treeKeys = TreeQuery.keys.flatMap { ["--key", $0] }

    let rung = AutomationRung.cli
    let quiet: Bool? = nil
    private let idb: String
    private let socket: String
    private let runner: any CommandRunning
    private let scratch: URL

    init(idb: String, socket: String, runner: any CommandRunning, scratch: URL) {
        self.idb = idb
        self.socket = socket
        self.runner = runner
        self.scratch = scratch
    }

    func tree(_ query: TreeQuery, deadline: Deadline) async throws -> Data {
        var arguments = ["ui", "describe-all", "--json", "--format", "complete", "--filter", query.interactableOnly ? "interactable" : "all"]
        arguments += query.deep ? ["--api", "axbridge"] : Self.treeKeys
        if let match = query.match, !match.isEmpty { arguments += ["--match=\(match)", "--match-key", query.matchKey.attribute] }
        return try await checked(arguments, deadline).stdout
    }

    func element(_ marker: Marker, deadline: Deadline) async throws -> Data {
        try await checked(["ui", "describe", "--json", "--format", "complete", "--api", "axbridge", "--match-key", marker.key.attribute, "--", marker.text], deadline).stdout
    }

    func hit(_ point: ScreenPoint, deadline: Deadline) async throws -> Data {
        try await checked(["ui", "describe-point", "--json", "--", Self.number(point.x), Self.number(point.y)], deadline).stdout
    }

    func waitForElement(_ marker: Marker, timeout: Duration, deadline: Deadline) async throws -> ElementWait {
        let output = try await run(["ui", "wait", "--json", "--match-key", marker.key.attribute, "--timeout", Self.number(timeout.seconds),
                                    "--poll-interval", "0.1", "--", marker.text], deadline.sooner(of: timeout + Self.waitSlack))
        guard let report = try? JSONValue.parse(output.stdout), let found = report["found"].boolValue else { throw Self.failure(output) }
        return found ? .found : .timedOut(seen: report["diagnostics"]["unmatched_values"].arrayValue?.compactMap(\.stringValue) ?? [])
    }

    func press(_ marker: Marker, deadline: Deadline) async throws {
        try await checked(["ui", "tap", "--match-key", marker.key.attribute, "--", marker.text], deadline)
    }

    func setValue(_ value: String, on target: ElementTarget, deadline: Deadline) async throws {
        switch target {
        case .marker(let marker):
            try await checked(["ui", "set-value", "--value=\(value)", "--match-key", marker.key.attribute, "--", marker.text], deadline)
        case .point(let point):
            try await checked(["ui", "set-value", "--value=\(value)", "--", Self.number(point.x), Self.number(point.y)], deadline)
        }
    }

    func perform(_ gesture: Gesture, deadline: Deadline) async throws {
        switch gesture {
        case .tap(let point, let hold):
            let duration = hold > .zero ? ["--duration", Self.number(hold.seconds)] : []
            try await checked(["ui", "tap"] + duration + ["--", Self.number(point.x), Self.number(point.y)], deadline)
        case .swipe(let start, let end, let duration):
            try await checked(["ui", "swipe", "--duration", Self.number(duration.seconds), "--",
                               Self.number(start.x), Self.number(start.y), Self.number(end.x), Self.number(end.y)], deadline)
        case .text(let text):
            try await checked(["ui", "text", "--", text], deadline)
        case .key(let usage):
            try await checked(["ui", "key", "--", String(usage)], deadline)
        case .button(let button):
            try await checked(["ui", "button", button.rawValue], deadline)
        }
    }

    func screenshot(_ query: ScreenshotQuery, deadline: Deadline) async throws -> Screenshot {
        let file = scratch.appendingPathComponent("screenshot-\(UUID().uuidString).\(query.format.rawValue)")
        defer { try? FileManager.default.removeItem(at: file) }
        let quality = query.format == .jpeg ? ["--compression-quality", Self.number(ScreenshotQuery.jpegQuality)] : []
        let output = try await checked(["screenshot", "--json", "--format", query.format.rawValue] + quality + ["--max-width", String(query.maxWidth), "--", file.path], deadline)
        guard let report = try? JSONValue.parse(output.stdout), let width = report["width"].intValue, let height = report["height"].intValue,
              let data = try? Data(contentsOf: file) else {
            throw AutomationFailure.companion("idb screenshot did not produce an image")
        }
        return Screenshot(data: data, format: query.format, width: width, height: height, scale: report["screen_scale"].doubleValue ?? 0)
    }

    func quietMark() -> QuietMark? { nil }

    func settle(after mark: QuietMark?, timeout: Duration) async -> Settled {
        let seconds = max(timeout.seconds, 0.1)
        guard let output = try? await run(["ui", "quiet", "--json", "--", Self.number(seconds)], .after(timeout + Self.waitSlack)) else { return .unknown }
        if output.succeeded { return .quiet }
        return output.text.contains("\"timed_out\"") ? .timeout : .unknown
    }

    @discardableResult
    private func checked(_ arguments: [String], _ deadline: Deadline) async throws -> CommandOutput {
        let output = try await run(arguments, deadline)
        guard output.succeeded else { throw Self.failure(output) }
        return output
    }

    private func run(_ arguments: [String], _ deadline: Deadline) async throws -> CommandOutput {
        try await runner.run(Command(idb, ["--companion", socket] + arguments), deadline: deadline)
    }

    private static func failure(_ output: CommandOutput) -> any Error {
        let text = output.errorText.isEmpty ? output.trimmed : output.errorText
        let summary = text.split(separator: "\n").last.map(String.init) ?? text
        return transportMarkers.contains(where: text.contains) ? BackendFault.transport(summary) : AutomationFailure.companion(summary)
    }

    private static func number(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int64(value)) : String(value)
    }
}

private extension MatchKey {
    var attribute: String {
        switch self {
        case .id: "AXUniqueId"
        case .label: "AXLabel"
        case .value: "AXValue"
        }
    }
}
