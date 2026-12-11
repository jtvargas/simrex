import SimRexCore

struct ToolInvoker: Sendable {
    private static let maximumTextLength = 80_000
    private static let narrowingArguments = ["limit", "max_elements", "max_bytes"]

    private let dispatcher: any ToolDispatching
    private let specs: [String: ToolSpec]

    init(dispatcher: any ToolDispatching, tools: [ToolSpec]) {
        self.dispatcher = dispatcher
        self.specs = Dictionary(tools.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func isInterruptible(_ name: String) -> Bool {
        specs[name]?.scope != .fleet
    }

    func result(name: String, arguments: JSONValue) async -> JSONValue {
        guard let spec = specs[name] else {
            return failed(ToolFailure("unknown_tool", "no tool named '\(name.prefix(64))'", hint: "call tools/list to see the tools this server offers"))
        }
        let properties = spec.inputSchema["properties"].objectValue ?? [:]
        let reason = properties["reason"] == nil ? nil : arguments["reason"].stringValue
        do {
            return try completed(await dispatcher.call(name, arguments: arguments, reason: reason), name: name, properties: properties)
        } catch {
            return failed(guided(ToolFailure(error), by: spec))
        }
    }

    private func guided(_ failure: ToolFailure, by spec: ToolSpec) -> ToolFailure {
        guard failure.hint == nil else { return failure }
        var guided = failure
        switch failure.code {
        case "cancelled": break
        case "invalid": guided.hint = "\(spec.name) takes \(signature(of: spec))"
        default: guided.hint = spec.scope == .sim ? "call sim_status to check the simulator and its engines" : "call sim_list to see which simulators exist and their state"
        }
        return guided
    }

    private func signature(of spec: ToolSpec) -> String {
        let required = spec.inputSchema["required"].arrayValue?.compactMap(\.stringValue) ?? []
        let optional = (spec.inputSchema["properties"].objectValue ?? [:]).keys.filter { !required.contains($0) }.sorted()
        let described = [(required, "required"), (optional, "optional")].filter { !$0.0.isEmpty }.map { "\($0.0.joined(separator: ", ")) (\($0.1))" }
        return described.isEmpty ? "no arguments" : described.joined(separator: "; ")
    }

    private func completed(_ value: JSONValue, name: String, properties: [String: JSONValue]) throws -> JSONValue {
        var structured = value.objectValue ?? (value.isNull ? [:] : ["result": value])
        var content: [JSONValue] = []
        if let image = structured["image"], let data = image["data"].stringValue, let mime = image["mime"].stringValue {
            structured["image"] = nil
            content.append(["type": "image", "data": .string(data), "mimeType": .string(mime)])
        }
        let text = JSONValue.object(structured).serialized
        guard text.utf8.count <= Self.maximumTextLength else {
            throw ToolFailure("result_too_large", "\(name) returned \(text.utf8.count) characters; the most an agent can take in is \(Self.maximumTextLength)",
                              hint: narrowingHint(name: name, properties: properties))
        }
        content.append(["type": "text", "text": .string(text)])
        return ["resultType": "complete", "content": .array(content), "isError": false]
    }

    private func narrowingHint(name: String, properties: [String: JSONValue]) -> String {
        let available = Self.narrowingArguments.filter { properties[$0] != nil }
        guard !available.isEmpty else { return "call \(name) again with arguments that select less, and read the rest in further calls" }
        return "call \(name) again with a smaller \(available.joined(separator: " or "))"
    }

    private func failed(_ failure: ToolFailure) -> JSONValue {
        var error: JSONValue = ["code": .string(failure.code), "message": .string(failure.message), "retryable": .bool(failure.retryable)]
        if let hint = failure.hint { error["hint"] = .string(hint) }
        return ["resultType": "complete", "content": [["type": "text", "text": .string(JSONValue.object(["error": error]).serialized)]], "isError": true]
    }
}
