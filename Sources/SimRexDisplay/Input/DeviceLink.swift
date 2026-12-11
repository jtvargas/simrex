import Foundation
import IOSurface
import SimHostKit
import SimRexCore
import Synchronization

enum DisplayFailure {
    static let code = "display_unavailable"

    static func unavailable(_ detail: String) -> ToolFailure {
        ToolFailure(code, "SimulatorKit input is not available: \(detail)",
                    hint: "run `simrex doctor` to see which private framework or symbol is missing; ui_tap, ui_swipe and ui_type keep working through idb")
    }

    static func notRunning() -> ToolFailure {
        ToolFailure(code, "the display engine is not running for this simulator",
                    hint: "call sim_status to see why the display engine is down; ui_tap, ui_swipe and ui_type keep working through idb", retryable: true)
    }

    static func refused(_ what: String) -> ToolFailure {
        ToolFailure("input_refused", "SimulatorKit refused \(what)", hint: "call sim_status to check the simulator is still booted, then retry", retryable: true)
    }
}

final class FrameTracker: Sendable {
    private struct State {
        var orientation: DeviceOrientation?
        var lastFrame: ContinuousClock.Instant?
    }

    private let state = Mutex(State())
    private let onOrientation: @Sendable (DeviceOrientation) -> Void

    init(onOrientation: @escaping @Sendable (DeviceOrientation) -> Void) {
        self.onOrientation = onOrientation
    }

    var orientation: DeviceOrientation { state.withLock { $0.orientation } ?? .portrait }

    var lastFrameAge: Duration? { state.withLock { $0.lastFrame }.map { $0.duration(to: .now) } }

    func saw(_ frame: Frame) {
        let orientation = DeviceOrientation(interface: frame.orientation)
        let turned = state.withLock { state -> Bool in
            let turned = state.orientation != nil && state.orientation != orientation
            state.orientation = orientation
            state.lastFrame = .now
            return turned
        }
        if turned { onOrientation(orientation) }
    }
}

final class DeviceLink: Sendable {
    let simulator: Simulator
    let touchscreen: Touchscreen
    let panel: Panel
    let scale: Double
    private let tracker: FrameTracker
    private let screens: Screens

    init(udid: String, deviceSetPath: String, onOrientation: @escaping @Sendable (DeviceOrientation) -> Void) throws {
        do {
            simulator = try Simulator(udid: udid, deviceSetPath: deviceSetPath)
            touchscreen = try Touchscreen(simulator: simulator)
            let tracker = FrameTracker(onOrientation: onOrientation)
            self.tracker = tracker
            screens = try Screens(simulator: simulator, queue: DispatchQueue(label: "simrex.display.frames", qos: .utility)) { tracker.saw($0) }
        } catch {
            throw DisplayFailure.unavailable(error.description)
        }
        let frames = screens.current()
        guard let panel = frames.first?.panel ?? simulator.panels.first else {
            screens.stop()
            throw DisplayFailure.unavailable("the simulator has no screen with a framebuffer")
        }
        self.panel = panel
        scale = max(simulator.screenScale, 1)
    }

    var orientation: DeviceOrientation { tracker.orientation }

    var lastFrameAge: Duration? { tracker.lastFrameAge }

    var interfaceSize: (width: Double, height: Double) {
        let width = Double(panel.width) / scale, height = Double(panel.height) / scale
        return orientation.isLandscape ? (height, width) : (width, height)
    }

    func waitPastBootScreen(recentBoot: Duration = .seconds(180), limit: Duration = .seconds(45)) async {
        guard let booted = simulator.bootedAt, Date().timeIntervalSince(booted) < recentBoot.seconds else { return }
        let deadline = Deadline.after(limit)
        while !deadline.expired, !Task.isCancelled, showsBootScreen {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    func close() {
        screens.stop()
    }

    private var showsBootScreen: Bool {
        guard let surface = screens.current().first?.surface else { return true }
        return BootScreen.matches(surface)
    }
}

enum BootScreen {
    private static let cellsPerSide = 24
    private static let mostLitCells = 12
    private static let darkest: UInt8 = 10

    static func matches(_ surface: IOSurfaceRef) -> Bool {
        litCells(of: surface) <= mostLitCells
    }

    private static func litCells(of surface: IOSurfaceRef) -> Int {
        guard IOSurfaceLock(surface, .readOnly, nil) == KERN_SUCCESS else { return cellsPerSide * cellsPerSide }
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        let width = IOSurfaceGetWidth(surface), height = IOSurfaceGetHeight(surface)
        let rowBytes = IOSurfaceGetBytesPerRow(surface), pixelBytes = IOSurfaceGetBytesPerElement(surface)
        guard width >= cellsPerSide, height >= cellsPerSide, pixelBytes >= 3 else { return cellsPerSide * cellsPerSide }
        let pixels = IOSurfaceGetBaseAddress(surface).assumingMemoryBound(to: UInt8.self)
        var lit = 0
        for row in 0..<cellsPerSide {
            let y = (2 * row + 1) * height / (2 * cellsPerSide)
            for column in 0..<cellsPerSide {
                let x = (2 * column + 1) * width / (2 * cellsPerSide)
                let pixel = pixels + y * rowBytes + x * pixelBytes
                if max(pixel[0], pixel[1], pixel[2]) > darkest { lit += 1 }
            }
        }
        return lit
    }
}
