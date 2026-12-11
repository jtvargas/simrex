import CSimHost
import Foundation
import SimHostKit
import SimRexCore

actor TouchQueue {
    private static let silenceLimit = Duration.seconds(8)
    private static let wheelLift = Duration.milliseconds(120)
    private static let wheelStep = 0.035
    private static let swipeStep = Duration.milliseconds(16)

    private let executor = DispatchSerialQueue(label: "simrex.display.input", qos: .userInteractive)
    private let link: DeviceLink
    private let events: any EventSink
    private var board = FingerBoard()
    private var wheels: [Int: (point: UnitPoint, turn: Int)] = [:]
    private var watchdog: Task<Void, Never>?

    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    init(link: DeviceLink, events: any EventSink) {
        self.link = link
        self.events = events
    }

    func touch(_ phase: TouchPhase, at point: UnitPoint, by client: ClientInfo) throws {
        try place(phase, at: point, by: client, homeEdge: true)
        announce("touch", phase: phase, at: point.clamped, by: client)
    }

    func tap(at point: UnitPoint, hold: Duration, by client: ClientInfo) async throws {
        try place(.down, at: point, by: client, homeEdge: false)
        announce("tap", phase: nil, at: point.clamped, by: client)
        try? await Task.sleep(for: hold)
        try place(.up, at: point, by: client, homeEdge: false)
    }

    func swipe(from start: UnitPoint, to end: UnitPoint, duration: Duration, by client: ClientInfo) async throws {
        let steps = max(Int((duration / Self.swipeStep).rounded()), 2)
        try touch(.down, at: start, by: client)
        for step in 1...steps {
            try? await Task.sleep(for: Self.swipeStep)
            let share = Double(step) / Double(steps)
            try touch(.move, at: UnitPoint(x: start.x + (end.x - start.x) * share, y: start.y + (end.y - start.y) * share), by: client)
        }
        try touch(.up, at: end, by: client)
    }

    func pinch(_ phase: TouchPhase, first: UnitPoint, second: UnitPoint) throws {
        let orientation = link.orientation
        let sent = link.touchscreen.touch(Self.phase(phase), at: orientation.framebufferPoint(first.clamped),
                                          and: orientation.framebufferPoint(second.clamped), on: link.panel)
        guard sent else { throw DisplayFailure.refused("the pinch") }
    }

    func scroll(at point: UnitPoint, lines: Double, by client: ClientInfo) throws {
        let moved: UnitPoint
        let turn: Int
        if let wheel = wheels[client.id] {
            moved = UnitPoint(x: wheel.point.x, y: wheel.point.y - lines * Self.wheelStep).clamped
            turn = wheel.turn + 1
        } else {
            guard board.finger(of: client.id) == nil else { return }
            try place(.down, at: point, by: client, homeEdge: false)
            announce("touch", phase: .down, at: point.clamped, by: client)
            moved = UnitPoint(x: point.x, y: point.y - lines * Self.wheelStep).clamped
            turn = 0
        }
        wheels[client.id] = (moved, turn)
        try touch(.move, at: moved, by: client)
        Task { [weak self] in
            try? await Task.sleep(for: Self.wheelLift)
            await self?.liftWheel(of: client, turn: turn)
        }
    }

    func release(client id: Int) {
        wheels[id] = nil
        guard let finger = board.finger(of: id) else { return }
        lift(finger)
    }

    func releaseAll() {
        wheels = [:]
        for finger in board.fingers.values { lift(finger) }
        watchdog?.cancel()
        watchdog = nil
    }

    private func liftWheel(of client: ClientInfo, turn: Int) {
        guard let wheel = wheels[client.id], wheel.turn == turn else { return }
        wheels[client.id] = nil
        try? touch(.up, at: wheel.point, by: client)
    }

    private func place(_ phase: TouchPhase, at point: UnitPoint, by client: ClientInfo, homeEdge: Bool) throws {
        let interface = point.clamped
        let orientation = link.orientation
        let edge = homeEdge ? HomeGesture.edge(forTouchStartingAt: interface, interface: orientation) : 0
        guard let contact = board.apply(phase, at: orientation.framebufferPoint(interface), edge: edge, by: client, now: .now) else { return }
        watch()
        guard send(contact) else { throw DisplayFailure.refused("the touch") }
    }

    private func send(_ contact: FingerBoard.Contact) -> Bool {
        switch contact {
        case .one(let phase, let point, let edge):
            link.touchscreen.touch(Self.phase(phase), at: point, on: link.panel, edge: SHEdge(rawValue: edge) ?? .none)
        case .two(let first, let second):
            link.touchscreen.touch(.move, at: first, and: second, on: link.panel)
        }
    }

    private func lift(_ finger: FingerBoard.Finger) {
        guard let contact = board.apply(.up, at: finger.point, edge: 0, by: finger.owner, now: .now) else { return }
        _ = send(contact)
        announce("touch", phase: .up, at: link.orientation.interfacePoint(finger.point), by: finger.owner)
    }

    private func watch() {
        guard watchdog == nil, !board.isEmpty else { return }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, await self.liftSilentFingers() else { return }
            }
        }
    }

    private func liftSilentFingers() -> Bool {
        for finger in board.silent(since: ContinuousClock.now - Self.silenceLimit) {
            wheels[finger.owner.id] = nil
            lift(finger)
        }
        guard board.isEmpty else { return true }
        watchdog = nil
        return false
    }

    private func announce(_ kind: String, phase: TouchPhase?, at point: UnitPoint, by client: ClientInfo) {
        var data: JSONValue = ["kind": .string(kind), "x": .number(point.x), "y": .number(point.y),
                               "client": .string(client.name), "client_kind": .string(client.kind.rawValue)]
        if let phase { data["phase"] = .string(phase.rawValue) }
        events.publish(HostEvent(EventName.input, data, origin: client.id))
    }

    private static func phase(_ phase: TouchPhase) -> Touchscreen.Phase {
        switch phase {
        case .down: .down
        case .move: .move
        case .up: .up
        }
    }
}
