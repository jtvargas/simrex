import AppKit

struct HostWindow: Equatable {
    let id: CGWindowID
    let pid: pid_t
    let bounds: CGRect
    var title: String?
}

struct HostWindowState: Equatable {
    let bounds: CGRect
    let onScreen: Bool
    let title: String?
}

@MainActor
enum HostWindows {
    private static let smallestSide: CGFloat = 100

    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static var pointerLocation: CGPoint {
        let location = NSEvent.mouseLocation
        return CGPoint(x: location.x, y: primaryHeight - location.y)
    }

    static var pointerIsPressed: Bool { NSEvent.pressedMouseButtons != 0 }

    static func scale(at quartzPoint: CGPoint) -> CGFloat? {
        let point = CGPoint(x: quartzPoint.x, y: primaryHeight - quartzPoint.y)
        return NSScreen.screens.first { $0.frame.contains(point) }?.backingScaleFactor
    }

    static func windows(of pid: pid_t) -> [HostWindow] {
        onScreen().filter { $0.pid == pid }
    }

    static func window(under point: CGPoint, excluding pid: pid_t) -> HostWindow? {
        onScreen().first { $0.pid != pid && $0.bounds.contains(point) }
    }

    static func state(of window: CGWindowID) -> HostWindowState? {
        var ids = [UnsafeRawPointer(bitPattern: UInt(window))]
        let list = CGWindowListCreateDescriptionFromArray(CFArrayCreate(nil, &ids, 1, nil)) as? [[String: Any]]
        guard let entry = list?.first, let bounds = bounds(of: entry) else { return nil }
        return HostWindowState(bounds: bounds, onScreen: entry[kCGWindowIsOnscreen as String] as? Bool ?? false,
                               title: entry[kCGWindowName as String] as? String)
    }

    private static func onScreen() -> [HostWindow] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { entry in
            guard entry[kCGWindowLayer as String] as? Int == 0,
                  let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = bounds(of: entry), bounds.width > smallestSide, bounds.height > smallestSide else { return nil }
            return HostWindow(id: id, pid: pid, bounds: bounds, title: entry[kCGWindowName as String] as? String)
        }
    }

    private static func bounds(of entry: [String: Any]) -> CGRect? {
        (entry[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
    }
}
