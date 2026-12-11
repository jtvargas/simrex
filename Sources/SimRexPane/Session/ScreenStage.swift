import AppKit
import SimRexCore
import SimRexDisplay

@MainActor
final class ScreenStage {
    private final class Backdrop: NSView {
        override var isFlipped: Bool { true }
    }

    nonisolated static let kittyQueryID = InlineScreen.imageID

    var onChange: (() -> Void)?

    private let hostBundleID: String?
    private let chromeFile: URL
    private var inline: InlineScreen?
    private var dock: PaneDock?
    private var view: SimScreenView?
    private var target: (udid: String, deviceSetPath: String)?
    private var layout = PaneDock.Placement()
    private var visibilityWatch: Task<Void, Never>?
    private var size = TerminalSize.fallback
    private var reservedRows = 0
    private var isWanted = false
    private(set) var isVisible = true
    private(set) var unavailable: String?

    init(hostBundleID: String?, chromeFile: URL, write: @escaping @MainActor (String) -> Void) {
        self.hostBundleID = hostBundleID
        self.chromeFile = chromeFile
        if hostBundleID != nil, ProcessInfo.processInfo.environment["SIMREX_RENDERER"] != "native" {
            inline = InlineScreen(write: write)
            inline?.onUnsupported = { [weak self] in self?.useNative() }
        } else {
            layout.shown = hostBundleID == nil
        }
    }

    var orientation: DeviceOrientation { inline?.orientation ?? view?.orientation ?? .portrait }

    var isInline: Bool { inline != nil }

    var isDocked: Bool { inline?.isShowing ?? dock?.isShowing ?? false }

    func kittySupported(_ supported: Bool) {
        inline?.acknowledge(supported)
    }

    func showScreen(udid: String, deviceSetPath: String) {
        stopScreen()
        target = (udid, deviceSetPath)
        unavailable = nil
        if isInline { apply() } else { useNative() }
    }

    private func useNative() {
        visibilityWatch?.cancel()
        visibilityWatch = nil
        inline = nil
        guard let (udid, deviceSetPath) = target else { return }
        dock?.close()
        let container = Backdrop(frame: .zero)
        let dock = PaneDock(content: container, hostBundleID: hostBundleID, chromeFile: chromeFile)
        self.dock = dock
        dock.onShowing = { [weak self] in self?.setLive($0) }
        fitDock(dock)
        do {
            let view = try SimScreenView(udid: udid, deviceSetPath: deviceSetPath)
            view.frame = container.bounds
            view.autoresizingMask = [.width, .height]
            container.addSubview(view)
            self.view = view
            unavailable = nil
        } catch {
            unavailable = ToolFailure(error).message
        }
        apply()
        if !dock.isShowing { view?.pause() }
        onChange?()
    }

    func stopScreen() {
        target = nil
        inline?.pause()
        view?.stop()
        view?.removeFromSuperview()
        view = nil
        apply()
    }

    func place(_ layout: PaneDock.Placement) {
        self.layout = layout
        guard isInline, let hostBundleID, layout.shown, layout.isActiveTab, CGPreflightScreenCaptureAccess() else {
            visibilityWatch?.cancel()
            visibilityWatch = nil
            updateVisibility(layout.shown && layout.isActiveTab)
            return
        }
        updateVisibility(layout.visibleInClient(hostBundleID))
        guard visibilityWatch == nil else { return }
        visibilityWatch = Task { @MainActor [weak self] in
            while (try? await Task.sleep(for: .milliseconds(500))) != nil, let self {
                let visible = self.layout.visibleInClient(hostBundleID)
                if visible != self.isVisible { self.updateVisibility(visible) }
            }
        }
    }

    func setFocused(_ focused: Bool) {
        if hostBundleID == nil {
            updateVisibility(focused)
        } else if focused, visibilityWatch != nil, !isVisible {
            updateVisibility(true)
        }
    }

    private func updateVisibility(_ visible: Bool) {
        let changed = visible != isVisible
        isVisible = visible
        apply()
        if changed { onChange?() }
    }

    func setWanted(_ wanted: Bool) {
        isWanted = wanted
        apply()
    }

    func resize(_ size: TerminalSize, reservedRows: Int) {
        self.size = size
        self.reservedRows = reservedRows
        if let dock { fitDock(dock) } else { apply() }
    }

    private func fitDock(_ dock: PaneDock) {
        dock.paneResized(pixelWidth: size.pixelWidth, pixelHeight: size.pixelHeight)
        dock.reservedBottom = dock.point(pixelX: 0, y: size.pixelHeight(ofRows: reservedRows)).y
    }

    func pointerSeen(_ report: PointerReport) {
        dock?.pointerSeen(atPixelX: Double(report.x), y: Double(report.y))
    }

    func locate(_ report: PointerReport) -> (inside: UnitPoint?, nearest: UnitPoint?) {
        if let inline { return inline.locate(CGPoint(x: report.x, y: report.y)) }
        guard let dock, let view else { return (nil, nil) }
        let point = dock.point(pixelX: Double(report.x), y: Double(report.y))
        return (view.interfacePoint(at: point), view.nearestInterfacePoint(to: point))
    }

    func showTouch(kind: String, phase: String?, at point: UnitPoint, client: String) {
        inline?.showTouch(kind: kind, phase: phase, at: point, client: client)
        view?.showTouch(kind: kind, phase: phase, at: point, client: client)
    }

    func close() {
        visibilityWatch?.cancel()
        onChange = nil
        stopScreen()
        inline?.close()
        dock?.close()
    }

    private func apply() {
        if let inline {
            guard let target, isWanted, isVisible, unavailable == nil,
                  let viewport = InlineViewport(columns: size.columns, rows: size.rows, pixelWidth: size.pixelWidth, pixelHeight: size.pixelHeight,
                                                reservedRows: reservedRows) else { return inline.pause() }
            do {
                try inline.resume(udid: target.udid, deviceSetPath: target.deviceSetPath, viewport: viewport)
            } catch {
                unavailable = ToolFailure(error).message
                inline.pause()
                onChange?()
            }
            return
        }
        guard let dock else { return }
        var placement = layout
        placement.shown = layout.shown && isWanted && view != nil && (hostBundleID != nil || isVisible)
        if dock.placement != placement { dock.placement = placement }
    }

    private func setLive(_ live: Bool) {
        if live {
            do {
                try view?.resume()
            } catch {
                unavailable = ToolFailure(error).message
                stopScreen()
            }
        } else {
            view?.pause()
        }
        onChange?()
    }
}
