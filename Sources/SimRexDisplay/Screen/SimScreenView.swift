import AppKit
import IOSurface
import QuartzCore
import SimHostKit
import SimRexCore

@MainActor
public final class SimScreenView: NSView {
    public private(set) var orientation = DeviceOrientation.portrait
    public private(set) var frameCount = 0
    public var onFirstFrame: (() -> Void)?
    public var cornerRadius: CGFloat = 0 { didSet { layoutScreen() } }

    private let screenLayer = CALayer()
    private let mailbox = FrameMailbox()
    private let simulator: Simulator
    private var screens: Screens?
    private var framebuffer: CGSize
    private var marks: [String: TouchMark] = [:]

    public init(udid: String, deviceSetPath: String) throws {
        do { simulator = try Simulator(udid: udid, deviceSetPath: deviceSetPath) } catch {
            throw DisplayFailure.unavailable(error.description)
        }
        framebuffer = simulator.panels.first.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
        super.init(frame: .zero)
        wantsLayer = true
        layer?.isOpaque = false
        screenLayer.contentsGravity = .resize
        screenLayer.backgroundColor = .black
        screenLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull(), "cornerRadius": NSNull()]
        layer?.addSublayer(screenLayer)
        screens = try watch()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("SimScreenView is created in code")
    }

    public override var isFlipped: Bool { true }

    public var screenRect: CGRect { fit.screenRect }

    public func interfacePoint(at viewPoint: CGPoint) -> UnitPoint? {
        fit.interfacePoint(at: viewPoint)
    }

    public func nearestInterfacePoint(to viewPoint: CGPoint) -> UnitPoint? {
        fit.nearestInterfacePoint(to: viewPoint)
    }

    public func showTouch(kind: String, phase: String?, at point: UnitPoint, client: String) {
        let lifts = kind == "tap" || phase == TouchPhase.up.rawValue
        let mark: TouchMark
        if let held = marks[client], !held.isLifted {
            mark = held
            mark.move(to: point.clamped)
        } else {
            mark = TouchMark(at: point.clamped)
            marks[client] = mark
            screenLayer.addSublayer(mark.layer)
            if !lifts { expire(mark, of: client, after: TouchMark.longestHold) }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        place(mark)
        CATransaction.commit()
        if lifts { lift(mark, of: client) }
    }

    public func pause() {
        screens?.stop()
        screens = nil
        _ = mailbox.take()
    }

    public func resume() throws {
        guard screens == nil else { return }
        _ = mailbox.take()
        screens = try watch()
    }

    public func stop() {
        pause()
        for mark in marks.values { mark.layer.removeFromSuperlayer() }
        marks = [:]
    }

    private func watch() throws -> Screens {
        let mailbox = mailbox
        do {
            return try Screens(simulator: simulator) { [weak self] frame in
                guard mailbox.put(frame) else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.drain() } }
            }
        } catch {
            throw DisplayFailure.unavailable(error.description)
        }
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutScreen()
    }

    private var fit: ScreenFit {
        ScreenFit(view: bounds.size, framebuffer: framebuffer, orientation: orientation)
    }

    private func drain() {
        guard screens != nil, let frame = mailbox.take() else { return }
        let size = CGSize(width: frame.panel.width, height: frame.panel.height)
        let turned = DeviceOrientation(interface: frame.orientation)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if size != framebuffer || turned != orientation {
            framebuffer = size
            orientation = turned
            layoutScreen()
        }
        screenLayer.contents = nil
        screenLayer.contents = frame.surface
        CATransaction.commit()
        frameCount += 1
        if frameCount == 1 { onFirstFrame?() }
    }

    private func layoutScreen() {
        let fit = fit
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screenLayer.bounds = fit.layerBounds
        screenLayer.position = fit.center
        screenLayer.setAffineTransform(CGAffineTransform(rotationAngle: fit.orientation.clockwiseDegreesToUpright * .pi / 180))
        screenLayer.cornerRadius = cornerRadius
        screenLayer.masksToBounds = cornerRadius > 0
        for mark in marks.values { place(mark) }
        CATransaction.commit()
    }

    private func place(_ mark: TouchMark) {
        let fit = fit
        let bounds = fit.layerBounds
        mark.place(at: fit.layerPoint(for: mark.point), diameter: 2 * TouchMark.fingertipRadius * min(bounds.width, bounds.height))
    }

    private func lift(_ mark: TouchMark, of client: String) {
        mark.lift { [weak self] in
            mark.layer.removeFromSuperlayer()
            guard let self else { return }
            if self.marks[client] === mark { self.marks[client] = nil }
        }
    }

    private func expire(_ mark: TouchMark, of client: String, after delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak mark] in
            MainActor.assumeIsolated {
                guard let self, let mark, !mark.isLifted, self.marks[client] === mark else { return }
                let silent = CACurrentMediaTime() - mark.lastSeen
                if silent >= TouchMark.longestHold { self.lift(mark, of: client) } else { self.expire(mark, of: client, after: TouchMark.longestHold - silent) }
            }
        }
    }
}
