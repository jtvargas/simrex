import Foundation
import SimRexCore

struct ButtonTool: UITool {
    let name = "ui_button"
    let driver: UIDriver

    private struct Params: Decodable {
        let button: HardwareButton
    }

    func handle(_ call: ToolCall) async throws -> JSONValue {
        let button = try call.decode(Params.self).button
        let client = call.client, deadline = call.deadline
        if try await !driver.throughDisplay({ try await $0.press(button, by: client) }) {
            let fallback = try Self.companionButton(button)
            try await driver.ladder.run(deadline) { try await $0.perform(.button(fallback), deadline: deadline) }
        }
        return ["pressed": .string(button.rawValue)]
    }

    private static func companionButton(_ button: HardwareButton) throws -> CompanionButton {
        switch button {
        case .home: return .home
        case .lock: return .lock
        case .volumeUp: return .volumeUp
        case .volumeDown: return .volumeDown
        case .action:
            throw ToolFailure("unsupported", "the action button can only be pressed through the display engine, which is not running",
                              hint: "check sim_status for the display engine, or use home, lock, volume_up or volume_down")
        }
    }
}
