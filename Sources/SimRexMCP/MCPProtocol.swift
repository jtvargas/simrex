import Foundation
import SimRexCore

enum MCPProtocol {
    static let modernVersions = ["2026-07-28", "2025-11-25"]
    static let legacyVersions = ["2025-11-25", "2025-06-18", "2024-11-05"]
    static let versionMetaKey = "io.modelcontextprotocol/protocolVersion"
    static let serverInfoMetaKey = "io.modelcontextprotocol/serverInfo"
    static let serverInfo: JSONValue = ["name": "simrex", "version": .string(SimRex.version)]
    static let maximumLineBytes = LineFramer.maximumLineBytes

    static func versionError(in params: JSONValue) -> RPCError? {
        guard let requested = params["_meta"].objectValue?[versionMetaKey] else { return nil }
        guard let version = requested.stringValue else {
            return .invalidParams("_meta[\"\(versionMetaKey)\"] must be a string")
        }
        return modernVersions.contains(version) ? nil : .unsupportedVersion(version)
    }

    static func initializeResult(params: JSONValue, instructions: String) -> JSONValue {
        let requested = params["protocolVersion"].stringValue
        let version = requested.flatMap { wanted in legacyVersions.first { $0 <= wanted } } ?? legacyVersions[0]
        return [
            "protocolVersion": .string(version),
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": serverInfo,
            "instructions": .string(instructions),
        ]
    }

    static func discoverResult(instructions: String) -> JSONValue {
        [
            "resultType": "complete",
            "supportedVersions": JSONValue(modernVersions),
            "capabilities": ["tools": [:]],
            "_meta": [serverInfoMetaKey: serverInfo],
            "instructions": .string(instructions),
            "ttlMs": 3_600_000,
            "cacheScope": "public",
        ]
    }
}

struct RPCError: Sendable {
    let code: Int
    let message: String
    var data: JSONValue?

    static let parseError = RPCError(code: -32700, message: "parse error: each line must be one JSON object")
    static func invalidRequest(_ detail: String) -> RPCError { RPCError(code: -32600, message: "invalid request: \(detail)") }
    static let oversizedLine = RPCError(code: -32600, message: "invalid request: a message is longer than \(MCPProtocol.maximumLineBytes) bytes and was skipped; pass file paths instead of inline data")
    static func unknownMethod(_ method: String) -> RPCError {
        RPCError(code: -32601, message: "unknown method '\(method.prefix(80))'; this server offers initialize, ping, server/discover, tools/list and tools/call")
    }
    static func invalidParams(_ detail: String) -> RPCError { RPCError(code: -32602, message: "invalid params: \(detail)") }
    static func unsupportedVersion(_ requested: String) -> RPCError {
        RPCError(code: -32022, message: "unsupported protocol version '\(requested.prefix(40))'",
                 data: ["supported": JSONValue(MCPProtocol.modernVersions), "requested": .string(requested)])
    }
}

enum Reply {
    static func success(_ id: JSONValue, _ result: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func failure(_ id: JSONValue, _ error: RPCError) -> JSONValue {
        var body: JSONValue = ["code": JSONValue(error.code), "message": .string(error.message)]
        if let data = error.data { body["data"] = data }
        return ["jsonrpc": "2.0", "id": id, "error": body]
    }
}

enum Incoming {
    case request(id: JSONValue, method: String, params: JSONValue)
    case notification(method: String, params: JSONValue)
    case ignored
    case invalid(id: JSONValue, RPCError)

    init(line: Data) {
        guard let message = try? JSONValue.parse(line) else {
            self = .invalid(id: .null, .parseError)
            return
        }
        guard let object = message.objectValue else {
            self = .invalid(id: .null, .invalidRequest("a message must be one JSON object; batches are not supported"))
            return
        }
        let id = object["id"]
        switch id {
        case nil, .string, .number: break
        default:
            self = .invalid(id: .null, .invalidRequest("id must be a string or an integer"))
            return
        }
        guard object["jsonrpc"] == .string("2.0") else {
            self = .invalid(id: id ?? .null, .invalidRequest("jsonrpc must be \"2.0\""))
            return
        }
        guard let method = object["method"]?.stringValue else {
            self = object["result"] != nil || object["error"] != nil ? .ignored : .invalid(id: id ?? .null, .invalidRequest("method must be a string"))
            return
        }
        let params = object["params"] ?? .emptyObject
        guard let id else {
            self = .notification(method: method, params: params)
            return
        }
        guard params.objectValue != nil else {
            self = .invalid(id: id, .invalidParams("params must be an object"))
            return
        }
        self = .request(id: id, method: method, params: params)
    }
}
