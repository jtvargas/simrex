import ArgumentParser
import SimRexCore

struct CallCommand: ToolCommand {
    static let configuration = CommandConfiguration(
        commandName: "call",
        abstract: "Call any tool by name with key=value arguments; `simrex tools` lists them.",
        discussion: "A value that parses as JSON is sent as JSON (limit=5, relaunch=true, features='[\"push\"]'); anything else, and every field the tool declares as a string, is sent as text.")

    @Argument(help: "Tool name, for example app_launch.")
    var tool: String

    @Argument(help: "Arguments as key=value.")
    var pairs: [String] = []

    @Option(help: "Arguments as one JSON object; key=value pairs are applied on top.")
    var args: String?

    @OptionGroup var output: OutputOptions

    var waiting: String? { ToolCatalog.spec(tool).flatMap { $0.timeout > .seconds(30) ? "calling \(tool)" : nil } }

    func validate() throws {
        _ = try request()
    }

    func request() throws -> ToolRequest {
        let schema = ToolCatalog.spec(tool)?.inputSchema["properties"] ?? .emptyObject
        let arguments = try CallArguments.parse(base: args, pairs: pairs, schema: schema)
        return ToolRequest(tool, arguments, reason: schema["reason"].isNull ? nil : arguments["reason"].stringValue)
    }

    func text(_ result: JSONValue) -> String { result.pretty }
}

enum CallArguments {
    static func parse(base: String?, pairs: [String], schema: JSONValue) throws -> JSONValue {
        var arguments = JSONValue.emptyObject
        if let base {
            guard let parsed = try? JSONValue.parse(base) else {
                throw ValidationError("--args is not valid JSON; pass one object, for example '{\"sim\":\"demo\"}'")
            }
            arguments = parsed
            guard arguments.objectValue != nil else { throw ValidationError("--args takes a JSON object, for example '{\"sim\":\"demo\"}'") }
        }
        for pair in pairs {
            guard let equals = pair.firstIndex(of: "="), equals != pair.startIndex else {
                throw ValidationError("arguments are key=value, not '\(pair)'")
            }
            let key = String(pair[..<equals])
            arguments[key] = value(String(pair[pair.index(after: equals)...]), declared: schema[key]["type"].stringValue)
        }
        return arguments
    }

    static func value(_ text: String, declared type: String?) -> JSONValue {
        guard type != "string", let parsed = try? JSONValue.parse(text) else { return .string(text) }
        return parsed
    }
}

struct ToolsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "tools", abstract: "List every tool with its arguments; optional ones are in brackets.")

    @OptionGroup var output: OutputOptions

    func run() {
        output.show(ToolsFormat.json(ToolCatalog.all), text: ToolsFormat.text)
    }
}
