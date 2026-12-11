import Foundation
import SimRexCore

struct TypeTool: UITool {
    private static let fieldTimeout = Duration.seconds(3)

    let name = "ui_type"
    let driver: UIDriver

    private struct Params: Decodable {
        struct Into: Decodable {
            let id: String?
            let label: String?
            let value: String?
            let x: Double?
            let y: Double?
        }

        let text: String?
        let into: Into?
        let key: NamedKey?
    }

    private enum Method: String, Sendable {
        case keys
        case paste
        case value = "set_value"
    }

    private struct Outcome: Sendable {
        let method: Method
        let settled: Settled
        let field: LocatedElement?
    }

    func handle(_ call: ToolCall) async throws -> JSONValue {
        let params = try call.decode(Params.self)
        let text = params.text ?? ""
        guard !text.isEmpty || params.key != nil else {
            throw AutomationFailure.invalid("ui_type needs text, key, or both", hint: "pass text to type, or key: return, delete, tab or escape")
        }
        let field = try field(params.into)
        let client = call.client, deadline = call.deadline, key = params.key
        let patience = Deadline.after(deadline.allowance(for: Self.fieldTimeout))
        let keyed = text.unicodeScalars.allSatisfy { KeyMap.stroke(for: $0) != nil }
        let outcome = try await driver.ladder.run(deadline, .mutation) { backend -> Outcome in
            let before = try await reach(field, readValue: !keyed, timeout: patience.remaining, by: client, on: backend, deadline: deadline)
            let mark = backend.quietMark()
            let began = ContinuousClock.now
            let method = try await write(text, keyed: keyed, into: field, timeout: patience.remaining, by: client, on: backend, deadline: deadline)
            if method == .value { try await confirm(text, in: field, replacing: before, on: backend, deadline: deadline) }
            if let key { try await driver.key(key.usage, by: client, on: backend, deadline: deadline) }
            let settled = await driver.settle(after: mark, on: backend)
            if !text.isEmpty, method != .value, await driver.stillness.unchanged(since: began) { throw AutomationFailure.nothingTyped(text.count) }
            let holder: LocatedElement? = if case .marker(let marker)? = field, !text.isEmpty {
                (try? await driver.resolve(marker, forText: true, on: backend, deadline: deadline))?.element
            } else {
                nil
            }
            return Outcome(method: method, settled: settled, field: holder)
        }
        var result: JSONValue = ["typed": JSONValue(text.count), "method": .string(outcome.method.rawValue), "settled": .string(outcome.settled.rawValue)]
        if let holder = outcome.field {
            result["field"] = AccessibilityDocument.describe(holder).element
            if let value = holder.value, holder.type != "SecureTextField", !value.contains(text) { result["altered"] = true }
        }
        return result
    }

    private func reach(_ field: ElementTarget?, readValue: Bool, timeout: Duration, by client: ClientInfo,
                       on backend: any AutomationBackend, deadline: Deadline) async throws -> LocatedElement? {
        guard let field else { return nil }
        let before: LocatedElement? = if case .marker(let marker) = field, readValue {
            try await driver.locate(marker, timeout: timeout, forText: true, on: backend, deadline: deadline).element
        } else {
            nil
        }
        _ = try await driver.tap(field, hold: .zero, timeout: timeout, forText: true, by: client, on: backend, deadline: deadline)
        return before
    }

    private func write(_ text: String, keyed: Bool, into field: ElementTarget?, timeout: Duration, by client: ClientInfo,
                       on backend: any AutomationBackend, deadline: Deadline) async throws -> Method {
        guard !text.isEmpty else { return .keys }
        if keyed {
            try await driver.type(text, by: client, on: backend, deadline: deadline)
            return .keys
        }
        if let input = driver.input, try await UIDriver.throughDisplay({ try await input.type(text, by: client) }) { return .paste }
        guard let field else {
            throw ToolFailure("into_required", "the text has characters a US keyboard cannot type and the display engine, which pastes them, is not running",
                              hint: "pass into: {id, label or value} or {x, y} naming the field so its value is set directly; ui_describe lists the fields")
        }
        try await driver.untilStill(patience: timeout, by: client, on: backend) { try await backend.setValue(text, on: field, deadline: deadline) }
        return .value
    }

    private func confirm(_ text: String, in field: ElementTarget?, replacing before: LocatedElement?,
                         on backend: any AutomationBackend, deadline: Deadline) async throws {
        guard case .marker(let marker)? = field, let before, before.value != text else { return }
        let after: LocatedElement
        do { after = try await driver.read(marker, on: backend, deadline: deadline) }
        catch let failure as ToolFailure where failure.code == AutomationFailure.elementNotFoundCode { return }
        guard after.value == before.value else { return }
        throw ToolFailure("value_not_set", "setting the value had no effect on the \(after.type) \"\(after.label ?? "")\", the first element whose \(marker.key.rawValue) contains \"\(marker.text)\"",
                          hint: "name the text field by id, or by its x and y from ui_describe")
    }

    private func field(_ into: Params.Into?) throws -> ElementTarget? {
        guard let into else { return nil }
        guard let target = try Selector(id: into.id, label: into.label, value: into.value).target(x: into.x, y: into.y) else {
            throw AutomationFailure.invalid("`into` names no field", hint: "pass into: {id, label or value} or {x, y}; ui_describe lists the fields")
        }
        return target
    }
}
