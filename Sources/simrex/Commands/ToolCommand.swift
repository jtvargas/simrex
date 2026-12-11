import ArgumentParser
import SimRexCore

struct OutputOptions: ParsableArguments {
    @Flag(name: .long, help: "Print the raw result as JSON.")
    var json = false

    func show(_ result: JSONValue, text: (JSONValue) -> String) {
        print(json ? result.pretty : text(result))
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
    func succeeded(_ result: JSONValue) -> Bool
}

extension ToolCommand {
    var waiting: String? { nil }

    var interruption: Interrupt.Reaction? { nil }

    var hintSim: String? { (try? request())?.arguments["sim"].stringValue }

    func succeeded(_ result: JSONValue) -> Bool { true }

    func run() async throws {
        let request = try request()
        if let interruption { Interrupt.arm(interruption) }
        let result = try await Ticker.during(output.json ? nil : waiting ?? Waiting.label(for: request.arguments["sim"].stringValue)) {
            try await Composition.withClient { try await $0.tools.call(request.tool, arguments: request.arguments, reason: request.reason) }
        }
        output.show(result, text: text)
        if !succeeded(result) { throw ExitCode.failure }
    }
}

extension JSONValue {
    static func fields(_ pairs: KeyValuePairs<String, JSONValue?>) -> JSONValue {
        var object: [String: JSONValue] = [:]
        for (key, value) in pairs where value?.isNull == false { object[key] = value }
        return .object(object)
    }
}
