import AppKit
import SimRexCore
import SimRexDisplay

@MainActor
final class ScreenStage {
    private final class Backdrop: NSView {
        override var isFlipped: Bool { true }
    }

    var onChange: (() -> Void)?

    private let container = Backdrop(frame: .zero)
    private let dock: PaneDock
    private var view: SimScreenView?
    private var layout: PaneDock.Placement
    private var isWanted = false
    private(set) var unavailable: String?

    init(hostBundleID: String?, chromeFile: URL) {
        dock = PaneDock(content: container, hostBundleID: hostBundleID, chromeFile: chromeFile)
        layout = PaneDock.Placement(shown: hostBundleID == nil)
        dock.onShowing = { [weak self] in self?.setLive($0) }
        apply()
    }

    var orientation: DeviceOrientation { view?.orientation ?? .portrait }

    var isDocked: Bool { dock.isShowing }

    func showScreen(udid: String, deviceSetPath: String) {
        stopScreen()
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
    }

    func stopScreen() {
        view?.stop()
        view?.removeFromSuperview()
        view = nil
        apply()
    }

    func place(_ layout: PaneDock.Placement) {
        self.layout = layout
        apply()
    }

    func setWanted(_ wanted: Bool) {
        isWanted = wanted
        apply()
    }

    func resize(_ size: TerminalSize, reservedRows: Int) {
        dock.paneResized(pixelWidth: size.pixelWidth, pixelHeight: size.pixelHeight)
        dock.reservedBottom = dock.point(pixelX: 0, y: size.pixelHeight(ofRows: reservedRows)).y
    }

    func pointerSeen(_ report: PointerReport) {
        dock.pointerSeen(atPixelX: Double(report.x), y: Double(report.y))
    }

    func locate(_ report: PointerReport) -> (inside: UnitPoint?, nearest: UnitPoint?) {
        guard let view else { return (nil, nil) }
        let point = dock.point(pixelX: Double(report.x), y: Double(report.y))
        return (view.interfacePoint(at: point), view.nearestInterfacePoint(to: point))
    }

    func showTouch(kind: String, phase: String?, at point: UnitPoint, client: String) {
        view?.showTouch(kind: kind, phase: phase, at: point, client: client)
    }

    func close() {
        onChange = nil
        stopScreen()
        dock.close()
    }

    private func apply() {
        var placement = layout
        placement.shown = layout.shown && isWanted && view != nil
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
