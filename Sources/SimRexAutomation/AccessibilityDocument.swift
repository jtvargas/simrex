import Darwin
import Foundation
import SimRexCore

struct ScreenGeometry: Sendable, Equatable {
    let width: Double
    let height: Double
    let scale: Double

    func unit(_ point: ScreenPoint) -> UnitPoint {
        UnitPoint(x: point.x / width, y: point.y / height).clamped
    }

    func contains(_ point: ScreenPoint) -> Bool {
        (0...width).contains(point.x) && (0...height).contains(point.y)
    }

    func clamped(_ point: ScreenPoint) -> ScreenPoint {
        ScreenPoint(x: min(max(point.x, 0), width), y: min(max(point.y, 0), height))
    }

    var json: JSONValue {
        ["width": .number(width.rounded()), "height": .number(height.rounded()), "scale": .number(scale)]
    }
}

struct ElementFrame: Decodable, Sendable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    var center: ScreenPoint { ScreenPoint(x: x + width / 2, y: y + height / 2) }

    var json: JSONValue {
        .array([x, y, width, height].map { .number($0.rounded()) })
    }
}

struct LooseText: Decodable, Sendable {
    let text: String

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) { self.text = text }
        else if let flag = try? container.decode(Bool.self) { self.text = flag ? "1" : "0" }
        else { self.text = JSONValue.number(try container.decode(Double.self)).serialized }
    }
}

struct ElementCandidate: Sendable {
    let element: LocatedElement
    let exact: Bool
    let control: Bool
    let leading: Bool
    let editable: Bool
}

struct HitElement: Decodable, Sendable {
    let type: String?
    let identifier: String?
    let label: String?
    let value: LooseText?
    let frame: ElementFrame?
    let pid: Int?

    enum CodingKeys: String, CodingKey {
        case type, frame, pid
        case identifier = "AXUniqueId"
        case label = "AXLabel"
        case value = "AXValue"
    }

    var located: LocatedElement? {
        guard let frame, let label, !label.isEmpty else { return nil }
        return LocatedElement(frame: frame, type: type ?? "Other", identifier: identifier, label: label, value: value?.text)
    }

    var belongsToSpringBoard: Bool {
        guard let pid else { return false }
        var name = [CChar](repeating: 0, count: 64)
        guard proc_name(Int32(pid), &name, UInt32(name.count)) > 0 else { return false }
        return String(cString: name) == "SpringBoard"
    }
}

struct AccessibilityDocument: Decodable, Sendable {
    struct Node: Decodable, Sendable {
        let type: String?
        let identifier: String?
        let label: String?
        let value: LooseText?
        let frame: ElementFrame?
        let enabled: Bool?
        let focused: Bool?
        let pid: Int?
        let traits: [String]?
        let children: [Node]?

        var isApplication: Bool { type == "Application" }

        var isEditable: Bool {
            Self.textTypes.contains(type ?? "") || !Self.textTraits.isDisjoint(with: traits ?? [])
        }

        var editingText: Bool? {
            guard isEditable, enabled != false, Self.nonEditableTraits.isDisjoint(with: traits ?? []) else { return false }
            if focused == true || traits?.contains("IsEditing") == true { return true }
            return focused
        }

        var isControl: Bool {
            !Self.controlTraits.isDisjoint(with: traits ?? []) || Self.controlTypes.contains(type ?? "")
        }

        func text(for key: MatchKey) -> String? {
            switch key {
            case .id: identifier
            case .label: label
            case .value: value?.text
            }
        }

        private static let textTypes: Set<String> = ["TextField", "SecureTextField", "TextView", "TextArea", "SearchField"]
        private static let textTraits: Set<String> = ["TextEntry", "SearchField", "SecureTextField", "TextArea"]
        private static let nonEditableTraits: Set<String> = ["NotEnabled", "ReadOnly", "Inactive"]
        private static let controlTraits: Set<String> = ["Button", "Link", "Toggle", "Adjustable", "SearchField", "KeyboardKey", "TabBar"]
        private static let controlTypes: Set<String> = ["TextField", "SecureTextField", "TextView", "Switch", "Slider", "CheckBox"]
    }

    private struct Screen: Decodable, Sendable {
        struct Display: Decodable, Sendable {
            let scale: Double?
        }

        let width: Double
        let height: Double
        let display: Display?
    }

    let elements: [Node]
    let modal: JSONValue?
    let truncated: Bool?
    private let screen: Screen?

    static func parse(_ data: Data) throws -> AccessibilityDocument {
        do { return try JSONDecoder().decode(AccessibilityDocument.self, from: data) } catch {
            throw ToolFailure("automation_failed", "idb_companion returned an accessibility document SimRex cannot read",
                              hint: "upgrade idb-companion to 1.7.8 or newer, then sim_up again")
        }
    }

    var geometry: ScreenGeometry? {
        guard let screen, screen.width > 0, screen.height > 0 else { return nil }
        return ScreenGeometry(width: screen.width, height: screen.height, scale: screen.display?.scale ?? 1)
    }

    var application: Node? { elements.first(where: \.isApplication) }

    var isBetweenApps: Bool {
        guard let application, (application.label ?? "").trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        var reachesBelowStatusBar = false
        walk { node in
            if !node.isApplication, let frame = node.frame, frame.y + frame.height > Self.statusBarDepth { reachesBelowStatusBar = true }
        }
        return !reachesBelowStatusBar
    }

    private static let statusBarDepth = 64.0

    var labels: [String] {
        var found: [String] = []
        walk { node in
            if let label = node.label, !label.isEmpty { found.append(label) }
        }
        return found
    }

    func candidates(for marker: Marker) -> [ElementCandidate] {
        var found: [ElementCandidate] = []
        walk { node in
            guard !node.isApplication, let text = node.text(for: marker.key), text.contains(marker.text), let frame = node.frame else { return }
            let element = LocatedElement(frame: frame, type: node.type ?? "Other", identifier: node.identifier, label: node.label, value: node.value?.text)
            found.append(ElementCandidate(element: element, exact: text == marker.text, control: node.isControl, leading: found.isEmpty, editable: node.isEditable))
        }
        return found
    }

    func snapshot(limit: Int, leading overlay: LocatedElement? = nil, filtered: Bool = false) -> JSONValue {
        let application = self.application
        var textFocused: Bool? = application != nil && truncated != true && !filtered ? false : nil
        var listed: [JSONValue] = []
        var cut = false
        var size = 0
        if let overlay {
            var shown = Self.describe(overlay)
            shown.element["overlay"] = true
            listed.append(shown.element)
            size += shown.size
        }
        var pending = Array(elements.reversed())
        while let node = pending.popLast() {
            if !node.isApplication {
                if textFocused != true {
                    let editing = node.editingText
                    if editing != false { textFocused = editing }
                }
                if !cut {
                    let described = Self.describe(node)
                    size += described.size
                    if listed.count < limit, size <= Self.byteBudget || listed.isEmpty {
                        listed.append(described.element)
                    } else {
                        cut = true
                    }
                }
                if cut && textFocused == true { break }
            }
            if let children = node.children { pending.append(contentsOf: children.reversed()) }
        }
        var snapshot: JSONValue = [
            "screen": geometry?.json ?? .null, "elements": .array(listed),
            "truncated": .bool(cut || truncated == true), "modal": modal ?? .null,
        ]
        if let application {
            snapshot["app"] = ["label": JSONValue(application.label), "pid": application.pid.map { JSONValue($0) } ?? .null]
        }
        if let textFocused { snapshot["text_focused"] = .bool(textFocused) }
        return snapshot
    }

    private func walk(_ visit: (Node) -> Void) {
        var pending = Array(elements.reversed())
        while let node = pending.popLast() {
            visit(node)
            if let children = node.children { pending.append(contentsOf: children.reversed()) }
        }
    }

    private static let byteBudget = 48_000
    private static let textLimit = 240
    private static let elementOverhead = 64

    private static func describe(_ node: Node) -> (element: JSONValue, size: Int) {
        var described = describe(LocatedElement(
            frame: node.frame ?? ElementFrame(x: 0, y: 0, width: 0, height: 0), type: node.type ?? "Other",
            identifier: node.identifier, label: node.label, value: node.value?.text))
        if node.traits?.contains("Selected") == true { described.element["selected"] = true }
        if node.enabled == false { described.element["enabled"] = false }
        return described
    }

    static func describe(_ located: LocatedElement) -> (element: JSONValue, size: Int) {
        var element: JSONValue = ["type": .string(located.type), "frame": located.frame.json]
        var size = elementOverhead + located.type.utf8.count
        var clipped = false
        for (key, text) in [("id", located.identifier), ("label", located.label), ("value", located.value)] {
            guard let text, !text.isEmpty else { continue }
            let long = text.count > textLimit
            let kept = long ? String(text.prefix(textLimit - 1)) + "…" : text
            if long { clipped = true }
            element[key] = .string(kept)
            size += kept.utf8.count
        }
        if clipped { element["cut"] = true }
        return (element, size)
    }
}
