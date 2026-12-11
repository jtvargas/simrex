import Foundation
import SimRexCore

struct ScreenshotTool: UITool {
    private static let defaultWidth = 402

    let name = "ui_screenshot"
    let driver: UIDriver

    private struct Params: Decodable {
        let maxWidth: Int?
        let format: ImageFormat?

        enum CodingKeys: String, CodingKey {
            case maxWidth = "max_width"
            case format
        }
    }

    func handle(_ call: ToolCall) async throws -> JSONValue {
        let params = try call.decode(Params.self)
        let width = params.maxWidth ?? Self.defaultWidth
        guard width > 0 else {
            throw AutomationFailure.invalid("max_width must be a positive number of pixels, got \(width)", hint: "omit max_width for \(Self.defaultWidth) pixels, or pass the screen's pixel width for full size")
        }
        let query = ScreenshotQuery(maxWidth: width, format: params.format ?? .jpeg)
        let deadline = call.deadline
        let (shot, screen) = try await driver.ladder.run(deadline, .read) { backend in
            (try await backend.screenshot(query, deadline: deadline), try? await driver.geometry(on: backend, deadline: deadline))
        }
        let scale = screen.map { (Double(shot.width) / $0.width * 100).rounded() / 100 } ?? shot.scale
        return [
            "image": ["data": .string(shot.data.base64EncodedString()), "mime": .string(shot.format.mime)],
            "width": JSONValue(shot.width), "height": JSONValue(shot.height), "scale": .number(scale),
        ]
    }
}
