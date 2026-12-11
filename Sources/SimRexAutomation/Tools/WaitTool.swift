import Foundation
import SimRexCore

struct WaitTool: UITool {
    private static let defaultTimeout = 5000

    let name = "ui_wait"
    let driver: UIDriver

    private struct Params: Decodable {
        let id: String?
        let label: String?
        let value: String?
        let timeoutMs: Int?

        enum CodingKeys: String, CodingKey {
            case id
            case label
            case value
            case timeoutMs = "timeout_ms"
        }
    }

    func handle(_ call: ToolCall) async throws -> JSONValue {
        let params = try call.decode(Params.self)
        let patience = Deadline.after(call.deadline.allowance(for: .milliseconds(params.timeoutMs ?? Self.defaultTimeout)))
        let started = ContinuousClock.now
        guard let marker = try Selector(id: params.id, label: params.label, value: params.value).marker() else {
            let settled = try await driver.ladder.run(call.deadline, .read) { await driver.settle(after: nil, acted: false, timeout: patience.remaining, on: $0) }
            return ["quiet": .bool(settled == .quiet), "settled": .string(settled.rawValue), "waited_ms": JSONValue(started.duration(to: .now).milliseconds)]
        }
        let outcome = try await driver.ladder.run(call.deadline, .read) {
            try await driver.awaitElement(marker, timeout: patience.remaining, on: $0, deadline: call.deadline)
        }
        let waited = JSONValue(started.duration(to: .now).milliseconds)
        switch outcome {
        case .found: return ["found": true, "waited_ms": waited]
        case .timedOut(let seen): return ["found": false, "waited_ms": waited, "seen": JSONValue(UIDriver.nearby(seen))]
        }
    }
}
