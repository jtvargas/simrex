import Foundation

struct ArgumentFailure {
    private enum Step {
        case field(String)
        case item(Int)
    }

    private static let shownCharacters = 60

    private let tool: String?
    private let steps: [Step]
    private let schema: JSONValue
    private let received: JSONValue

    static func describe(_ error: DecodingError, arguments: JSONValue, tool: String?) -> ToolFailure {
        switch error {
        case .keyNotFound(let key, let context):
            return ArgumentFailure(context.codingPath + [key], arguments, tool).missing
        case .typeMismatch(let type, let context):
            return ArgumentFailure(context.codingPath, arguments, tool).mistyped(expecting: type)
        case .valueNotFound(let type, let context):
            return ArgumentFailure(context.codingPath, arguments, tool).mistyped(expecting: type)
        case .dataCorrupted(let context):
            return ArgumentFailure(context.codingPath, arguments, tool).unusable
        @unknown default:
            return ToolFailure("invalid", "the arguments do not match what \(tool ?? "this call") takes", hint: "check each argument against the tool's schema")
        }
    }

    private init(_ path: [any CodingKey], _ arguments: JSONValue, _ tool: String?) {
        self.tool = tool
        steps = path.map { key in key.intValue.map(Step.item) ?? .field(key.stringValue) }
        var schema = tool.flatMap(ToolCatalog.spec)?.inputSchema ?? .null
        var received = arguments
        for step in steps {
            switch step {
            case .field(let name):
                schema = schema["properties"][name]
                received = received[name]
            case .item(let index):
                schema = schema["items"]
                received = received.arrayValue.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? .null
            }
        }
        self.schema = schema
        self.received = received
    }

    private var name: String {
        steps.reduce(into: "") { name, step in
            switch step {
            case .field(let field): name += name.isEmpty ? field : ".\(field)"
            case .item(let index): name += "[\(index)]"
            }
        }
    }

    private var subject: String {
        steps.isEmpty ? "the arguments\(tool.map { " of \($0)" } ?? "")" : "'\(name)'"
    }

    private var allowed: [String]? {
        schema["enum"].arrayValue?.compactMap(\.stringValue)
    }

    private var purpose: String? {
        schema["description"].stringValue.map { "\(name): \($0)" }
    }

    private var missing: ToolFailure {
        let kind = schema["type"].stringValue.flatMap(Self.phrase).map { ", \($0)" } ?? ""
        return ToolFailure("invalid", "\(tool ?? "this call") needs '\(name)'\(kind)", hint: guidance(fallback: "add '\(name)' and call again"))
    }

    private var unusable: ToolFailure {
        guard let allowed else {
            return ToolFailure("invalid", "\(subject) cannot be \(Self.show(received))", hint: guidance(fallback: "check \(subject) against the tool's schema"))
        }
        return ToolFailure("invalid", "\(subject) must be one of \(allowed.joined(separator: ", ")), not \(Self.show(received))",
                           hint: "use one of: \(allowed.joined(separator: ", "))")
    }

    private func mistyped(expecting type: Any.Type) -> ToolFailure {
        if !received.isNull, allowed != nil { return unusable }
        let expected = schema["type"].stringValue.flatMap(Self.phrase) ?? Self.phrase(for: type)
        return ToolFailure("invalid", "\(subject) must be \(expected), not \(Self.show(received))", hint: guidance(fallback: "pass \(subject) as \(expected)"))
    }

    private func guidance(fallback: String) -> String {
        guard let purpose else { return fallback }
        return allowed.map { "\(purpose); one of: \($0.joined(separator: ", "))" } ?? purpose
    }

    private static func phrase(_ schemaType: String) -> String? {
        switch schemaType {
        case "string": "a string"
        case "integer": "an integer"
        case "number": "a number"
        case "boolean": "true or false"
        case "array": "an array"
        case "object": "an object"
        default: nil
        }
    }

    private static func phrase(for type: Any.Type) -> String {
        switch type {
        case is String.Type: "a string"
        case is Bool.Type: "true or false"
        case is Int.Type, is Int32.Type, is Int64.Type, is UInt.Type, is UInt32.Type, is UInt64.Type: "an integer"
        case is Double.Type, is Float.Type: "a number"
        default: String(describing: type).hasPrefix("Array<") ? "an array" : "an object"
        }
    }

    private static func show(_ value: JSONValue) -> String {
        switch value {
        case .null: return "missing or null"
        case .bool(let flag): return flag ? "true" : "false"
        case .number: return "the number \(value.serialized)"
        case .string(let text): return "the string \"\(text.count > shownCharacters ? text.prefix(shownCharacters) + "…" : text)\""
        case .array: return "an array"
        case .object: return "an object"
        }
    }
}
