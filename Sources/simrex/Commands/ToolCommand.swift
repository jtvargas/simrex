import ArgumentParser
import SimRexCore

struct OutputOptions: ParsableArguments {
    @Flag(name: .long, help: "Print the raw result as JSON.")
    var json = false

    func show(_ result: JSONValue, text: (JSONValue) -> String) {
        print(json ? result.pretty : text(result))
    }

    func finish(_ result: JSONValue, tool: String, text: (JSONValue) -> String) throws {
        if let failure = ToolOutcome.failure(tool, in: result) {
            show(result.merging(["error": failure.json]), text: text)
            throw ExitCode.failure
        }
        show(result, text: text)
        if tool == "ui_wait", result["found"] == false || result["quiet"] == false { throw ExitCode.failure }
    }
}

struct ReasonOption: ParsableArguments {
    @Option(help: "Why this is done, in a few words; shown under the simulator screen.")
    var reason: String?
}

struct ToolRequest {
    let tool: String
    let arguments: JSONValue
    var reason: String?

    init(_ tool: String, _ arguments: JSONValue, reason: String? = nil) {
        self.tool = tool
        self.arguments = arguments
        self.reason = reason
    }
}

protocol SimScoped {
    var hintSim: String? { get }
}

enum Waiting {
    static func label(for sim: String?) -> String { sim.map { "waiting for \($0)" } ?? "working" }
}

extension LogsCommand { var hintSim: String? { sim } }
extension UIScreenshot { var hintSim: String? { sim } }
extension UpCommand: SimScoped { var hintSim: String? { name } }
extension DoctorCommand: SimScoped { var hintSim: String? { sim } }
extension SnapshotCommand: SimScoped { var hintSim: String? { sim } }
extension RestoreCommand: SimScoped { var hintSim: String? { sim } }

protocol ToolCommand: AsyncParsableCommand, SimScoped {
    var output: OutputOptions { get }
    var waiting: String? { get }
    var interruption: Interrupt.Reaction? { get }
    func request() throws -> ToolRequest
    func text(_ result: JSONValue) -> String
}

extension ToolCommand {
    var waiting: String? { nil }

    var interruption: Interrupt.Reaction? { nil }

    var hintSim: String? { (try? request())?.arguments["sim"].stringValue }

    func run() async throws {
        let request = try request()
        if let interruption { Interrupt.arm(interruption) }
        try await request.perform(output, waiting: waiting, text: text)
    }
}

extension ToolRequest {
    func perform(_ output: OutputOptions, waiting: String? = nil, text: (JSONValue) -> String) async throws {
        let notes = !output.json && tool == "app_build_run" ? [EventName.note] : []
        let result = try await Ticker.during(output.json ? nil : waiting ?? Waiting.label(for: arguments["sim"].stringValue)) {
            try await Composition.withClient(subscribe: notes) { try await $0.tools.call(tool, arguments: arguments, reason: reason) }
        }
        try output.finish(result, tool: tool, text: text)
    }
}

extension JSONValue {
    static func fields(_ pairs: KeyValuePairs<String, JSONValue?>) -> JSONValue {
        var object: [String: JSONValue] = [:]
        for (key, value) in pairs where value?.isNull == false { object[key] = value }
        return .object(object)
    }
}
