import Foundation
import SimRexCore

struct DeviceController: Sendable {
    let context: SimContext
    let simctl: Simctl
    let input: (any InputInjecting)?

    private enum Appearance: String, Decodable {
        case light, dark
    }

    private enum PermissionAction: String, Decodable {
        case grant, revoke, reset
    }

    private struct Location: Decodable {
        let lat: Double
        let lon: Double
    }

    private struct Permission: Decodable {
        let bundleID: String
        let service: String
        let action: PermissionAction

        enum CodingKeys: String, CodingKey {
            case bundleID = "bundle_id"
            case service, action
        }
    }

    private struct StatusBar: Decodable {
        let time: String?
        let batteryLevel: Int?
        let clear: Bool?

        enum CodingKeys: String, CodingKey {
            case time, clear
            case batteryLevel = "battery_level"
        }
    }

    private struct SetParams: Decodable {
        let appearance: Appearance?
        let textSize: String?
        let location: Location?
        let permissions: [Permission]?
        let statusBar: StatusBar?
        let orientation: DeviceOrientation?

        enum CodingKeys: String, CodingKey {
            case appearance, location, permissions, orientation
            case textSize = "text_size"
            case statusBar = "status_bar"
        }
    }

    private struct PushParams: Decodable {
        let bundleID: String
        let payload: JSONValue

        enum CodingKeys: String, CodingKey {
            case bundleID = "bundle_id"
            case payload
        }
    }

    private struct URLParams: Decodable {
        let url: String
    }

    func set(_ call: ToolCall) async throws -> JSONValue {
        let params = try call.decode(SetParams.self)
        if params.orientation != nil, input == nil {
            throw ToolFailure(
                "display_unavailable", "orientation needs the display engine, which is not running; nothing was changed",
                hint: "call sim_status to see why display is down, or call device_set again without orientation")
        }
        if let level = params.statusBar?.batteryLevel, !(0...100).contains(level) {
            throw ToolFailure("invalid", "status_bar.battery_level must be 0 to 100, got \(level)", hint: "pass a whole number from 0 to 100")
        }
        var applied: [String: JSONValue] = [:]
        let deadline = call.deadline

        if let appearance = params.appearance {
            applied["appearance"] = try await step("appearance", applied) {
                try await readBack("appearance", set: appearance.rawValue, deadline: deadline)
            }
        }
        if let textSize = params.textSize {
            applied["text_size"] = try await step("text_size", applied) {
                try await readBack("content_size", set: textSize, deadline: deadline)
            }
        }
        if let location = params.location {
            applied["location"] = try await step("location", applied) {
                try await run("location", ["set", "\(location.lat),\(location.lon)"], deadline: deadline)
                return ["lat": JSONValue(location.lat), "lon": JSONValue(location.lon)]
            }
        }
        if let permissions = params.permissions {
            var changed: [JSONValue] = []
            for permission in permissions {
                if !changed.isEmpty { applied["permissions"] = .array(changed) }
                changed.append(try await step("permissions", applied) {
                    try await run("privacy", [permission.action.rawValue, permission.service, permission.bundleID], deadline: deadline)
                    return ["bundle_id": .string(permission.bundleID), "service": .string(permission.service), "action": .string(permission.action.rawValue)]
                })
            }
            applied["permissions"] = .array(changed)
        }
        if let statusBar = params.statusBar {
            applied["status_bar"] = try await step("status_bar", applied) {
                try await apply(statusBar, deadline: deadline)
            }
        }
        if let orientation = params.orientation, let input {
            applied["orientation"] = try await step("orientation", applied) {
                try await input.rotate(to: orientation)
                return .string(orientation.rawValue)
            }
        }
        return ["applied": .object(applied)]
    }

    func push(_ call: ToolCall) async throws -> JSONValue {
        let params = try call.decode(PushParams.self)
        guard params.payload.objectValue != nil else {
            throw ToolFailure("invalid", "payload must be a JSON object", hint: "pass for example {\"aps\": {\"alert\": \"Hello\"}}")
        }
        let folder = context.home.runFolder(context.udid)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("push-\(UUID().uuidString).json")
        try Data(params.payload.serialized.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let output = try await simctl.run("push", [params.bundleID, file.path], deadline: call.deadline)
        guard output.succeeded else { throw Self.pushFailure(output.failureDetail, bundleID: params.bundleID) }
        return [
            "sent": true,
            "verify": "a banner shows for a few seconds if the app is allowed to notify: ui_describe lists it with overlay: true, and logs_query shows what the app logs on receipt",
        ]
    }

    private static func pushFailure(_ detail: String, bundleID: String) -> ToolFailure {
        if detail.contains("missing the aps key") {
            return ToolFailure("invalid", "the payload has no aps object", hint: "pass for example {\"aps\": {\"alert\": {\"title\": \"Hello\", \"body\": \"World\"}}}")
        }
        if detail.contains("not authorized") {
            return ToolFailure(
                "push_not_allowed", "\(bundleID) is not installed or has not been allowed to send notifications",
                hint: "check the bundle id with app_list; the app asks for permission itself, so trigger its prompt and answer it with ui_tap label Allow, then call device_push again")
        }
        return ToolFailure("push_failed", "the simulator refused the notification for \(bundleID): \(detail.split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? detail)",
                           hint: "call services_require with features [\"push\"], then device_push again", retryable: true)
    }

    func openURL(_ call: ToolCall) async throws -> JSONValue {
        let params = try call.decode(URLParams.self)
        _ = try await simctl.checked(
            "openurl", [params.url], deadline: call.deadline, code: "open_url_failed",
            hint: "a custom scheme needs an installed app that registers it (app_list); universal links need services_require with features [\"universal-links\"]")
        return ["opened": true]
    }

    private func apply(_ statusBar: StatusBar, deadline: Deadline) async throws -> JSONValue {
        var result: [String: JSONValue] = [:]
        if statusBar.clear == true {
            try await run("status_bar", ["clear"], deadline: deadline)
            result["clear"] = true
        }
        var overrides: [String] = []
        if let time = statusBar.time {
            overrides += ["--time", time]
            result["time"] = .string(time)
        }
        if let level = statusBar.batteryLevel {
            overrides += ["--batteryLevel", String(level)]
            result["battery_level"] = JSONValue(level)
        }
        if !overrides.isEmpty {
            try await run("status_bar", ["override"] + overrides, deadline: deadline)
        }
        return .object(result)
    }

    private func readBack(_ setting: String, set value: String, deadline: Deadline) async throws -> JSONValue {
        try await run("ui", [setting, value], deadline: deadline)
        let current = try await simctl.run("ui", [setting], deadline: deadline)
        guard current.succeeded, !current.trimmed.isEmpty else { throw SimRexError.unavailable("simctl ui \(setting) did not read back: \(current.failureDetail)") }
        return .string(current.trimmed)
    }

    private func run(_ verb: String, _ arguments: [String], deadline: Deadline) async throws {
        let output = try await simctl.run(verb, arguments, deadline: deadline)
        guard output.succeeded else { throw SimRexError.commandFailed(command: "simctl \(verb)", status: output.status, detail: output.failureDetail) }
    }

    private func step(_ field: String, _ applied: [String: JSONValue], _ body: () async throws -> JSONValue) async throws -> JSONValue {
        do {
            return try await body()
        } catch {
            let cause = ToolFailure(error)
            let before = applied.isEmpty ? "nothing was applied before it" : "already applied: \(JSONValue.object(applied).serialized)"
            throw ToolFailure(
                "device_set_failed", "\(field): \(cause.message); \(before)",
                hint: "fix \(field) and call device_set again with only the fields that are not applied yet", retryable: cause.retryable)
        }
    }
}
