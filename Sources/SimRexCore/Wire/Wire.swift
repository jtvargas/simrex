import Foundation

public struct ClientHello: Codable, Sendable, Equatable {
    public var name: String
    public var kind: ClientKind
    public var pid: Int32
    public var subscribe: [String]
    public var wire: Int

    public init(name: String, kind: ClientKind, subscribe: [String] = [], pid: Int32 = ProcessInfo.processInfo.processIdentifier) {
        self.name = name
        self.kind = kind
        self.pid = pid
        self.subscribe = subscribe
        self.wire = SimRex.wireVersion
    }
}

public struct HostWelcome: Codable, Sendable, Equatable {
    public var client: Int
    public var udid: String
    public var name: String
    public var revision: Int
    public var version: String

    public init(client: Int, udid: String, name: String, revision: Int, version: String = SimRex.version) {
        self.client = client
        self.udid = udid
        self.name = name
        self.revision = revision
        self.version = version
    }
}

public struct WireRequest: Codable, Sendable, Equatable {
    public var id: Int
    public var method: String
    public var params: JSONValue
    public var reason: String?
    public var timeoutMs: Int?

    public init(id: Int, method: String, params: JSONValue = .emptyObject, reason: String? = nil, timeoutMs: Int? = nil) {
        self.id = id
        self.method = method
        self.params = params
        self.reason = reason
        self.timeoutMs = timeoutMs
    }
}

public struct WireResponse: Codable, Sendable, Equatable {
    public var id: Int
    public var result: JSONValue?
    public var error: ToolFailure?
    public var revision: Int

    public init(id: Int, result: JSONValue? = nil, error: ToolFailure? = nil, revision: Int) {
        self.id = id
        self.result = result
        self.error = error
        self.revision = revision
    }
}

public enum WireFrame: Sendable, Equatable {
    case hello(ClientHello)
    case welcome(HostWelcome)
    case request(WireRequest)
    case response(WireResponse)
    case event(HostEvent)
}

extension WireFrame: Codable {
    private enum Keys: String, CodingKey { case t, p }
    private enum Kind: String, Codable { case hello, welcome, req, res, evt }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        switch try container.decode(Kind.self, forKey: .t) {
        case .hello: self = .hello(try container.decode(ClientHello.self, forKey: .p))
        case .welcome: self = .welcome(try container.decode(HostWelcome.self, forKey: .p))
        case .req: self = .request(try container.decode(WireRequest.self, forKey: .p))
        case .res: self = .response(try container.decode(WireResponse.self, forKey: .p))
        case .evt: self = .event(try container.decode(HostEvent.self, forKey: .p))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        switch self {
        case .hello(let value): try container.encode(Kind.hello, forKey: .t); try container.encode(value, forKey: .p)
        case .welcome(let value): try container.encode(Kind.welcome, forKey: .t); try container.encode(value, forKey: .p)
        case .request(let value): try container.encode(Kind.req, forKey: .t); try container.encode(value, forKey: .p)
        case .response(let value): try container.encode(Kind.res, forKey: .t); try container.encode(value, forKey: .p)
        case .event(let value): try container.encode(Kind.evt, forKey: .t); try container.encode(value, forKey: .p)
        }
    }

    public func line() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try encoder.encode(self) + Data([0x0A])
    }

    public static func parse(_ line: Data) throws -> WireFrame {
        do { return try JSONDecoder().decode(WireFrame.self, from: line) } catch {
            throw SimRexError.invalid("malformed frame")
        }
    }
}

public struct LineFramer: Sendable {
    public static let maximumLineBytes = 16 * 1024 * 1024
    private var buffer = Data()

    public init() {}

    public mutating func append(_ chunk: Data) throws -> [Data] {
        var lines: [Data] = []
        var start = chunk.startIndex
        while let newline = chunk[start...].firstIndex(of: 0x0A) {
            var line = buffer
            line.append(chunk[start..<newline])
            buffer.removeAll(keepingCapacity: true)
            if !line.isEmpty { lines.append(line) }
            start = chunk.index(after: newline)
        }
        buffer.append(chunk[start...])
        if buffer.count > LineFramer.maximumLineBytes {
            buffer.removeAll()
            throw SimRexError.invalid("frame exceeds \(LineFramer.maximumLineBytes) bytes")
        }
        return lines
    }
}

public enum HostMethod {
    public static let status = "sim_status"
    public static let stop = "host_stop"
    public static let renew = "host_renew"
    public static let note = "host_note"
    public static let cancel = "host_cancel"
    public static let settle = "host_settle"
    public static let inputTouch = "input_touch"
    public static let inputPinch = "input_pinch"
    public static let inputScroll = "input_scroll"
    public static let inputKey = "input_key"
    public static let inputText = "input_text"
    public static let inputButton = "input_button"
    public static let inputRotate = "input_rotate"
}
