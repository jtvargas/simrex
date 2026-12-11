import CoreGraphics
import Foundation
import SimRexCore

public struct RexPlacement: Sendable, Equatable {
    public var rect: CGRect
    public var inLayout: Bool
    public var isActiveWindow: Bool
    public var sessionLabel: String?
    public var windowTitle: String?
    public var otherWindowTitles: Set<String>
    public var revision: Int

    public var shown: Bool { inLayout && isActiveWindow }

    public init(rect: CGRect, inLayout: Bool, isActiveWindow: Bool, sessionLabel: String?, windowTitle: String? = nil,
                otherWindowTitles: Set<String> = [], revision: Int) {
        self.rect = rect
        self.inLayout = inLayout
        self.isActiveWindow = isActiveWindow
        self.sessionLabel = sessionLabel
        self.windowTitle = windowTitle
        self.otherWindowTitles = otherWindowTitles
        self.revision = revision
    }
}

public enum RexLayout {
    public static let layoutEvents: Set<String> = [
        "session_view_changed", "active_window_changed", "window_created", "window_closed", "block_created", "block_closed",
    ]

    public static func isLayoutEvent(_ line: String) -> Bool {
        layoutEvents.contains { line.contains("\"type\":\"\($0)\"") }
    }

    public static func placement(of block: String, in view: JSONValue) -> RexPlacement? {
        let active = view["active_window_id"].stringValue
        for window in view["windows"].arrayValue ?? [] {
            let layers = (window["layers"].arrayValue ?? []).filter { $0["state"].stringValue != "minimized" }
            for (index, layer) in layers.enumerated() {
                guard let leaf = leaf(of: block, in: layer["layout"]) else { continue }
                let bounds = rect(layer["bounds"]) ?? CGRect(x: 0, y: 0, width: 1, height: 1)
                var frame = CGRect(x: bounds.minX + leaf.minX * bounds.width, y: bounds.minY + leaf.minY * bounds.height,
                                   width: leaf.width * bounds.width, height: leaf.height * bounds.height)
                var inLayout = true
                let zoomed = window["zoomed_block_id"].stringValue ?? window["tiled_zoomed_block_id"].stringValue
                if let zoomed {
                    if zoomed == block { frame = bounds } else { inLayout = false }
                }
                let covered = layers[(index + 1)...].contains { rect($0["bounds"]).map { $0.intersects(frame) } ?? false }
                let session = view["label"].stringValue
                let others = (view["windows"].arrayValue ?? []).filter { $0["window_id"] != window["window_id"] }
                return RexPlacement(rect: frame, inLayout: inLayout && !covered, isActiveWindow: window["window_id"].stringValue == active,
                                    sessionLabel: session, windowTitle: title(of: window, session: session),
                                    otherWindowTitles: Set(others.compactMap { title(of: $0, session: session) }),
                                    revision: view["revision"].intValue ?? 0)
            }
        }
        return nil
    }

    private static func title(of window: JSONValue, session: String?) -> String? {
        guard let label = window["label"].stringValue, !label.isEmpty, let session, !session.isEmpty else { return nil }
        return "\(label) - \(session)"
    }

    private static func leaf(of block: String, in layout: JSONValue) -> CGRect? {
        if layout["block_id"].stringValue == block { return rect(layout["rect"]) }
        let split = layout["split"]
        guard !split.isNull else { return nil }
        return leaf(of: block, in: split["before"]) ?? leaf(of: block, in: split["after"])
    }

    private static func rect(_ value: JSONValue) -> CGRect? {
        guard let numbers = value.arrayValue?.compactMap(\.doubleValue), numbers.count == 4 else { return nil }
        return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }
}
