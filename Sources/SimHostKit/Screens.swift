// Vendored from https://github.com/InsaneArts/simhost @ 2b0009490c8464c9a4db46779f8c30d2601c9bf4 (MIT; see ThirdParty/simhost/LICENSE and NOTICE).
// Modified by SimRex: the framebuffer surface is taken with `unsafeDowncast`, which the Swift 6.2 compiler asks for, and the
// surfaces are kept between frames, because asking SimulatorKit for one is a round trip to another process.
import Foundation
import IOSurface

/// A new picture on one panel. `surface` is the simulator's live framebuffer: it is shared
/// memory, so reading it costs no copy, and the simulator draws the next picture into it.
public struct Frame: @unchecked Sendable {
    public let panel: Panel
    public let surface: IOSurfaceRef
    /// How the interface is turned inside the framebuffer.
    public let orientation: Orientation
    /// When simhost saw the picture, in nanoseconds of `DispatchTime.now().uptimeNanoseconds`.
    public let time: UInt64
}

/// Watches the simulator's panels and reports each new picture as the simulator draws it.
///
/// SimulatorKit calls back on every frame it composes. A callback can arrive a moment before
/// the picture is in the surface, and several callbacks can arrive at once for a picture that
/// was already reported. So when the surface's seed has not changed, simhost looks again after
/// 2 and 30 ms, then asks SimulatorKit for the surfaces once more and stops. When the interface
/// turns, the panel is reported again with its new orientation, also when its picture has not
/// changed yet.
public final class Screens: @unchecked Sendable {
    private let simulator: Simulator
    private let queue: DispatchQueue
    private let onFrame: @Sendable (Frame) -> Void
    private var descriptors: [NSObject] = []
    private var callbacks: [ObjectIdentifier: UUID] = [:]
    private var live: [(descriptor: NSObject, panel: Panel, surface: IOSurfaceRef)] = []
    private var seeds: [Panel: UInt32] = [:]
    private var orientations: [Panel: Orientation] = [:]
    private var recheck: UInt64 = 0
    private let panels: Set<Panel>
    private let onQueue = DispatchSpecificKey<Bool>()

    /// `onFrame` runs on `queue`.
    public init(simulator: Simulator, queue: DispatchQueue = DispatchQueue(label: "simhost.screens", qos: .userInteractive),
                onFrame: @escaping @Sendable (Frame) -> Void) throws(SimHostError) {
        guard simulator.isBooted else { throw SimHostError("\(simulator.name) is not booted") }
        self.simulator = simulator
        self.queue = queue
        self.onFrame = onFrame
        self.panels = Set(simulator.panels)
        queue.setSpecific(key: onQueue, value: true)
        try queue.sync { Result { () throws(SimHostError) in try attach() } }.get()
    }

    deinit { stop() }

    /// The panels that have a live picture now, with their surfaces.
    public func current() -> [Frame] {
        queue.sync {
            if live.isEmpty { refresh() }
            return live.map { frame($0.panel, $0.surface, orientation: orientations[$0.panel] ?? .portrait) }
        }
    }

    public func stop() {
        if DispatchQueue.getSpecific(key: onQueue) == true { detach() } else { queue.sync { detach() } }
    }

    private func detach() {
        let unregister = NSSelectorFromString("unregisterScreenCallbacksWithUUID:")
        for descriptor in descriptors {
            if let uuid = callbacks[ObjectIdentifier(descriptor)], descriptor.responds(to: unregister) {
                descriptor.perform(unregister, with: uuid)
            }
        }
        descriptors = []
        callbacks = [:]
        live = []
        recheck &+= 1
    }

    private func attach() throws(SimHostError) {
        guard let io = simulator.device.perform(NSSelectorFromString("io"))?.takeUnretainedValue() as? NSObject else {
            throw SimHostError("the simulator has no IO client")
        }
        io.perform(NSSelectorFromString("updateIOPorts"))
        let ports = io.value(forKey: "deviceIOPorts") as? [NSObject] ?? []
        descriptors = ports.compactMap { port in
            guard port.responds(to: NSSelectorFromString("portIdentifier")),
                  "\(port.perform(NSSelectorFromString("portIdentifier"))!.takeUnretainedValue())" == "com.apple.framebuffer.display",
                  let descriptor = port.perform(NSSelectorFromString("descriptor"))?.takeUnretainedValue() as? NSObject,
                  descriptor.responds(to: NSSelectorFromString("framebufferSurface")),
                  descriptor.responds(to: #selector(FramebufferDescriptor.registerScreenCallbacks))
            else { return nil }
            return descriptor
        }
        guard !descriptors.isEmpty else { throw SimHostError("the simulator has no framebuffer") }
        for descriptor in descriptors {
            let uuid = UUID()
            callbacks[ObjectIdentifier(descriptor)] = uuid
            unsafeBitCast(descriptor, to: FramebufferDescriptor.self).registerScreenCallbacks(
                uuid: uuid, callbackQueue: queue,
                frameCallback: { [weak self] in self?.look(attempt: 0, generation: nil) },
                surfacesChangedCallback: { [weak self] in
                    self?.refresh()
                    self?.look(attempt: 0, generation: nil)
                },
                propertiesChangedCallback: { [weak self] in self?.turned() })
        }
        refresh()
        look(attempt: 0, generation: nil)
    }

    /// Asks SimulatorKit for the live surface of each panel. A descriptor whose surface is not a
    /// native panel, such as Xcode 27's 7680x4320 presentation surface, is left out.
    private func refresh() {
        let previous = live
        live = descriptors.compactMap { descriptor in
            guard let (panel, surface) = surface(of: descriptor) else { return nil }
            if orientations[panel] == nil { orientations[panel] = Self.orientation(of: descriptor) }
            if !previous.contains(where: { $0.panel == panel && $0.surface === surface }) { seeds[panel] = nil }
            return (descriptor, panel, surface)
        }
    }

    private func surface(of descriptor: NSObject) -> (panel: Panel, surface: IOSurfaceRef)? {
        guard let object = descriptor.perform(NSSelectorFromString("framebufferSurface"))?.takeUnretainedValue() else { return nil }
        let surface = unsafeDowncast(object, to: IOSurfaceRef.self)
        let panel = Panel(width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface))
        guard panel.width > 0, panels.isEmpty || panels.contains(panel) else { return nil }
        return (panel, surface)
    }

    /// The interface turned on some panel. SimulatorKit calls this for each panel at once.
    private func turned() {
        refresh()
        for entry in live {
            let orientation = Self.orientation(of: entry.descriptor)
            guard orientations[entry.panel] != orientation else { continue }
            orientations[entry.panel] = orientation
            onFrame(frame(entry.panel, entry.surface, orientation: orientation))
        }
    }

    private func frame(_ panel: Panel, _ surface: IOSurfaceRef, orientation: Orientation) -> Frame {
        Frame(panel: panel, surface: surface, orientation: orientation, time: DispatchTime.now().uptimeNanoseconds)
    }

    private static func orientation(of descriptor: NSObject) -> Orientation {
        guard let properties = unsafeBitCast(descriptor, to: FramebufferDescriptor.self).screenProperties else { return .portrait }
        return Orientation(rawValue: UInt8(truncatingIfNeeded: unsafeBitCast(properties, to: ScreenProperties.self).uiOrientation)) ?? .portrait
    }

    /// Reports each panel whose picture changed. When none did, looks again a moment later.
    private func look(attempt: Int, generation: UInt64?) {
        if generation == nil { recheck &+= 1 }
        else if generation != recheck { return }
        let delays = [2, 30]
        if attempt == delays.count { refresh() }
        let now = DispatchTime.now().uptimeNanoseconds
        var reported = false
        for entry in live {
            let seed = IOSurfaceGetSeed(entry.surface)
            guard seeds[entry.panel] != seed else { continue }
            seeds[entry.panel] = seed
            reported = true
            onFrame(Frame(panel: entry.panel, surface: entry.surface, orientation: orientations[entry.panel] ?? .portrait, time: now))
        }
        guard !reported, attempt < delays.count else { return }
        let generation = recheck
        queue.asyncAfter(deadline: .now() + .milliseconds(delays[attempt])) { [weak self] in
            self?.look(attempt: attempt + 1, generation: generation)
        }
    }
}

/// SimulatorKit's framebuffer descriptor, as much of it as simhost calls.
@objc protocol FramebufferDescriptor {
    @objc(registerScreenCallbacksWithUUID:callbackQueue:frameCallback:surfacesChangedCallback:propertiesChangedCallback:)
    func registerScreenCallbacks(uuid: UUID, callbackQueue: DispatchQueue,
                                 frameCallback: @convention(block) @escaping () -> Void,
                                 surfacesChangedCallback: @convention(block) @escaping () -> Void,
                                 propertiesChangedCallback: @convention(block) @escaping () -> Void)
    var screenProperties: AnyObject? { get }
}

/// SimulatorKit's properties of one screen.
@objc protocol ScreenProperties {
    /// 1 portrait, 2 upside down, 3 landscape left, 4 landscape right. Others have no interface.
    var uiOrientation: UInt32 { get }
}
