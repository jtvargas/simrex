import Foundation
import SimRexCore

protocol UITool: Sendable {
    var name: String { get }
    func handle(_ call: ToolCall) async throws -> JSONValue
}
