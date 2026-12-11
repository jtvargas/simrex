import Foundation
import SimHostKit
import SimRexCore
import Synchronization

public func makeInputEngine(_ context: SimContext) -> any HostEngine & InputInjecting {
    InputEngine(context: context)
}

public final class InputEngine: HostEngine, InputInjecting, AutomationInputChecking {
    private static let buttonHold = Duration.milliseconds(90)
    private static let rotationSettle = Duration.seconds(2)

    private struct Session: Sendable {
        let link: DeviceLink
        let touches: TouchQueue
        let keyboard: Keyboard
    }

    public let name = "display"
    private let context: SimContext
    private let session = Mutex<Session?>(nil)

    public init(context: SimContext) {
        self.context = context
    }

    public func start() async throws {
        guard session.withLock({ $0 == nil }) else { return }
        let events = context.events
        let link = try DeviceLink(udid: context.udid, deviceSetPath: context.record.setPath) { orientation in
            events.publish(HostEvent(EventName.orientation, ["orientation": .string(orientation.rawValue)]))
        }
        await link.waitPastBootScreen()
        let started = Session(link: link, touches: TouchQueue(link: link, events: events), keyboard: Keyboard(link: link, context: context))
        session.withLock { $0 = started }
    }

    public func stop() async {
        guard let running = session.withLock({ current -> Session? in defer { current = nil }; return current }) else { return }
        await running.touches.releaseAll()
        await running.keyboard.stop()
        running.link.close()
    }

    public func status() async -> JSONValue {
        guard let running = session.withLock({ $0 }) else {
            return ["rung": "down", "orientation": .null, "screen": .null, "last_frame_age_ms": .null]
        }
        let size = running.link.interfaceSize
        return [
            "rung": "simulatorkit",
            "orientation": .string(running.link.orientation.rawValue),
            "screen": ["width": .number(size.width), "height": .number(size.height), "scale": .number(running.link.scale)],
            "last_frame_age_ms": running.link.lastFrameAge.map { JSONValue($0.milliseconds) } ?? .null,
        ]
    }

    public func clientDisconnected(_ client: ClientInfo) async {
        guard let running = session.withLock({ $0 }) else { return }
        await running.touches.release(client: client.id)
        await running.keyboard.release(client: client.id)
    }

    public func checkAutomationInput(by client: ClientInfo) async throws {
        try await session.withLock { $0 }?.touches.checkAutomationInput(by: client)
    }

    public func touch(_ phase: TouchPhase, at point: UnitPoint, by client: ClientInfo) async throws {
        try await running().touches.touch(phase, at: point, by: client)
    }

    public func tap(at point: UnitPoint, holdMilliseconds: Int = 60, by client: ClientInfo) async throws {
        try await running().touches.tap(at: point, hold: .milliseconds(max(holdMilliseconds, 1)), by: client)
    }

    public func swipe(from start: UnitPoint, to end: UnitPoint, durationMilliseconds: Int, by client: ClientInfo) async throws {
        try await running().touches.swipe(from: start, to: end, duration: .milliseconds(min(max(durationMilliseconds, 0), 10_000)), by: client)
    }

    public func press(_ button: HardwareButton, by client: ClientInfo) async throws {
        let link = try running().link
        let (page, usage) = button.hidUsage
        guard link.touchscreen.button(page: page, usage: usage, down: true) else { throw DisplayFailure.refused("the \(button.rawValue) button") }
        try? await Task.sleep(for: Self.buttonHold)
        guard link.touchscreen.button(page: page, usage: usage, down: false) else { throw DisplayFailure.refused("the \(button.rawValue) button") }
    }

    public func key(usage: UInt32, down: Bool, by client: ClientInfo) async throws {
        try await running().keyboard.key(usage: usage, down: down, by: client.id)
    }

    public func type(_ text: String, by client: ClientInfo) async throws {
        try await running().keyboard.type(text, by: client.id)
    }

    public func rotate(to orientation: DeviceOrientation) async throws {
        let link = try running().link
        guard link.simulator.rotate(to: orientation.heldToShowInterface) else { throw DisplayFailure.refused("the rotation") }
        let deadline = Deadline.after(Self.rotationSettle)
        while link.orientation != orientation, !deadline.expired, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    public func lastFrameAge() async -> Duration? {
        session.withLock { $0 }?.link.lastFrameAge
    }

    public func handlers() -> [String: ToolHandler] {
        [
            HostMethod.inputTouch: { [self] call in
                let params = try call.decode(TouchParams.self)
                try await touch(params.phase, at: UnitPoint(x: params.x, y: params.y), by: call.client)
                return Self.done
            },
            HostMethod.inputPinch: { [self] call in
                let params = try call.decode(PinchParams.self)
                try await running().touches.pinch(params.phase, first: UnitPoint(x: params.x1, y: params.y1),
                                                  second: UnitPoint(x: params.x2, y: params.y2), by: call.client)
                return Self.done
            },
            HostMethod.inputScroll: { [self] call in
                let params = try call.decode(ScrollParams.self)
                try await running().touches.scroll(at: UnitPoint(x: params.x, y: params.y), lines: params.lines, by: call.client)
                return Self.done
            },
            HostMethod.inputKey: { [self] call in
                let params = try call.decode(KeyParams.self)
                try await key(usage: params.usage, down: params.down, by: call.client)
                return Self.done
            },
            HostMethod.inputText: { [self] call in
                let params = try call.decode(TextParams.self)
                try await running().keyboard.type(params.text, paste: params.paste ?? false, by: call.client.id)
                return Self.done
            },
            HostMethod.inputButton: { [self] call in
                let params = try call.decode(ButtonParams.self)
                try await press(params.button, by: call.client)
                return Self.done
            },
            HostMethod.inputRotate: { [self] call in
                let params = try call.decode(RotateParams.self)
                let before = try running().link.orientation
                try await rotate(to: params.orientation)
                let now = try running().link.orientation
                var result: JSONValue = ["orientation": .string(now.rawValue), "requested": .string(params.orientation.rawValue)]
                if before == params.orientation { result["already"] = true }
                if now != params.orientation {
                    result["note"] = "the device is held as asked, but the app on screen does not turn its interface that way"
                }
                return result
            },
        ]
    }

    private static let done: JSONValue = ["ok": true]

    private func running() throws -> Session {
        guard let running = session.withLock({ $0 }) else { throw DisplayFailure.notRunning() }
        return running
    }
}

private struct TouchParams: Decodable {
    let phase: TouchPhase
    let x: Double
    let y: Double

    private enum CodingKeys: String, CodingKey {
        case phase, x, y
    }
}

private struct PinchParams: Decodable {
    let phase: TouchPhase
    let x1: Double
    let y1: Double
    let x2: Double
    let y2: Double

    private enum CodingKeys: String, CodingKey {
        case phase, x1, y1, x2, y2
    }
}

private struct ScrollParams: Decodable {
    let x: Double
    let y: Double
    let lines: Double

    private enum CodingKeys: String, CodingKey {
        case x, y, lines
    }
}

private struct KeyParams: Decodable {
    let usage: UInt32
    let down: Bool

    private enum CodingKeys: String, CodingKey {
        case usage, down
    }
}

private struct TextParams: Decodable {
    let text: String
    let paste: Bool?
}

private struct ButtonParams: Decodable {
    let button: HardwareButton

    private enum CodingKeys: String, CodingKey {
        case button
    }
}

private struct RotateParams: Decodable {
    let orientation: DeviceOrientation

    private enum CodingKeys: String, CodingKey {
        case orientation
    }
}
