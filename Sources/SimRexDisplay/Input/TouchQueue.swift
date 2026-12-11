import CSimHost
import Foundation
import SimHostKit
import SimRexCore

actor TouchQueue {
    private static let wheelStep = 0.035
    private static let swipeStep = Duration.milliseconds(16)

    private let executor = DispatchSerialQueue(label: "simrex.display.input", qos: .userInteractive)
    private let orientation: @Sendable () -> DeviceOrientation
    private let send: @Sendable (TouchPhase, FingerBoard.Contact) -> Bool
    private let events: any EventSink
    private var held: FingerBoard?
    private var stopped = false

    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    init(link: DeviceLink, events: any EventSink) {
        self.init(events: events, orientation: { link.orientation }) { phase, contact in
            switch contact {
            case .one(let point, let edge):
                link.touchscreen.touch(Self.phase(phase), at: point, on: link.panel, edge: SHEdge(rawValue: edge) ?? .none)
            case .two(let first, let second):
                link.touchscreen.touch(Self.phase(phase), at: first, and: second, on: link.panel)
            }
        }
    }

    init(events: any EventSink, orientation: @escaping @Sendable () -> DeviceOrientation,
         send: @escaping @Sendable (TouchPhase, FingerBoard.Contact) -> Bool) {
        self.events = events
        self.orientation = orientation
        self.send = send
    }

    func checkAutomationInput(by client: ClientInfo) throws {
        try Task.checkCancellation()
        if client.kind != .pane, held?.owner.kind == .pane { throw FingerBoard.humanControl }
    }

    func touch(_ phase: TouchPhase, at point: UnitPoint, by client: ClientInfo) throws {
        try checkAutomationInput(by: client)
        if phase == .down {
            try begin(.touch, at: point, by: client)
        } else if let held, held.kind == .touch, held.owner.id == client.id {
            try update(phase, at: point, on: held)
        }
    }

    func tap(at point: UnitPoint, hold: Duration, by client: ClientInfo) async throws {
        try await perform(.tap, at: point, by: client) { _ in
            try await Task.sleep(for: hold)
        }
    }

    func swipe(from start: UnitPoint, to end: UnitPoint, duration: Duration, by client: ClientInfo) async throws {
        let steps = max(Int((duration / Self.swipeStep).rounded()), 2)
        try await perform(.swipe, at: start, by: client) { queue in
            for step in 1...steps {
                try await Task.sleep(for: Self.swipeStep)
                try Task.checkCancellation()
                guard let held = queue.held else { throw CancellationError() }
                let share = Double(step) / Double(steps)
                let point = UnitPoint(x: start.x + (end.x - start.x) * share, y: start.y + (end.y - start.y) * share)
                try queue.update(.move, at: point, on: held)
            }
        }
    }

    func pinch(_ phase: TouchPhase, first: UnitPoint, second: UnitPoint, by client: ClientInfo) throws {
        try checkAutomationInput(by: client)
        let orientation = orientation()
        let contact = FingerBoard.Contact.two(orientation.framebufferPoint(first.clamped), orientation.framebufferPoint(second.clamped))
        if phase == .down {
            try begin(.pinch, contact: contact, by: client)
        } else if let held, held.kind == .pinch, held.owner.id == client.id {
            try update(phase, contact: contact, on: held)
        }
    }

    func scroll(at point: UnitPoint, lines: Double, by client: ClientInfo) throws {
        try checkAutomationInput(by: client)
        let origin: UnitPoint
        if let held, held.owner.id == client.id {
            guard held.kind == .wheel, case .one(let position, _) = held.contact else { return }
            origin = orientation().interfacePoint(position)
        } else {
            try begin(.wheel, at: point, by: client)
            origin = point
        }
        guard let held else { return }
        try update(.move, at: UnitPoint(x: origin.x, y: origin.y - lines * Self.wheelStep), on: held)
    }

    func release(client id: Int) {
        if let held, held.owner.id == id { try? lift(held) }
    }

    func releaseAll() {
        stopped = true
        if let held { try? lift(held) }
    }

    private func perform(_ kind: FingerBoard.Kind, at point: UnitPoint, by client: ClientInfo,
                         motion: @escaping @Sendable (isolated TouchQueue) async throws -> Void) async throws {
        try checkAutomationInput(by: client)
        let gesture = try begin(kind, at: point, by: client)
        let task = Task { try await motion(self) }
        gesture.work = task
        do {
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try Task.checkCancellation()
            guard held === gesture else { throw CancellationError() }
            try lift(gesture)
        } catch {
            if held === gesture { try? lift(gesture) }
            if gesture.interruptedByHuman { throw FingerBoard.humanControl }
            throw error
        }
    }

    @discardableResult
    private func begin(_ kind: FingerBoard.Kind, at point: UnitPoint, by client: ClientInfo) throws -> FingerBoard {
        let orientation = orientation()
        let point = point.clamped
        let edge = kind == .touch || kind == .swipe ? HomeGesture.edge(forTouchStartingAt: point, interface: orientation) : 0
        let gesture = try begin(kind, contact: .one(orientation.framebufferPoint(point), edge: edge), by: client)
        announce(kind == .tap ? "tap" : "touch", phase: kind == .tap ? nil : .down, at: point, by: client)
        return gesture
    }

    @discardableResult
    private func begin(_ kind: FingerBoard.Kind, contact: FingerBoard.Contact, by client: ClientInfo) throws -> FingerBoard {
        guard !stopped else { throw CancellationError() }
        if let held {
            held.interruptedByHuman = client.kind == .pane && held.owner.kind != .pane
            try lift(held)
        }
        guard send(.down, contact) else { throw DisplayFailure.refused("the touch") }
        let gesture = FingerBoard(kind: kind, owner: client, contact: contact)
        held = gesture
        if let first = gesture.liftDeadline {
            gesture.work = Task { [weak self] in
                var deadline: ContinuousClock.Instant? = first
                while let next = deadline {
                    try await Task.sleep(until: next, clock: .continuous)
                    deadline = await self?.expire(at: .now)
                }
            }
        }
        return gesture
    }

    func expire(at now: ContinuousClock.Instant) -> ContinuousClock.Instant? {
        guard !Task.isCancelled, let gesture = held, let deadline = gesture.liftDeadline else { return nil }
        guard deadline <= now else { return deadline }
        try? lift(gesture)
        return nil
    }

    private func update(_ phase: TouchPhase, at point: UnitPoint, on gesture: FingerBoard) throws {
        guard case .one(_, let edge) = gesture.contact else { return }
        let point = point.clamped
        try update(phase, contact: .one(orientation().framebufferPoint(point), edge: edge), on: gesture)
        if phase == .move { announce("touch", phase: phase, at: point, by: gesture.owner) }
    }

    private func update(_ phase: TouchPhase, contact: FingerBoard.Contact, on gesture: FingerBoard) throws {
        gesture.contact = contact
        if phase == .up { return try lift(gesture) }
        guard send(.move, contact) else {
            try? lift(gesture)
            throw DisplayFailure.refused("the touch")
        }
        gesture.seen = .now
    }

    private func lift(_ gesture: FingerBoard) throws {
        held = nil
        gesture.work?.cancel()
        guard send(.up, gesture.contact) else { throw DisplayFailure.refused("the touch") }
        if gesture.kind != .tap, case .one(let point, _) = gesture.contact {
            announce("touch", phase: .up, at: orientation().interfacePoint(point), by: gesture.owner)
        }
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
