import Foundation
import SimRexCore

enum AutomationRung: String, Sendable {
    case grpc
    case cli
    case down
}

enum MatchKey: String, Decodable, Sendable {
    case id
    case label
    case value
}

struct Marker: Sendable, Equatable {
    let text: String
    let key: MatchKey
}

struct ScreenPoint: Sendable, Equatable {
    let x: Double
    let y: Double
}

enum ElementTarget: Sendable, Equatable {
    case marker(Marker)
    case point(ScreenPoint)
}

struct TreeQuery: Sendable {
    static let keys = ["AXLabel", "AXUniqueId", "AXValue", "type", "frame", "pid", "enabled", "traits", "focused"]

    var interactableOnly = true
    var match: String?
    var matchKey = MatchKey.label
    var deep = false
}

enum ElementWait: Sendable, Equatable {
    case found
    case timedOut(seen: [String])
}

enum CompanionButton: String, Sendable {
    case home = "HOME"
    case lock = "LOCK"
    case volumeUp = "VOLUME_UP"
    case volumeDown = "VOLUME_DOWN"
}

enum Gesture: Sendable {
    case tap(ScreenPoint, hold: Duration)
    case swipe(from: ScreenPoint, to: ScreenPoint, duration: Duration)
    case text(String)
    case key(UInt32)
    case button(CompanionButton)
}

enum ImageFormat: String, Decodable, Sendable {
    case jpeg
    case png

    var mime: String { "image/\(rawValue)" }
}

struct ScreenshotQuery: Sendable {
    static let jpegQuality = 0.6

    let maxWidth: Int
    let format: ImageFormat
}

struct Screenshot: Sendable {
    let data: Data
    let format: ImageFormat
    let width: Int
    let height: Int
    let scale: Double
}

enum Settled: String, Sendable {
    case quiet
    case timeout
    case unknown
}

struct QuietMark: Sendable {
    let activity: UInt64
}

enum BackendFault: Error, Sendable {
    case transport(String)
    case unimplemented(String)

    var detail: String {
        switch self {
        case .transport(let detail), .unimplemented(let detail): detail
        }
    }
}

protocol AutomationBackend: Sendable {
    var rung: AutomationRung { get }
    var quiet: Bool? { get }

    func tree(_ query: TreeQuery, deadline: Deadline) async throws -> Data
    func element(_ marker: Marker, deadline: Deadline) async throws -> Data
    func hit(_ point: ScreenPoint, deadline: Deadline) async throws -> Data
    func waitForElement(_ marker: Marker, timeout: Duration, deadline: Deadline) async throws -> ElementWait
    func press(_ marker: Marker, deadline: Deadline) async throws
    func setValue(_ value: String, on target: ElementTarget, deadline: Deadline) async throws
    func perform(_ gesture: Gesture, deadline: Deadline) async throws
    func screenshot(_ query: ScreenshotQuery, deadline: Deadline) async throws -> Screenshot
    func quietMark() -> QuietMark?
    func settle(after mark: QuietMark?, timeout: Duration) async -> Settled
}
