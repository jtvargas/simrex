import Foundation

public enum ToolScope: String, Sendable, Codable {
    case fleet
    case sim
    case local
}

public struct ToolSpec: Sendable {
    public let name: String
    public let title: String
    public let description: String
    public let scope: ToolScope
    public let inputSchema: JSONValue
    public let readOnly: Bool
    public let destructive: Bool
    public let repeatable: Bool
    public let timeout: Duration

    public var isLong: Bool { timeout > .seconds(60) }
}

public enum Schema {
    public static func string(_ description: String, enum values: [String]? = nil, maxLength: Int? = nil) -> JSONValue {
        var schema: JSONValue = ["type": "string", "description": .string(description)]
        if let values { schema["enum"] = JSONValue(values) }
        if let maxLength { schema["maxLength"] = JSONValue(maxLength) }
        return schema
    }

    public static func integer(_ description: String) -> JSONValue { ["type": "integer", "description": .string(description)] }
    public static func number(_ description: String) -> JSONValue { ["type": "number", "description": .string(description)] }
    public static func boolean(_ description: String) -> JSONValue { ["type": "boolean", "description": .string(description)] }

    public static func array(_ description: String, of items: JSONValue) -> JSONValue {
        ["type": "array", "description": .string(description), "items": items]
    }

    public static func strings(_ description: String) -> JSONValue { array(description, of: ["type": "string"]) }

    public static func map(_ description: String) -> JSONValue {
        ["type": "object", "description": .string(description), "additionalProperties": ["type": "string"]]
    }

    public static func object(_ properties: [String: JSONValue], required: [String] = [], description: String? = nil, open: Bool = false) -> JSONValue {
        var schema: JSONValue = ["type": "object", "properties": .object(properties), "required": JSONValue(required), "additionalProperties": .bool(open)]
        if let description { schema["description"] = .string(description) }
        return schema
    }

    public static let sim = string("Simulator handle: the UDID or name returned by sim_up or sim_list")
    public static let reason = string("Why this call is made, in a few words. Shown under the simulator screen.", maxLength: 200)
    public static let point = array("[x, y] in screen points, origin top-left", of: ["type": "number"])
    public static let selector: [String: JSONValue] = [
        "id": string("Accessibility identifier to match (substring, case-sensitive). Preferred."),
        "label": string("Accessibility label to match (substring, case-sensitive)"),
        "value": string("Accessibility value to match (substring, case-sensitive)"),
    ]
}

public enum ToolCatalog {
    public static let all: [ToolSpec] = fleet + simulator + apps + screen + logs + servicesTools + device + pane

    public static func spec(_ name: String) -> ToolSpec? { byName[name] }

    public static func usesScreen(_ name: String) -> Bool { screenNames.contains(name) }

    private static let byName = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
    private static let screenNames = Set(screen.map(\.name))

    private static func tool(_ name: String, _ title: String, _ description: String, scope: ToolScope = .sim, _ properties: [String: JSONValue] = [:],
                             required: [String] = [], readOnly: Bool = false, destructive: Bool = false, repeatable: Bool = false,
                             timeout: Duration = .seconds(30)) -> ToolSpec {
        var properties = properties
        var required = required
        if scope == .sim {
            properties["sim"] = Schema.sim
            required.insert("sim", at: 0)
        }
        return ToolSpec(name: name, title: title, description: description, scope: scope, inputSchema: Schema.object(properties, required: required),
                        readOnly: readOnly, destructive: destructive, repeatable: readOnly || repeatable, timeout: timeout)
    }

    private static let featureIDs = Schema.strings("Feature ids (push, storekit, universal-links, health) or categories. Use feature:icloud or category:icloud to disambiguate toggles; require and doctor prefer features.")

    static let fleet: [ToolSpec] = [
        tool("sim_list", "List simulators", "List simulator handles, projects, state and policy without starting hosts. Sizes may be unavailable until explicitly measured.", scope: .fleet, [
            "spares": Schema.boolean("Include prepared and warming spares"),
            "sizes": Schema.boolean("Refresh disk usage instead of using cached figures"),
        ], readOnly: true),
        tool("sim_up", "Start a simulator",
             "Start an isolated simulator by omitting name. Only specify name to share or resume one. Keep sim (UDID), acquired, generation and log_cursor. Use sim_down with generation to clean up a simulator you acquired. Starting engines are listed under starting.",
             scope: .fleet, [
                "name": Schema.string("Name to give it; reuses the simulator of that name if it exists"),
                "project": Schema.string("Explicitly reuse the simulator for this absolute project directory. Omit both project and name for an isolated session."),
                "device": Schema.string("Device model, for example \"iPhone 18 Pro\" (default)"),
                "os": Schema.string("Runtime, for example \"iOS 27.2\" (default: newest installed iOS)"),
                "profile": Schema.string("Service profile: \"slim\" (default), \"stock\", or a profile name saved in SimRex home"),
                "requires": Schema.strings("Features that must work, for example [\"push\", \"storekit\"]; they are left on"),
                "policy": Schema.string("What happens when it is closed or idle: ephemeral = deleted with no leftovers (default), keep = shut down with its data", enum: Policy.allCases.map(\.rawValue)),
                "idle_minutes": Schema.integer("Minutes without any client or call before the policy is applied (default 30)"),
             ], timeout: .seconds(300)),
        tool("sim_down", "Stop a simulator",
             "Shut a simulator down for every client that uses it, and apply a policy. delete removes every trace and returns the audit (`leftovers` is empty when clean); keep leaves it shut down with its data. Succeeds if the simulator is already gone.",
             scope: .fleet, [
                "sim": Schema.sim,
                "generation": Schema.string("For automated cleanup, pass generation from sim_up and the exact sim UDID; refuses if ownership changed"),
                "policy": Schema.string("delete or keep (default: the simulator's own policy)", enum: ["delete", "keep"]),
             ], required: ["sim"], destructive: true, timeout: .seconds(120)),
    ]

    static let simulator: [ToolSpec] = [
        tool("sim_status", "Simulator status", "State of one simulator: `state` (running, starting or degraded), uptime, connected clients, the state and rung of each engine, screen size in points, service summary and log cursor.", readOnly: true),
    ]

    static let apps: [ToolSpec] = [
        tool("app_build_run", "Build and run", "Build the selected scheme, install its runnable app and launch it. Returns bundle_id, pid, build_ms, readiness and settled. Only ready confirms the app is in front. A build can take minutes.", [
            "scheme": Schema.string("Scheme to build"),
            "project": Schema.string("Path to the .xcodeproj (omit when workspace is given or the folder has exactly one)"),
            "workspace": Schema.string("Path to the .xcworkspace"),
            "directory": Schema.string("Folder to look in (default: the caller's working directory)"),
            "configuration": Schema.string("Build configuration (default Debug)"),
            "reason": Schema.reason,
        ], required: ["scheme"], timeout: .seconds(900)),
        tool("app_install", "Install an app", "Install a built .app bundle. Returns its bundle id and the services its entitlements suggest.", [
            "path": Schema.string("Path to the .app bundle"),
        ], required: ["path"], repeatable: true, timeout: .seconds(120)),
        tool("app_launch", "Launch an app", "Launch an installed app. Returns pid, readiness (ready, launching, unverified or exited), and settled (visual stillness). Only ready confirms foreground. Check ui_wait before acting. logs_query follows this app. If already running, pass relaunch to apply args or env.", [
            "bundle_id": Schema.string("Bundle identifier"),
            "args": Schema.strings("Launch arguments"),
            "env": Schema.map("Environment variables for the app"),
            "relaunch": Schema.boolean("Terminate a running instance first (default false)"),
            "reason": Schema.reason,
        ], required: ["bundle_id"]),
        tool("app_terminate", "Terminate an app", "Terminate a running app. Succeeds if it is not running.", ["bundle_id": Schema.string("Bundle identifier")], required: ["bundle_id"], repeatable: true),
        tool("app_list", "List apps", "List installed apps and whether each is running.", [
            "include_system": Schema.boolean("Include Apple's built-in apps (default false)"),
        ], readOnly: true),
    ]

    static let screen: [ToolSpec] = [
        tool("ui_describe", "Read the screen", "List visible accessibility elements with type, id, label, value and frame [x, y, width, height] in points. Prefer this over screenshots. Swipe to reveal more. text_focused indicates an active text field. Elements may be selected or overlay (banner); modal indicates an alert. truncated indicates the element or 48 KB limit; cut marks text over 240 characters.", [
            "filter": Schema.string("interactable (default) or all", enum: ["interactable", "all"]),
            "match": Schema.string("Only elements whose match_key contains this text"),
            "match_key": Schema.string("Field that match applies to (default label)", enum: ["label", "id", "value"]),
            "deep": Schema.boolean("Use the deeper backend: needed for web content and container rows; slower"),
            "max_elements": Schema.integer("Cap on elements returned (default 150)"),
        ], readOnly: true),
        tool("ui_wait", "Wait for the screen", "Wait until an element is present, or with no selector until the UI is quiet. Use instead of sleeping. When time runs out it returns found (or quiet) false and what is on screen, not an error.",
             Schema.selector.merging(["timeout_ms": Schema.integer("How long to wait, in milliseconds (default 5000, at most 28000)")]) { first, _ in first }, readOnly: true),
        tool("ui_tap", "Tap", "Tap an element by id, label or value, or a point. Waits for the element first and for the UI to settle after. An exact match is preferred, then a control; if several are still left it fails with `ambiguous` and lists them, so pass a more exact selector. `tapped` returns the type, id, label and frame of the element pressed. `settled` is quiet when the screen stopped changing, timeout when it was still changing (call ui_wait with no selector before reading it), unknown when that could not be measured.",
             Schema.selector.merging([
                "x": Schema.number("Point x in screen points, when no selector is given"), "y": Schema.number("Point y in screen points, when no selector is given"),
                "timeout_ms": Schema.integer("How long to wait for the element, in milliseconds (default 3000)"),
                "hold_ms": Schema.integer("Press duration in milliseconds, for a long press"),
                "reason": Schema.reason,
             ]) { first, _ in first }),
        tool("ui_type", "Type text", "Type into the focused field, or tap a field you name with `into` first. ASCII text is typed key by key, other text is pasted; `method` says which. With `into` by id, label or value the result has `field` (what the field holds now) and `altered: true` when iOS changed the text (capitalisation, correction). Fails with no_focused_field when nothing has focus: tap the field or pass `into`. `settled` as in ui_tap.", [
            "text": Schema.string("Text to type"),
            "into": Schema.object(Schema.selector.merging(["x": Schema.number("Point x"), "y": Schema.number("Point y")]) { first, _ in first }, description: "Field to tap first so it has focus (optional when a field is already focused)"),
            "key": Schema.string("A single key to press after the text", enum: ["return", "delete", "tab", "escape"]),
            "reason": Schema.reason,
        ]),
        tool("ui_swipe", "Swipe", "Swipe between two points, for example to scroll. `from` must be on screen; an off-screen `to` is clamped to the screen and returned as `ended_at`. `settled` as in ui_tap.", [
            "from": Schema.point, "to": Schema.point,
            "duration_ms": Schema.integer("Duration of the swipe in milliseconds (default 300)"),
            "reason": Schema.reason,
        ], required: ["from", "to"]),
        tool("ui_button", "Press a hardware button", "Press a hardware button.", [
            "button": Schema.string("Button to press", enum: HardwareButton.allCases.map(\.rawValue)),
            "reason": Schema.reason,
        ], required: ["button"]),
        tool("ui_screenshot", "Screenshot", "Take a screenshot, returned as an image with its width and height in pixels and `scale`, the image pixels per screen point. Use only when the accessibility tree is not enough. To tap something seen in it, divide image coordinates by `scale`.", [
            "max_width": Schema.integer("Width in pixels to scale down to (default 402)"),
            "format": Schema.string("jpeg (default) or png", enum: ["jpeg", "png"]),
            "reason": Schema.reason,
        ], readOnly: true),
    ]

    static let logs: [ToolSpec] = [
        tool("logs_query", "Query logs", "Read log lines since a cursor. Bounded: returns at most `limit` lines and a next_cursor to continue from; `more` is true when further lines are waiting. With no cursor, returns the newest lines. `stream.lost_lines` counts lines the log stream discarded before SimRex could keep them.", [
            "cursor": Schema.string("next_cursor from an earlier call, or log_cursor from sim_up"),
            "since_ms": Schema.integer("Instead of a cursor: lines from the last N milliseconds"),
            "level": Schema.string("Minimum level (default: default)", enum: ["debug", "info", "default", "error", "fault"]),
            "process": Schema.strings("Only these processes (default: the apps launched through SimRex, or every process when none was launched; pass [] for every process). The result's `processes` names the filter used"),
            "subsystem": Schema.string("Only this subsystem"),
            "contains": Schema.string("Only lines whose message contains this text"),
            "limit": Schema.integer("Maximum lines (default 100, at most 500)"),
            "max_bytes": Schema.integer("Maximum bytes of the whole result (default 16000, at most 48000)"),
        ], readOnly: true),
        tool("logs_crashes", "Crash reports", "List crash reports written by this simulator, or read one by name. A report longer than max_bytes is cut and `cut` is true.", [
            "since": Schema.string("ISO 8601 time; only crashes after it"),
            "process": Schema.string("Only this process (default: apps launched through SimRex)"),
            "name": Schema.string("File name of one report to read"),
            "max_bytes": Schema.integer("Maximum bytes of the report body (default 16000)"),
        ], readOnly: true),
        tool("logs_export", "Export logs", "Write buffered log lines to a file inside SimRex home and return its path.", [
            "since_ms": Schema.integer("Only lines from the last N milliseconds"),
            "level": Schema.string("Minimum level", enum: ["debug", "info", "default", "error", "fault"]),
        ], repeatable: true),
    ]

    static let servicesTools: [ToolSpec] = [
        tool("services_status", "Service status", "Which Apple background services are on and off right now, read back from the simulator, by category and feature.", [
            "detail": Schema.string("categories (default), features, or daemons", enum: ["categories", "features", "daemons"]),
        ], readOnly: true),
        tool("services_require", "Require services", "Make sure features work: start their daemons now, with no reboot, then check them. Call this before testing push, purchases, universal links, iCloud and the like.", [
            "features": featureIDs, "persist": Schema.boolean("Also save to the simulator's profile so it survives a reboot (default false)"), "reason": Schema.reason,
        ], required: ["features"], repeatable: true, timeout: .seconds(120)),
        tool("services_enable", "Enable services", "Turn features, categories or individual daemons on now, with no reboot.", [
            "features": featureIDs, "labels": Schema.strings("Individual launchd labels"),
            "persist": Schema.boolean("Also save to the simulator's profile"), "reason": Schema.reason,
        ], repeatable: true, timeout: .seconds(120)),
        tool("services_disable", "Disable services", "Turn features, categories or individual daemons off now, with no reboot. Daemons shared with another enabled category stay on and are reported.", [
            "features": featureIDs, "labels": Schema.strings("Individual launchd labels"),
            "persist": Schema.boolean("Also save to the simulator's profile"), "reason": Schema.reason,
        ], repeatable: true, timeout: .seconds(120)),
        tool("services_doctor", "Check services", "Check whether features can work with the services that are on.", ["features": featureIDs], readOnly: true),
    ]


    static let device: [ToolSpec] = [
        tool("device_set", "Change device settings", "Change appearance, text size, location, permissions, status bar or orientation. Only the fields you pass are changed.", [
            "appearance": Schema.string("Light or dark mode", enum: ["light", "dark"]),
            "text_size": Schema.string("Content size category", enum: ["extra-small", "small", "medium", "large", "extra-large", "extra-extra-large", "extra-extra-extra-large",
                                                                         "accessibility-medium", "accessibility-large", "accessibility-extra-large", "accessibility-extra-extra-large", "accessibility-extra-extra-extra-large"]),
            "location": Schema.object(["lat": Schema.number("Latitude"), "lon": Schema.number("Longitude")], required: ["lat", "lon"], description: "Simulated location"),
            "permissions": Schema.array("Privacy permissions to change", of: Schema.object([
                "bundle_id": Schema.string("App"), "service": Schema.string("simctl privacy service, for example photos, camera, location, contacts, all"),
                "action": Schema.string("grant, revoke or reset", enum: ["grant", "revoke", "reset"]),
            ], required: ["bundle_id", "service", "action"])),
            "status_bar": Schema.object(["time": Schema.string("Time to show, for example 9:41"), "battery_level": Schema.integer("0 to 100"), "clear": Schema.boolean("Remove all overrides")], description: "Status bar overrides"),
            "orientation": Schema.string("How the device is held", enum: DeviceOrientation.allCases.map(\.rawValue)),
        ], repeatable: true),
        tool("device_push", "Send a push", "Deliver a simulated push notification to an app. Requires the push feature (services_require). Returns `verify`, how to confirm it arrived; fails with push_not_allowed when the app is not installed or may not notify, invalid when the payload is malformed.", [
            "bundle_id": Schema.string("Target app"), "payload": Schema.object([:], description: "APNs payload, with an aps object", open: true),
        ], required: ["bundle_id", "payload"]),
        tool("device_open_url", "Open a URL", "Open a URL in the simulator: a web page, a universal link or a custom scheme.", ["url": Schema.string("URL to open")], required: ["url"]),
    ]

    static let pane: [ToolSpec] = [
        tool("pane_open", "Show the simulator", "Open a Rex pane showing this simulator beside the caller's pane, without taking focus. Returns the existing pane if one is open.", scope: .local, [
            "sim": Schema.sim, "split": Schema.string("Where to put it (default right)", enum: ["right", "down"]), "focus": Schema.boolean("Move focus to the new pane (default false)"),
        ], required: ["sim"]),
        tool("pane_close", "Hide the simulator", "Close the Rex pane showing this simulator. The simulator keeps running. Succeeds if no pane is open.", scope: .local, ["sim": Schema.sim], required: ["sim"]),
    ]

}
