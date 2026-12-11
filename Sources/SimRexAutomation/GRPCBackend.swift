import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2
import IdbProto
import SimRexCore

final class GRPCBackend: AutomationBackend {
    typealias Transport = HTTP2ClientTransport.Posix

    private static let waitSlack = Duration.seconds(5)
    private static let pollInterval = 0.1
    private static let closeGrace = Duration.seconds(1)

    let rung = AutomationRung.grpc
    private let client: GRPCClient<Transport>
    private let service: Idb_CompanionService.Client<Transport>
    private let connections: Task<Void, Never>
    private let monitor: QuiescenceMonitor

    static func connect(socket: String, deadline: Deadline) async throws -> GRPCBackend {
        let backend: GRPCBackend
        do { backend = try GRPCBackend(socket: socket) } catch {
            throw BackendFault.transport("cannot open \(socket): \(error)")
        }
        do {
            _ = try await backend.call("connect", deadline) { try await backend.service.connect(Idb_ConnectRequest(), options: $0) }
        } catch {
            await backend.close()
            throw error
        }
        backend.monitor.start()
        return backend
    }

    private init(socket: String) throws {
        let client = GRPCClient<Transport>(transport: try .http2NIOPosix(target: .unixDomainSocket(path: socket), transportSecurity: .plaintext))
        let service = Idb_CompanionService.Client(wrapping: client)
        self.client = client
        self.service = service
        self.monitor = QuiescenceMonitor(service: service)
        self.connections = Task { do { try await client.runConnections() } catch {} }
    }

    var quiet: Bool? { monitor.quiet }

    func close() async {
        await monitor.stop()
        client.beginGracefulShutdown()
        let connections = connections
        let forced = Task {
            guard (try? await Task.sleep(for: Self.closeGrace)) != nil else { return }
            connections.cancel()
        }
        await connections.value
        forced.cancel()
    }

    func tree(_ query: TreeQuery, deadline: Deadline) async throws -> Data {
        var request = Idb_AccessibilityInfoRequest()
        request.format = .complete
        if !query.deep { request.keys = TreeQuery.keys }
        request.filter = query.interactableOnly ? .interactable : .all
        if let match = query.match, !match.isEmpty {
            request.match = match
            request.matchKey = query.matchKey.searchable
        }
        if query.deep { request.backend = .axbridge }
        return try await info(request, deadline)
    }

    func element(_ marker: Marker, deadline: Deadline) async throws -> Data {
        var request = Idb_AccessibilityInfoRequest()
        request.format = .complete
        request.marker = marker.text
        request.matchKey = marker.key.searchable
        request.backend = .axbridge
        return try await info(request, deadline)
    }

    func hit(_ point: ScreenPoint, deadline: Deadline) async throws -> Data {
        var request = Idb_AccessibilityInfoRequest()
        request.format = .legacy
        request.point = point.message
        return try await info(request, deadline)
    }

    func waitForElement(_ marker: Marker, timeout: Duration, deadline: Deadline) async throws -> ElementWait {
        var wait = Idb_AccessibilityActionRequest.Wait()
        wait.timeout = timeout.seconds
        wait.pollInterval = Self.pollInterval
        var request = action(on: .marker(marker))
        request.wait = wait
        let response = try await act(request, deadline.sooner(of: timeout + Self.waitSlack))
        let result = response.hasWait ? response.wait.result : response.waitResult
        return result == .timedOut ? .timedOut(seen: response.wait.diagnostics.unmatchedValues) : .found
    }

    func press(_ marker: Marker, deadline: Deadline) async throws {
        var request = action(on: .marker(marker))
        request.tap = Idb_AccessibilityActionRequest.Tap()
        _ = try await act(request, deadline)
    }

    func setValue(_ value: String, on target: ElementTarget, deadline: Deadline) async throws {
        var change = Idb_AccessibilityActionRequest.SetValue()
        change.value = value
        var request = action(on: target)
        request.setValue = change
        _ = try await act(request, deadline)
    }

    func perform(_ gesture: Gesture, deadline: Deadline) async throws {
        let events = try HIDEvents.make(gesture)
        _ = try await call("hid", deadline) { options in
            try await self.service.hid(options: options, requestProducer: { writer in
                try await writer.write(contentsOf: events)
            })
        }
    }

    func screenshot(_ query: ScreenshotQuery, deadline: Deadline) async throws -> Screenshot {
        var fit = Idb_ScreenshotRequest.Fit()
        fit.maxWidth = UInt32(clamping: query.maxWidth)
        var request = Idb_ScreenshotRequest()
        request.fit = fit
        request.unit = .pixels
        switch query.format {
        case .jpeg:
            request.format = .jpeg
            request.compressionQuality = ScreenshotQuery.jpegQuality
        case .png:
            request.format = .png
        }
        let response = try await call("screenshot", deadline) { try await self.service.screenshot(request, options: $0) }
        return Screenshot(data: response.imageData, format: query.format, width: Int(response.destination.width),
                          height: Int(response.destination.height), scale: response.screenScale)
    }

    func quietMark() -> QuietMark? { monitor.mark() }

    func settle(after mark: QuietMark?, timeout: Duration) async -> Settled {
        await monitor.settle(after: mark, timeout: timeout)
    }

    private func info(_ request: Idb_AccessibilityInfoRequest, _ deadline: Deadline) async throws -> Data {
        let response = try await call("accessibility_info", deadline) { try await self.service.accessibility_info(request, options: $0) }
        return Data(response.json.utf8)
    }

    private func act(_ request: Idb_AccessibilityActionRequest, _ deadline: Deadline) async throws -> Idb_AccessibilityActionResponse {
        try await call("accessibility_action", deadline) { try await self.service.accessibility_action(request, options: $0) }
    }

    private func action(on target: ElementTarget) -> Idb_AccessibilityActionRequest {
        var request = Idb_AccessibilityActionRequest()
        request.backend = .axbridge
        switch target {
        case .marker(let marker):
            request.marker = marker.text
            request.matchKey = marker.key.searchable
        case .point(let point):
            request.point = point.message
        }
        return request
    }

    private func call<T>(_ operation: String, _ deadline: Deadline, _ body: (CallOptions) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        var options = CallOptions.defaults
        options.timeout = deadline.remaining
        do { return try await body(options) } catch { throw Self.translate(error, operation) }
    }

    private static func translate(_ error: any Error, _ operation: String) -> any Error {
        switch error {
        case let error as RPCError:
            switch error.code {
            case .cancelled where Task.isCancelled: CancellationError()
            case .unavailable, .cancelled: BackendFault.transport(error.message)
            case .unimplemented: BackendFault.unimplemented(error.message)
            case .deadlineExceeded: SimRexError.timedOut("idb_companion \(operation)")
            case .invalidArgument: AutomationFailure.invalid(error.message, hint: AutomationFailure.describeHint)
            default: AutomationFailure.companion(error.message)
            }
        case let error as RuntimeError: BackendFault.transport(error.message)
        case is CancellationError, is ToolFailure: error
        default: BackendFault.transport("\(error)")
        }
    }
}

private extension MatchKey {
    var searchable: Idb_AccessibilityActionRequest.SearchableKey {
        switch self {
        case .id: .uniqueID
        case .label: .label
        case .value: .value
        }
    }
}

private extension ScreenPoint {
    var message: Idb_Point {
        var point = Idb_Point()
        point.x = x
        point.y = y
        return point
    }
}

private enum HIDEvents {
    static func make(_ gesture: Gesture) throws -> [Idb_HIDEvent] {
        switch gesture {
        case .tap(let point, let hold):
            var touch = Idb_HIDEvent.HIDTouch()
            touch.point = point.message
            return press(.touch(touch), hold: hold)
        case .swipe(let start, let end, let duration):
            var swipe = Idb_HIDEvent.HIDSwipe()
            swipe.start = start.message
            swipe.end = end.message
            swipe.duration = duration.seconds
            var event = Idb_HIDEvent()
            event.swipe = swipe
            return [event]
        case .text(let text):
            guard let strokes = KeyMap.strokes(for: text) else {
                throw AutomationFailure.invalid("text has characters with no key on a US keyboard", hint: "pass `into` so ui_type sets the value directly")
            }
            return strokes.flatMap { stroke in
                stroke.shifted
                    ? [key(KeyMap.shiftUsage, .down), key(stroke.usage, .down), key(stroke.usage, .up), key(KeyMap.shiftUsage, .up)]
                    : [key(stroke.usage, .down), key(stroke.usage, .up)]
            }
        case .key(let usage):
            return [key(usage, .down), key(usage, .up)]
        case .button(let button):
            var pressed = Idb_HIDEvent.HIDButton()
            pressed.button = switch button {
            case .home: .home
            case .lock: .lock
            case .volumeUp: .volumeUp
            case .volumeDown: .volumeDown
            }
            return press(.button(pressed), hold: .zero)
        }
    }

    private static func press(_ target: Idb_HIDEvent.HIDPressAction.OneOf_Action, hold: Duration) -> [Idb_HIDEvent] {
        var events = [event(target, .down)]
        if hold > .zero {
            var delay = Idb_HIDEvent.HIDDelay()
            delay.duration = hold.seconds
            var pause = Idb_HIDEvent()
            pause.delay = delay
            events.append(pause)
        }
        events.append(event(target, .up))
        return events
    }

    private static func key(_ usage: UInt32, _ direction: Idb_HIDEvent.HIDDirection) -> Idb_HIDEvent {
        var key = Idb_HIDEvent.HIDKey()
        key.keycode = UInt64(usage)
        return event(.key(key), direction)
    }

    private static func event(_ target: Idb_HIDEvent.HIDPressAction.OneOf_Action, _ direction: Idb_HIDEvent.HIDDirection) -> Idb_HIDEvent {
        var action = Idb_HIDEvent.HIDPressAction()
        action.action = target
        var press = Idb_HIDEvent.HIDPress()
        press.action = action
        press.direction = direction
        var event = Idb_HIDEvent()
        event.press = press
        return event
    }
}
