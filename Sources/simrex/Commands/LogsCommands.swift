import ArgumentParser
import Foundation
import SimRexCore

struct LogsCommand: AsyncParsableCommand, SimScoped {
    enum Level: String, ExpressibleByArgument, CaseIterable {
        case debug
        case info
        case `default`
        case error
        case fault
    }

    private static let pollInterval = Duration.milliseconds(500)

    static let configuration = CommandConfiguration(
        commandName: "logs",
        abstract: "Read a simulator's log lines: those of the apps launched through SimRex, or of every process when none was launched or --all is given.")

    @Argument(help: "Simulator name or UDID. Omit to follow this project's logs.")
    var sim: String?

    @Flag(help: "Keep printing new lines until interrupted.")
    var follow = false

    @Option(help: "Minimum level: debug, info, default, error or fault.")
    var level: Level?

    @Option(parsing: .upToNextOption, help: "Only these processes (default: the apps launched through SimRex).")
    var process: [String] = []

    @Flag(help: "Every process, not only the apps launched through SimRex.")
    var all = false

    @Option(help: "Only lines whose message contains this text.")
    var contains: String?

    @Option(help: "Lines from the last N milliseconds instead of the newest ones.")
    var sinceMs: Int?

    @Option(help: "Maximum lines (default 100, at most 500).")
    var limit: Int?

    @OptionGroup var output: OutputOptions

    func run() async throws {
        let sim = try await ProjectTarget.resolve(self.sim)
        let named: JSONValue? = all ? .array([]) : process.isEmpty ? nil : JSONValue(process)
        let filters = JSONValue.fields([
            "sim": .string(sim), "level": level.map { .string($0.rawValue) }, "process": named,
            "contains": contains.map(JSONValue.string),
        ])
        let first = filters.merging(.fields(["since_ms": sinceMs.map { JSONValue($0) }, "limit": limit.map { JSONValue($0) }]))
        let follow = self.follow || (self.sim == nil && !output.json && isatty(STDOUT_FILENO) == 1)
        let output = self.output
        try await Composition.withClient { client in
            var page = try await Ticker.during(output.json ? nil : Waiting.label(for: sim)) {
                try await client.tools.call("logs_query", arguments: first, reason: nil)
            }
            guard follow else { return output.show(page) { LogsFormat.text($0, sim: sim) } }
            while true {
                let lines = output.json ? (page["lines"].arrayValue ?? []).map(\.serialized) : LogsFormat.lines(page)
                if !lines.isEmpty {
                    print(lines.joined(separator: "\n"))
                    fflush(stdout)
                }
                if page["more"].boolValue != true { try await Task.sleep(for: Self.pollInterval) }
                page = try await client.tools.call("logs_query", arguments: filters.merging(["cursor": page["next_cursor"]]), reason: nil)
            }
        }
    }
}

struct CrashesCommand: ToolCommand {
    static let configuration = CommandConfiguration(commandName: "crashes", abstract: "List the crash reports a simulator wrote, or print one.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @Option(help: "File name of one report to print.")
    var name: String?

    @OptionGroup var output: OutputOptions

    func request() -> ToolRequest {
        ToolRequest("logs_crashes", .fields(["sim": .string(sim), "name": name.map(JSONValue.string)]))
    }

    func text(_ result: JSONValue) -> String { LogsFormat.crashes(result, sim: sim) }
}
