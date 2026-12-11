import Foundation
import SimRexCore

struct TapTool: UITool {
    private static let defaultTimeout = 3000

    let name = "ui_tap"
    let driver: UIDriver

    private struct Params: Decodable {
        let id: String?
        let label: String?
        let value: String?
        let x: Double?
        let y: Double?
        let timeoutMs: Int?
        let holdMs: Int?

        enum CodingKeys: String, CodingKey {
            case id
            case label
            case value
            case x
            case y
            case timeoutMs = "timeout_ms"
            case holdMs = "hold_ms"
        }
    }

    func handle(_ call: ToolCall) async throws -> JSONValue {
        let params = try call.decode(Params.self)
        guard let target = try Selector(id: params.id, label: params.label, value: params.value).target(x: params.x, y: params.y) else {
            throw AutomationFailure.invalid("ui_tap needs id, label, value, or x and y", hint: "call ui_describe to find the element, then pass its id or label")
        }
        let patience = Deadline.after(call.deadline.allowance(for: .milliseconds(params.timeoutMs ?? Self.defaultTimeout)))
        let hold = Duration.milliseconds(max(params.holdMs ?? 0, 0))
        let outcome = try await driver.ladder.run(call.deadline, .mutation) {
            try await driver.tap(target, hold: hold, timeout: patience.remaining, by: call.client, on: $0, deadline: call.deadline)
        }
        var tapped: JSONValue = ["by": .string(outcome.by)]
        if let element = outcome.element {
            tapped["frame"] = element.frame.json
            tapped["type"] = .string(element.type)
            if let identifier = element.identifier, !identifier.isEmpty { tapped["id"] = .string(identifier) }
            if let label = element.label, !label.isEmpty { tapped["label"] = .string(UIDriver.nearby([label])[0]) }
        }
        return ["tapped": tapped, "settled": .string(outcome.settled.rawValue)]
    }
}
