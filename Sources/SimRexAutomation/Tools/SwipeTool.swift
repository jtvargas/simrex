import Foundation
import SimRexCore

struct SwipeTool: UITool {
    private static let defaultDuration = 300
    private static let longestDuration = 10_000

    let name = "ui_swipe"
    let driver: UIDriver

    private struct Params: Decodable {
        let from: [Double]
        let to: [Double]
        let durationMs: Int?

        enum CodingKeys: String, CodingKey {
            case from
            case to
            case durationMs = "duration_ms"
        }
    }

    private struct Outcome: Sendable {
        let landing: ScreenPoint
        let settled: Settled
    }

    func handle(_ call: ToolCall) async throws -> JSONValue {
        let params = try call.decode(Params.self)
        let start = try Self.point(params.from, "from"), end = try Self.point(params.to, "to")
        guard start != end else {
            throw AutomationFailure.invalid("`from` and `to` are the same point, so nothing would move", hint: "use ui_tap with x and y, and hold_ms for a long press")
        }
        let duration = Duration.milliseconds(min(max(params.durationMs ?? Self.defaultDuration, 0), Self.longestDuration))
        let client = call.client, deadline = call.deadline
        let outcome = try await driver.ladder.run(deadline, .mutation) { backend -> Outcome in
            let mark = backend.quietMark()
            let landing = try await driver.swipe(from: start, to: end, duration: duration, by: client, on: backend, deadline: deadline)
            return Outcome(landing: landing, settled: await driver.settle(after: mark, on: backend))
        }
        var result: JSONValue = ["swiped": true, "settled": .string(outcome.settled.rawValue)]
        if outcome.landing != end { result["ended_at"] = [.number(outcome.landing.x), .number(outcome.landing.y)] }
        return result
    }

    private static func point(_ pair: [Double], _ field: String) throws -> ScreenPoint {
        guard pair.count == 2 else {
            throw AutomationFailure.invalid("`\(field)` must be [x, y] in screen points", hint: "take coordinates from the frames ui_describe returns")
        }
        return ScreenPoint(x: pair[0], y: pair[1])
    }
}
