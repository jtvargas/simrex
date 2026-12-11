import Foundation

public enum SimRex {
    public static let version = "0.2.0"
    public static let wireVersion = 1
}

public enum ClientKind: String, Codable, Sendable {
    case pane
    case mcp
    case cli
    case host
}

public struct ClientInfo: Codable, Sendable, Equatable {
    public var id: Int
    public var name: String
    public var kind: ClientKind

    public init(id: Int, name: String, kind: ClientKind) {
        self.id = id
        self.name = name
        self.kind = kind
    }

    public static let host = ClientInfo(id: 0, name: "simrex", kind: .host)
}

public struct ToolFailure: Error, Codable, Sendable, Equatable {
    public var code: String
    public var message: String
    public var hint: String?
    public var retryable: Bool

    public init(_ code: String, _ message: String, hint: String? = nil, retryable: Bool = false) {
        self.code = code
        self.message = message
        self.hint = hint
        self.retryable = retryable
    }

    public init(_ error: any Error) {
        switch error {
        case let failure as ToolFailure: self = failure
        case let error as SimRexError:
            self.init(error.code, error.errorDescription ?? "\(error)", retryable: error == .timedOut("") || error.code == "timed_out" || error.code == "unavailable")
        case is CancellationError: self.init("cancelled", "the call was cancelled")
        default: self.init("internal", error.localizedDescription)
        }
    }
}

extension ToolFailure: LocalizedError {
    public var errorDescription: String? { hint.map { "\(message) (\($0))" } ?? message }
}

public struct ToolCall: Sendable {
    public var name: String
    public var arguments: JSONValue
    public var reason: String?
    public var client: ClientInfo
    public var deadline: Deadline

    public init(name: String, arguments: JSONValue = .emptyObject, reason: String? = nil, client: ClientInfo = .host, deadline: Deadline = .after(.seconds(60))) {
        self.name = name
        self.arguments = arguments
        self.reason = reason
        self.client = client
        self.deadline = deadline
    }

    public func decode<T: Decodable>(_ type: T.Type = T.self) throws -> T {
        try (arguments.isNull ? JSONValue.emptyObject : arguments).decoded(type, for: name)
    }
}

public typealias ToolHandler = @Sendable (ToolCall) async throws -> JSONValue

public protocol HostEngine: Sendable {
    var name: String { get }
    func start() async throws
    func stop() async
    func handlers() -> [String: ToolHandler]
    func status() async -> JSONValue
}

public struct HostEvent: Codable, Sendable, Equatable {
    public var name: String
    public var data: JSONValue
    public var origin: Int?

    public init(_ name: String, _ data: JSONValue = .emptyObject, origin: Int? = nil) {
        self.name = name
        self.data = data
        self.origin = origin
    }
}

public enum EventName {
    public static let input = "input"
    public static let note = "note"
    public static let services = "services"
    public static let orientation = "orientation"
    public static let engine = "engine"
    public static let lease = "lease"
    public static let stopping = "stopping"
    public static let pane = "pane"
}

public protocol EventSink: Sendable {
    func publish(_ event: HostEvent)
}

public protocol FootprintRecording: Sendable {
    func record(paths: [String], for udid: String) async
}

public protocol ProfileRecording: Sendable {
    func saveProfile(_ profile: ProfileSpec, for udid: String) async throws
}

public protocol ServiceProvisioning: Sendable {
    func resolveProfile(named name: String?, requires features: [String]) throws -> ProfileSpec
    func adding(requires features: [String], to profile: ProfileSpec) throws -> ProfileSpec
    func seed(udid: String, runtime: String, profile: ProfileSpec, deadline: Deadline) async throws
}

public protocol ToolDispatching: Sendable {
    func call(_ name: String, arguments: JSONValue, reason: String?) async throws -> JSONValue
}

public protocol HostControlling: Sendable {
    func ensureRunning(udid: String, deadline: Deadline) async throws
    func stop(udid: String, deadline: Deadline) async
    func isRunning(udid: String) -> Bool
}

public struct UnitPoint: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public var clamped: UnitPoint { UnitPoint(x: min(1, max(0, x)), y: min(1, max(0, y))) }
}

public enum TouchPhase: String, Codable, Sendable {
    case down
    case move
    case up
}

public enum HardwareButton: String, Codable, Sendable, CaseIterable {
    case home
    case lock
    case volumeUp = "volume_up"
    case volumeDown = "volume_down"
    case action
}

public enum DeviceOrientation: String, Codable, Sendable, CaseIterable {
    case portrait
    case landscapeLeft = "landscape_left"
    case landscapeRight = "landscape_right"
    case portraitUpsideDown = "portrait_upside_down"
}

public protocol AutomationInputChecking: Sendable {
    func checkAutomationInput(by client: ClientInfo) async throws
}

public protocol InputInjecting: Sendable {
    func touch(_ phase: TouchPhase, at point: UnitPoint, by client: ClientInfo) async throws
    func tap(at point: UnitPoint, holdMilliseconds: Int, by client: ClientInfo) async throws
    func swipe(from start: UnitPoint, to end: UnitPoint, durationMilliseconds: Int, by client: ClientInfo) async throws
    func press(_ button: HardwareButton, by client: ClientInfo) async throws
    func key(usage: UInt32, down: Bool, by client: ClientInfo) async throws
    func type(_ text: String, by client: ClientInfo) async throws
    func rotate(to orientation: DeviceOrientation) async throws
    func lastFrameAge() async -> Duration?
}

public enum FrontmostApp: Sendable, Equatable {
    case app(pid: Int)
    case none
    case unknown
}

public protocol FrontmostReporting: Sendable {
    func frontmostApp(deadline: Deadline) async -> FrontmostApp
}

public struct SimContext: Sendable {
    public let record: SimRecord
    public let home: Home
    public let toolchain: Toolchain
    public let runner: any CommandRunning
    public let streamer: any CommandStreaming
    public let events: any EventSink
    public let footprint: any FootprintRecording
    public let profiles: any ProfileRecording

    public init(record: SimRecord, home: Home, toolchain: Toolchain, runner: any CommandRunning, streamer: any CommandStreaming,
                events: any EventSink, footprint: any FootprintRecording, profiles: any ProfileRecording) {
        self.record = record
        self.home = home
        self.toolchain = toolchain
        self.runner = runner
        self.streamer = streamer
        self.events = events
        self.footprint = footprint
        self.profiles = profiles
    }

    public var udid: String { record.udid }

    public func simctl(_ arguments: [String], input: Data? = nil) -> Command {
        toolchain.simctlCommand(set: record.setPath, arguments, input: input)
    }
}

public protocol ClientObserving: Sendable {
    func clientDisconnected(_ client: ClientInfo) async
}
