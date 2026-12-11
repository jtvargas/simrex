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
        let result: JSONValue = ["pressed": .string(button.rawValue)]
        if let input = driver.input, try await UIDriver.throughDisplay({ try await input.press(button, by: client) }) { return result }
        let fallback = try Self.companionButton(button)
        try await driver.ladder.run(deadline, .mutation) {
            try await driver.perform(.button(fallback), by: client, on: $0, deadline: deadline)
        }
        return result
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
