import Foundation
import SimRexCore

enum AutomationFailure {
    static let describeHint = "call ui_describe to see what is on screen"
    static let elementNotFoundCode = "element_not_found"
    static let elementMovingCode = "element_moving"
    static let noFrontmostAppCode = "no_frontmost_app"
    static let notRespondingCode = "app_not_responding"
    private static let offScreenCode = "element_off_screen"
    private static let scrollHint = "ui_swipe to scroll it into view, then retry"
    private static let listedCandidates = 8
    private static let internalWording = [
        ("The axbridge guest failed: ", ""), ("The axbridge backend ", "idb "), ("The accessibility backend ", "idb "),
        ("AXLabel", "label"), ("AXUniqueId", "id"), ("AXValue", "value"),
        ("before the write, so nothing was written", "before it could be acted on"), ("rejected the write", "rejected the action"),
    ]

    static func elementNotFound(_ message: String) -> ToolFailure {
        ToolFailure(elementNotFoundCode, message,
                    hint: "call ui_describe to see what is on screen; an element further down a list appears only after ui_swipe scrolls to it", retryable: true)
    }

    static func missing(_ marker: Marker) -> ToolFailure {
        elementNotFound("no element whose \(marker.key.rawValue) contains \"\(marker.text)\" is on screen")
    }

    static func ambiguous(_ marker: Marker, _ candidates: [LocatedElement]) -> ToolFailure {
        let listed = candidates.prefix(listedCandidates).map { AccessibilityDocument.describe($0).element }
        let more = candidates.count > listedCandidates ? " (and \(candidates.count - listedCandidates) more)" : ""
        return ToolFailure("ambiguous", "\(candidates.count) elements have a \(marker.key.rawValue) containing \"\(marker.text)\": \(JSONValue.array(listed).serialized)\(more)",
                           hint: "pass the id of the one you mean, its exact label, or its x and y from the frame")
    }

    static func down(_ detail: String) -> ToolFailure {
        ToolFailure("automation_down", detail, hint: "retry in a few seconds; sim_status shows the automation rung", retryable: true)
    }

    static func outcomeUnknown(_ detail: String) -> ToolFailure {
        ToolFailure("outcome_unknown", "the input may have taken effect in full or in part: \(detail)",
                    hint: "do not repeat the action; call ui_describe or ui_wait to check the result before sending more input")
    }

    static func unavailable(_ detail: String, hint: String) -> ToolFailure {
        ToolFailure("automation_unavailable", detail, hint: hint)
    }

    static func invalid(_ message: String, hint: String) -> ToolFailure {
        ToolFailure("invalid", message, hint: hint)
    }

    static func isNotReady(_ failure: ToolFailure) -> Bool {
        failure.code == noFrontmostAppCode || failure.code == notRespondingCode
    }

    static func stillNotReady(_ failure: ToolFailure, after waited: Duration) -> ToolFailure {
        ToolFailure(failure.code, "\(failure.message) (still so after waiting \(waited.milliseconds) ms)", hint: failure.hint, retryable: true)
    }

    static func outsideScreen(_ point: ScreenPoint, _ screen: ScreenGeometry) -> ToolFailure {
        invalid("the point (\(number(point.x)), \(number(point.y))) is outside the \(number(screen.width)) × \(number(screen.height)) point screen",
                hint: "x and y are screen points as in ui_describe frames; multiply a ui_screenshot pixel by the screen width divided by the image width")
    }

    static func offScreen(_ marker: Marker, at point: ScreenPoint) -> ToolFailure {
        ToolFailure(offScreenCode, "the element whose \(marker.key.rawValue) contains \"\(marker.text)\" is off screen, centred at (\(number(point.x)), \(number(point.y)))",
                    hint: scrollHint, retryable: true)
    }

    static func nothingTyped(_ count: Int) -> ToolFailure {
        ToolFailure("no_focused_field", "sent \(count) character(s) but nothing on screen changed, so no text field has focus",
                    hint: "pass into: {id, label or value} or {x, y} so the field is tapped first; ui_describe lists the fields")
    }

    static func companion(_ message: String) -> ToolFailure {
        let raw = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = internalWording.reduce(raw) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
        if raw.contains("found no element") { return elementNotFound(text) }
        if raw.hasSuffix("moved before the write, so nothing was written") {
            return ToolFailure(elementMovingCode, text, hint: "it is still animating or partly off screen: call ui_wait with no selector, or ui_swipe it into view, then retry",
                               retryable: true)
        }
        if raw.contains("is not booted") || raw.contains("Cannot run accessibility commands") {
            return ToolFailure("sim_not_booted", "the simulator is not booted, so its screen cannot be read or touched", hint: "call sim_up, then retry")
        }
        if raw.contains("no application object") || raw.contains("no frontmost application") {
            return ToolFailure(noFrontmostAppCode, text, hint: "the simulator is still starting or is between apps: call ui_wait with no selector, then retry", retryable: true)
        }
        if raw.contains("did not respond") || raw.contains("did not answer") || raw.contains("an earlier read") {
            return ToolFailure(notRespondingCode, text,
                               hint: "the app is still launching or its main thread is busy: call ui_wait with no selector, then retry; logs_crashes shows whether it crashed",
                               retryable: true)
        }
        if raw.contains("kAXErrorCannotComplete") {
            return ToolFailure("app_went_away", "the app stopped answering during the action: \(text)",
                               hint: "it may have quit or crashed: call ui_describe to see what is frontmost and logs_crashes for a report")
        }
        if raw.contains("outside the display") {
            return ToolFailure(offScreenCode, "the element is off screen: \(text)", hint: scrollHint, retryable: true)
        }
        return ToolFailure("automation_failed", text.isEmpty ? "idb_companion rejected the request" : text, hint: describeHint)
    }

    private static func number(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int64(value)) : String(value)
    }
}
