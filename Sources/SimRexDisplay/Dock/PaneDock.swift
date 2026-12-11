import AppKit
import QuartzCore

@MainActor
public final class PaneDock {
    public struct Placement: Equatable, Sendable {
        enum Sighting: Equatable {
            case shown
            case elsewhere
            case unknown
        }

        private static let separator = " - "

        public var rect: CGRect
        public var shown: Bool
        public var isActiveTab: Bool
        public var title: String?
        public var otherTitles: Set<String>
        public var titleSuffix: String?

        public init(rect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), shown: Bool = true, isActiveTab: Bool = true,
                    title: String? = nil, otherTitles: Set<String> = [], titleSuffix: String? = nil) {
            self.rect = rect
            self.shown = shown
            self.isActiveTab = isActiveTab
            self.title = title
            self.otherTitles = otherTitles
            self.titleSuffix = titleSuffix
        }

        func sighting(hostTitle: String?) -> Sighting {
            guard let hostTitle, let session = titleSuffix, !session.isEmpty else { return .unknown }
            if hostTitle == title { return otherTitles.contains(hostTitle) ? .unknown : .shown }
            if otherTitles.contains(hostTitle) { return .elsewhere }
            if hostTitle.hasSuffix(Self.separator + session) { return .unknown }
            return hostTitle.contains(Self.separator) ? .elsewhere : .unknown
        }

        func isDisplayed(hostTitle: String?) -> Bool {
            switch sighting(hostTitle: hostTitle) {
            case .shown: true
            case .elsewhere: false
            case .unknown: isActiveTab
            }
        }

        @MainActor package func visibleInClient(_ bundleID: String) -> Bool {
            let clients = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            return clients.isEmpty || clients.contains { client in
                let windows = HostWindows.windows(of: client.processIdentifier)
                return host(among: windows, current: nil).map { isDisplayed(hostTitle: $0.title) } ?? false
            }
        }

        func host(among windows: [HostWindow], current: CGWindowID?) -> HostWindow? {
            let hasSessions = windows.contains { $0.title?.contains(Self.separator) == true }
            var held: HostWindow?
            var match: HostWindow?
            var unknown: HostWindow?
            for window in windows {
                if hasSessions && window.title?.contains(Self.separator) != true { continue }
                let currentWindow = window.id == current
                if currentWindow { held = window }
                switch sighting(hostTitle: window.title) {
                case .shown:
                    if currentWindow { return window }
                    if match == nil { match = window }
                case .unknown:
                    if currentWindow || unknown == nil { unknown = window }
                case .elsewhere: break
                }
            }
            return match ?? unknown ?? held
        }
    }

    private static let unknownHost = "terminal"

    public var placement = Placement() { didSet { if placement != oldValue { changed() } } }
    public var reservedBottom: CGFloat = 0 { didSet { if reservedBottom != oldValue { changed() } } }
    public var onShowing: ((Bool) -> Void)?
    public private(set) var isShowing = false

    private let panel: NSPanel
    private let store: PaneChromeStore
    private let hostBundleID: String?
    private var host: (window: CGWindowID, pid: pid_t)?
    private var hostBounds = CGRect.zero
    private var hostState: HostWindowState?
    private var pinnedApp: NSRunningApplication?
    private var locator: PaneLocator
    private var panePixels = CGSize.zero
    private var scale: CGFloat = NSScreen.main?.backingScaleFactor ?? 2
    private var pace = FollowPace()
    private var step = FollowPace.Step.stopped
    private var timer: Timer?
    private var activation: (any NSObjectProtocol)?

    public init(content: NSView, hostBundleID: String?, chromeFile: URL) {
        let store = PaneChromeStore(file: chromeFile)
        self.store = store
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = content
        self.hostBundleID = hostBundleID

        let known = hostBundleID.flatMap(Self.runningApplication)
        pinnedApp = known
        var chrome = hostBundleID.flatMap { store.chrome(for: $0) ?? PaneLocator.Chrome.measured[$0] }
        if let app = known ?? NSWorkspace.shared.frontmostApplication, let window = HostWindows.windows(of: app.processIdentifier).first {
            host = (window.id, app.processIdentifier)
            hostBounds = window.bounds
            let key = Self.storeKey(app.processIdentifier)
            chrome = store.chrome(for: key) ?? PaneLocator.Chrome.measured[key]
        }
        locator = PaneLocator(chrome: chrome)
        updateScale()

        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.restack()
                self?.changed()
            }
        }
    }

    public func paneResized(pixelWidth: Int, pixelHeight: Int) {
        let pixels = CGSize(width: pixelWidth, height: pixelHeight)
        guard pixels != panePixels else { return }
        panePixels = pixels
        changed()
    }

    public func point(pixelX x: Double, y: Double) -> CGPoint {
        CGPoint(x: x / scale, y: y / scale)
    }

    public func contains(_ local: CGPoint) -> Bool {
        locator.isInside(local)
    }

    public func pointerSeen(atPixelX x: Double, y: Double) {
        let now = CACurrentMediaTime()
        locator.reported(local: point(pixelX: x, y: y), pointer: HostWindows.pointerLocation, time: now)
        schedule(at: now)
    }

    public func close() {
        onShowing = nil
        timer?.invalidate()
        timer = nil
        step = .stopped
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    private var paneSize: CGSize {
        CGSize(width: panePixels.width / scale, height: panePixels.height / scale)
    }

    private var hasRoom: Bool {
        placement.shown && paneSize.width > 1 && paneSize.height - reservedBottom > 1
    }

    private func changed() {
        let now = CACurrentMediaTime()
        pace.poke(at: now)
        updateLayout()
        follow(at: now)
        schedule(at: now)
    }

    private func tick() {
        let now = CACurrentMediaTime()
        if hasRoom, HostWindows.pointerIsPressed { pace.poke(at: now) }
        measure(at: now)
        if hasRoom, pace.followIsDue(at: now) { follow(at: now) }
        schedule(at: now)
    }

    private func schedule(at now: Double) {
        let next = pace.step(at: now, following: hasRoom, awaitingPointer: locator.isWaiting)
        guard next != step else { return }
        step = next
        timer?.invalidate()
        timer = nil
        guard let interval = next.interval else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = next.tolerance
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func measure(at now: Double) {
        let pointer = HostWindows.pointerLocation
        guard let local = locator.restingReport(pointer: pointer, time: now),
              let window = HostWindows.window(under: pointer, excluding: getpid()) else { return }
        if let expected = locator.isMeasured ? host?.pid : pinnedPid(), window.pid != expected { return }
        if window.id != host?.window { locator.forgetMeasurement() }
        host = (window.id, window.pid)
        hostBounds = window.bounds
        let rescaled = updateScale()
        updateLayout()
        let touchesTop = locator.touchesTop, touchesRight = locator.touchesRight
        guard !rescaled,
              locator.measure(CGPoint(x: pointer.x - local.x - window.bounds.minX, y: pointer.y - local.y - window.bounds.minY)),
              let chrome = locator.chrome else { return }
        let key = Self.storeKey(window.pid)
        store.save(chrome.replacing(store.chrome(for: key) ?? PaneLocator.Chrome.measured[key], top: touchesTop, right: touchesRight), for: key)
        pace.poke(at: now)
    }

    private func updateLayout() {
        locator.update(PaneLocator.Layout(windowSize: hostBounds.size, paneSize: paneSize, rect: placement.rect))
    }

    private func follow(at now: Double) {
        guard hasRoom else { return hide() }
        let state = isShowing ? host.flatMap { HostWindows.state(of: $0.window) } : searchedState()
        if state != hostState {
            hostState = state
            pace.poke(at: now)
        }
        guard let state, state.onScreen, state.bounds.width >= paneSize.width, state.bounds.height >= paneSize.height,
              placement.isDisplayed(hostTitle: state.title) else { return hide() }
        hostBounds = state.bounds
        updateLayout()
        guard let origin = locator.origin else { return hide() }
        let height = paneSize.height - max(reservedBottom, 0)
        let top = hostBounds.minY + origin.y
        let frame = CGRect(x: hostBounds.minX + origin.x, y: HostWindows.primaryHeight - top - height, width: paneSize.width, height: height)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        if !panel.isVisible {
            panel.orderFrontRegardless()
            restack()
        }
        report(showing: true)
    }

    private func hide() {
        if panel.isVisible { panel.orderOut(nil) }
        report(showing: false)
    }

    private func report(showing: Bool) {
        guard showing != isShowing else { return }
        isShowing = showing
        onShowing?(showing)
    }

    private func searchedState() -> HostWindowState? {
        guard let pid = pinnedPid() ?? host?.pid else { return nil }
        let windows = HostWindows.windows(of: pid).filter { window in
            let scale = HostWindows.scale(at: CGPoint(x: window.bounds.midX, y: window.bounds.midY)) ?? self.scale
            return window.bounds.width * scale >= panePixels.width && window.bounds.height * scale >= panePixels.height
        }
        guard let found = placement.host(among: windows, current: host?.window) else { return nil }
        if found.id != host?.window {
            host = (found.id, pid)
            hostBounds = found.bounds
            locator.forgetMeasurement()
            updateScale()
        }
        return HostWindowState(bounds: found.bounds, onScreen: true, title: found.title)
    }

    private func pinnedPid() -> pid_t? {
        guard let hostBundleID else { return nil }
        if pinnedApp?.isTerminated != false { pinnedApp = Self.runningApplication(hostBundleID) }
        return pinnedApp?.processIdentifier
    }

    private func restack() {
        guard let host, panel.isVisible else { return }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == host.pid {
            panel.level = .floating
        } else {
            panel.level = .normal
            panel.order(.above, relativeTo: Int(host.window))
        }
    }

    @discardableResult
    private func updateScale() -> Bool {
        guard let found = HostWindows.scale(at: CGPoint(x: hostBounds.midX, y: hostBounds.midY)), found != scale else { return false }
        scale = found
        return true
    }

    private static func runningApplication(_ bundleID: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    private static func storeKey(_ pid: pid_t) -> String {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? unknownHost
    }
}
