import Dispatch
import QuartzCore
import SimHostKit
import SimRexCore

@MainActor
package final class InlineScreen {
    package nonisolated static let imageID = KittyImage.id
    private static let period = 1.0 / 60
    package nonisolated static let replyTimeout = 2.0

    package var onUnsupported: (() -> Void)?
    package private(set) var orientation = DeviceOrientation.portrait
    package var isShowing: Bool { placement != nil }

    private let write: @MainActor (String) -> Void
    private let worker = DispatchQueue(label: "simrex.inline", qos: .userInteractive)
    private let rasterizer = InlineRasterizer()
    private let timer = DispatchSource.makeTimerSource(queue: .main)
    private let mailbox = FrameMailbox()
    private var screens: Screens?
    private var viewport: InlineViewport?
    private var placement: (viewport: InlineViewport, layout: InlinePlacement)?
    private var latest: Frame?
    private var touches: [InlineTouch] = []
    private var dirty = false
    private var nextFrame = 0.0
    private var scheduled: Double?
    private var confirmed = false
    private var awaitingReply = false
    private var rendering: KittyImage?
    private var discardRender = false
    private var submitted: KittyImage?

    package init(write: @escaping @MainActor (String) -> Void) {
        self.write = write
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
        timer.activate()
    }

    package func resume(udid: String, deviceSetPath: String, viewport: InlineViewport) throws {
        guard viewport != self.viewport else { return }
        if screens == nil {
            let mailbox = mailbox
            do {
                let simulator = try Simulator(udid: udid, deviceSetPath: deviceSetPath)
                screens = try Screens(simulator: simulator) { [weak self] frame in
                    guard mailbox.put(frame) else { return }
                    DispatchQueue.main.async { self?.scheduleFrame() }
                }
            } catch {
                throw ToolFailure("display_unavailable", "The simulator screen could not be opened: \(error)", hint: "run `simrex doctor` to check Xcode compatibility")
            }
        }
        // Keep the previous image until the same Kitty ID is replaced on resize.
        if self.viewport == nil, awaitingReply { schedule(CACurrentMediaTime() + Self.replyTimeout) }
        self.viewport = viewport
        if !confirmed, !awaitingReply { send(KittyImage.query) }
        requestFrame()
    }

    package func pause() {
        guard screens != nil else { return }
        screens?.stop()
        screens = nil
        _ = mailbox.take()
        viewport = nil
        latest = nil
        dirty = false
        discardRender = rendering != nil
        touches.removeAll()
        if placement != nil { write(KittyImage.delete) }
        placement = nil
        // A hidden terminal may defer its reply. Keep ownership, but stop the clock.
        schedule(nil)
    }

    package func close() {
        pause()
        onUnsupported = nil
        timer.cancel()
        rendering?.unlink()
        rendering = nil
        submitted?.unlink()
        submitted = nil
    }

    package func acknowledge(_ success: Bool) {
        guard awaitingReply else { return }
        awaitingReply = false
        submitted = nil
        schedule(nil)
        guard success else { return unsupported() }
        confirmed = true
        scheduleFrame()
    }

    package func locate(_ point: CGPoint) -> (inside: UnitPoint?, nearest: UnitPoint?) {
        guard let placement, placement.viewport == viewport else { return (nil, nil) }
        let hit = placement.layout.locate(point)
        return (hit.inside, hit.nearest)
    }

    package func showTouch(kind: String, phase: String?, at point: UnitPoint, client: String) {
        guard screens != nil else { return }
        let now = CACurrentMediaTime()
        let lifts = kind == "tap" || phase == TouchPhase.up.rawValue
        let touch = InlineTouch(client: client, point: point.clamped, lift: lifts ? now : now + TouchMark.longestHold)
        if let index = touches.lastIndex(where: { $0.client == client && $0.lift > now }) {
            touches[index] = touch
        } else {
            touches.append(touch)
        }
        requestFrame()
    }

    private func unsupported() {
        let fallback = onUnsupported
        close()
        fallback?()
    }

    private func send(_ command: String) {
        awaitingReply = true
        schedule(CACurrentMediaTime() + Self.replyTimeout)
        write(command)
    }

    private func requestFrame() {
        dirty = true
        scheduleFrame()
    }

    private func scheduleFrame() {
        guard screens != nil, !awaitingReply, rendering == nil else { return }
        // While blocked, leave the mailbox full so producers replace its frame
        // without dispatching another main-thread callback for each update.
        if let frame = mailbox.take() {
            latest = frame
            dirty = true
        }
        guard latest != nil else { return }
        if dirty {
            let now = CACurrentMediaTime()
            if now >= nextFrame {
                schedule(nil)
                render(at: now)
            } else {
                schedule(nextFrame)
            }
        } else if let lift = touches.lazy.map(\.lift).min() {
            schedule(max(nextFrame, lift + TouchMark.impactHold))
        }
    }

    private func schedule(_ when: Double?) {
        guard scheduled != when else { return }
        scheduled = when
        guard let when else { return timer.schedule(deadline: .distantFuture) }
        timer.schedule(deadline: .now() + max(0, when - CACurrentMediaTime()), leeway: .microseconds(200))
    }

    private func tick() {
        guard let when = scheduled else { return }
        scheduled = nil
        let now = CACurrentMediaTime()
        guard now >= when else { return schedule(when) }
        if awaitingReply { return unsupported() }
        render(at: now)
    }

    private func render(at now: Double) {
        guard let frame = latest, let viewport else { return }
        let layout = InlinePlacement(viewport: viewport, framebuffer: CGSize(width: frame.panel.width, height: frame.panel.height),
                                     orientation: DeviceOrientation(interface: frame.orientation))
        guard let image = KittyImage(layout) else { return unsupported() }
        rendering = image
        discardRender = false
        dirty = false
        nextFrame = max(nextFrame + Self.period, now + Self.period * 0.75)
        touches.removeAll { now >= $0.end }
        worker.async { [weak self, rasterizer, touches] in
            let ok = rasterizer.draw(frame.surface, into: image, touches: touches, now: now)
            DispatchQueue.main.async { self?.present(image, in: viewport, success: ok) }
        }
    }

    private func present(_ image: KittyImage, in viewport: InlineViewport, success: Bool) {
        guard rendering === image else { return }
        rendering = nil
        guard !discardRender, viewport == self.viewport else { return scheduleFrame() }
        guard success else { return unsupported() }
        orientation = image.placement.orientation
        placement = (viewport, image.placement)
        submitted = image
        send(image.command)
    }
}
