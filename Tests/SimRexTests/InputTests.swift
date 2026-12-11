import Foundation
import SimRexCore
import Synchronization
import Testing
@testable import SimRexDisplay

@Suite struct InputTests {
    private let pane = ClientInfo(id: 1, name: "pane", kind: .pane)
    private let agent = ClientInfo(id: 2, name: "agent", kind: .mcp)
    private let first = UnitPoint(x: 0.25, y: 0.25)
    private let second = UnitPoint(x: 0.75, y: 0.75)

    private final class TouchTrace: EventSink {
        private let contacts = Mutex<[String]>([])
        let started = AsyncStream<Void>.makeStream()
        var sent: [String] { contacts.withLock { $0 } }

        func publish(_ event: HostEvent) {
            if event.data["kind"].stringValue == "tap" { started.continuation.yield() }
        }

        func queue() -> TouchQueue {
            TouchQueue(events: self, orientation: { .portrait }) { [self] phase, contact in
                let fingers = switch contact {
                case .one: 1
                case .two: 2
                }
                contacts.withLock { $0.append("\(phase.rawValue):\(fingers)") }
                return true
            }
        }
    }

    @Test func wheelDeadlineCannotReleaseANewDrag() async throws {
        let trace = TouchTrace(), queue = trace.queue()
        try await queue.scroll(at: first, lines: 1, by: pane)
        try await queue.touch(.down, at: first, by: pane)
        _ = await queue.expire(at: .now + .milliseconds(200))
        try await queue.touch(.move, at: second, by: pane)
        try await queue.touch(.up, at: second, by: pane)
        #expect(trace.sent == ["down:1", "move:1", "up:1", "down:1", "move:1", "up:1"])
    }

    @Test func pinchTakesOverWithoutCombiningClientsOrRevivingOldMoves() async throws {
        let trace = TouchTrace(), queue = trace.queue()
        try await queue.touch(.down, at: first, by: agent)
        try await queue.pinch(.down, first: first, second: second, by: pane)
        await #expect(throws: FingerBoard.humanControl) { try await queue.touch(.down, at: first, by: agent) }
        try await queue.pinch(.move, first: second, second: first, by: pane)
        await queue.release(client: pane.id)
        try await queue.touch(.move, at: second, by: agent)
        try await queue.touch(.up, at: second, by: agent)
        #expect(trace.sent == ["down:1", "up:1", "down:2", "move:2", "up:2"])
    }

    @Test func interruptedHoldDoesNotLiftTheHumanFinger() async throws {
        let trace = TouchTrace(), queue = trace.queue()
        let tap = Task {
            defer { trace.started.continuation.finish() }
            try await queue.tap(at: first, hold: .seconds(30), by: agent)
        }
        var start = trace.started.stream.makeAsyncIterator()
        _ = await start.next()
        try await queue.touch(.down, at: second, by: pane)
        await #expect(throws: FingerBoard.humanControl) { try await tap.value }
        try await queue.touch(.move, at: first, by: pane)
        try await queue.touch(.up, at: first, by: pane)
        #expect(trace.sent == ["down:1", "up:1", "down:1", "move:1", "up:1"])
    }

    @Test func explicitPasteUsesOneChordWhileOrdinaryTextUsesKeys() async throws {
        let text = String(repeating: "a", count: 500)
        let output = Mutex<[String]>([])
        let keyboard = Keyboard(send: { usage, down in
            output.withLock { $0.append("\(usage):\(down)") }
        }, copy: { value in output.withLock { $0.append(value) } })
        try await keyboard.type(text, paste: true, by: pane.id)
        try await keyboard.type("a", by: pane.id)
        #expect(output.withLock { $0 } == [text, "227:true", "25:true", "25:false", "227:false", "4:true", "4:false"])
    }

    @Test func cancelledShiftedStrokeReleasesKeysAndSkipsRemainingText() async {
        let output = Mutex<[String]>([])
        let keyboard = Keyboard(send: { usage, down in
            output.withLock { $0.append("\(usage):\(down)") }
            if usage == 4 && down { withUnsafeCurrentTask { $0?.cancel() } }
        }, copy: { value in output.withLock { $0.append(value) } })
        await #expect(throws: CancellationError.self) { try await keyboard.type("Abc", by: agent.id) }
        #expect(output.withLock { $0 } == ["225:true", "4:true", "4:false", "225:false"])
    }

    @Test(arguments: [true, false])
    func disconnectOrCallerCancellationStopsPasteBeforeCommandV(disconnect: Bool) async throws {
        let output = Mutex<[String]>([])
        let started = AsyncStream<Void>.makeStream()
        let keyboard = Keyboard(send: { usage, down in
            output.withLock { $0.append("\(usage):\(down)") }
        }, copy: { _ in
            started.continuation.yield()
            try await Task.sleep(for: .seconds(30))
        })
        if disconnect { try await keyboard.key(usage: 224, down: true, by: agent.id) }
        let paste = Task {
            defer { started.continuation.finish() }
            try await keyboard.type("é", by: agent.id)
        }
        var start = started.stream.makeAsyncIterator()
        _ = await start.next()
        if disconnect { await keyboard.release(client: agent.id) } else { paste.cancel() }
        await #expect(throws: CancellationError.self) { try await paste.value }
        let expected = disconnect ? ["224:true", "224:false"] : []
        #expect(output.withLock { $0 } == expected)
    }
}
