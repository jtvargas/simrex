import Foundation
import Synchronization
import Testing
import SimRexCore
@testable import SimRexHost

@Suite struct HostTests {
    @Test func mutatingToolsRunInArrivalOrderWhileAReadOverlaps() async throws {
        let sandbox = try HostSandbox()
        defer { sandbox.remove() }
        let journal = Journal()
        let release = Gate()
        let host = try await RunningHost.start(in: sandbox) { _ in
            [FakeEngine(name: "apps", table: [
                "device_set": { _ in .emptyObject },
                "app_launch": { _ in
                    journal.note("launch:start")
                    await release.passage()
                    journal.note("launch:end")
                    return .emptyObject
                },
                "app_terminate": { _ in
                    journal.note("terminate:start")
                    journal.note("terminate:end")
                    return .emptyObject
                },
                "app_install": { _ in
                    journal.note("install")
                    return .emptyObject
                },
                "app_list": { _ in
                    journal.note("list")
                    return ["apps": []]
                },
            ])]
        }
        let client = try await host.connect("agent")
        _ = try await client.request("device_set", params: .emptyObject, reason: nil, timeout: nil)
        let baseline = client.revision

        let launched = Task { try await client.request("app_launch", params: .emptyObject, reason: nil, timeout: nil) }
        try await journal.waitFor("launch:start")
        let terminated = Task { try await client.request("app_terminate", params: .emptyObject, reason: nil, timeout: nil) }
        try await Task.sleep(for: .milliseconds(100))
        let installed = Task { try await client.request("app_install", params: .emptyObject, reason: nil, timeout: nil) }
        let listed = try await client.request("app_list", params: .emptyObject, reason: nil, timeout: .seconds(2))
        try await Task.sleep(for: .milliseconds(100))

        #expect(listed == ["apps": []])
        #expect(journal.lines == ["launch:start", "list"])

        release.open()
        _ = try await (launched.value, terminated.value, installed.value)

        #expect(journal.lines == ["launch:start", "list", "launch:end", "terminate:start", "terminate:end", "install"])
        #expect(client.revision == baseline + 3)
        try await host.stop()
    }

    @Test func saturatedHostAdmitsCancellationAndReclaimsQueuedWorkInOrder() async throws {
        let sandbox = try HostSandbox()
        defer { sandbox.remove() }
        var options = RunningHost.quiet
        options.requestsPerClient = 2
        options.requestsTotal = 3
        let journal = Journal()
        let notes = Journal()
        let release = Gate()
        defer { release.open() }
        let host = try await RunningHost.start(in: sandbox, options: options) { hub in
            hub.observe { event in
                if event.name == EventName.note, let text = event.data["text"].stringValue { notes.note(text) }
            }
            return [FakeEngine(name: "apps", table: [
                "app_launch": { _ in
                    journal.note("running")
                    await release.passage()
                    return .emptyObject
                },
                "app_install": { call in
                    journal.note(call.reason ?? "missing")
                    return .emptyObject
                },
                "app_list": { _ in ["apps": []] },
            ])]
        }
        let first = try await host.connect("first")
        let second = try await host.connect("second")
        let running = Task { try await first.request("app_launch", params: [:], reason: nil, timeout: nil) }
        try await journal.waitFor("running")
        let removed = Task { try await first.request("app_install", params: [:], reason: "discard", timeout: nil) }
        try await notes.waitFor("discard")
        let perClient = await #expect(throws: ToolFailure.self) {
            try await first.request("app_list", params: [:], reason: nil, timeout: .seconds(2))
        }
        #expect(perClient?.code == "busy")
        let surviving = Task { try await second.request("app_install", params: [:], reason: "survivor", timeout: nil) }
        try await notes.waitFor("survivor")
        let aggregate = await #expect(throws: ToolFailure.self) {
            try await second.request("app_list", params: [:], reason: nil, timeout: .seconds(2))
        }
        #expect(aggregate?.code == "busy")
        #expect(aggregate?.retryable == true)
        removed.cancel()
        await #expect(throws: CancellationError.self) { try await removed.value }
        let status = try await first.request(HostMethod.status, params: [:], reason: nil, timeout: .seconds(2))
        #expect(status["clients"] == 2)
        let replacement = Task { try await first.request("app_install", params: [:], reason: "replacement", timeout: nil) }
        try await notes.waitFor("replacement")
        release.open()
        _ = try await (running.value, surviving.value, replacement.value)
        #expect(journal.lines == ["running", "survivor", "replacement"])
        try await host.stop()
    }

    @Test func paneContactsPreemptAgentActionsButNotReadsOrOtherPanes() async throws {
        let sandbox = try HostSandbox()
        defer { sandbox.remove() }
        let journal = Journal()
        let host = try await RunningHost.start(in: sandbox) { _ in
            [FakeEngine(name: "automation", table: [
                HostMethod.inputTouch: { _ in .emptyObject },
                HostMethod.inputPinch: { _ in .emptyObject },
                "ui_describe": { _ in ["screen": "visible"] },
                "ui_tap": { call in
                    if call.arguments["id"] == "running" {
                        journal.note("running")
                        try await Task.sleep(for: .seconds(30))
                    }
                    journal.note("tap")
                    return ["tapped": true]
                },
            ])]
        }
        let agent = try await host.connect("agent", kind: .mcp)
        let one = try await host.connect("one", kind: .pane)
        let two = try await host.connect("two", kind: .pane)
        let running = Task { try await agent.request("ui_tap", params: ["id": "running"], reason: nil, timeout: .seconds(3)) }
        try await journal.waitFor("running")
        _ = try await one.request(HostMethod.inputTouch, params: ["phase": "down"], reason: nil, timeout: nil)
        let interrupted = await #expect(throws: ToolFailure.self) { try await running.value }
        #expect(interrupted?.code == "human_control")
        _ = try await two.request(HostMethod.inputPinch, params: ["phase": "down"], reason: nil, timeout: nil)
        _ = try await one.request(HostMethod.inputTouch, params: ["phase": "up"], reason: nil, timeout: nil)
        let blocked = await #expect(throws: ToolFailure.self) {
            try await agent.request("ui_tap", params: [:], reason: nil, timeout: .seconds(2))
        }
        #expect(blocked?.code == "human_control")
        let read = try await agent.request("ui_describe", params: [:], reason: nil, timeout: .seconds(2))
        #expect(read["screen"] == "visible")
        _ = try await two.request(HostMethod.inputPinch, params: ["phase": "up"], reason: nil, timeout: nil)
        let result = try await agent.request("ui_tap", params: [:], reason: nil, timeout: .seconds(2))
        #expect(result == ["tapped": true])
        #expect(journal.lines == ["running", "tap"])
        try await host.stop()
    }

    @Test func slowMutatingToolDoesNotDelayInput() async throws {
        let sandbox = try HostSandbox()
        defer { sandbox.remove() }
        let journal = Journal()
        let release = Gate()
        let host = try await RunningHost.start(in: sandbox) { _ in
            [
                FakeEngine(name: "apps", table: ["app_launch": { _ in
                    journal.note("launch:start")
                    await release.passage()
                    journal.note("launch:end")
                    return .emptyObject
                }]),
                FakeEngine(name: "display", table: [HostMethod.inputTouch: { _ in
                    journal.note("touch")
                    return .emptyObject
                }]),
            ]
        }
        let client = try await host.connect("pane", kind: .pane)

        let launched = Task { try await client.request("app_launch", params: .emptyObject, reason: nil, timeout: nil) }
        try await journal.waitFor("launch:start")
        _ = try await client.request(HostMethod.inputTouch, params: ["phase": "down", "x": 0.5, "y": 0.5], reason: nil, timeout: .seconds(2))

        #expect(journal.lines == ["launch:start", "touch"])

        release.open()
        _ = try await launched.value
        try await host.stop()
    }

    @Test func handlerThatNeverReturnsTimesOutAndTheQueueMovesOn() async throws {
        let sandbox = try HostSandbox()
        defer { sandbox.remove() }
        var options = RunningHost.quiet
        options.cancelGrace = .milliseconds(100)
        let host = try await RunningHost.start(in: sandbox, options: options) { _ in
            [FakeEngine(name: "apps", table: [
                "app_launch": { _ in
                    await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
                    return .emptyObject
                },
                "app_terminate": { _ in ["terminated": true] },
            ])]
        }
        let client = try await host.connect("agent")

        let failure = await #expect(throws: ToolFailure.self) {
            try await client.request("app_launch", params: ["bundle_id": "com.example"], reason: nil, timeout: .milliseconds(200))
        }
        let next = try await client.request("app_terminate", params: ["bundle_id": "com.example"], reason: nil, timeout: .seconds(2))

        #expect(failure?.code == "timed_out")
        #expect(next == ["terminated": true])
        try await host.stop()
    }

    @Test func eventsReachSubscribersButNotTheirOrigin() async throws {
        let sandbox = try HostSandbox()
        defer { sandbox.remove() }
        let host = try await RunningHost.start(in: sandbox) { hub in
            [FakeEngine(name: "display", table: [HostMethod.inputTouch: { call in
                hub.publish(HostEvent(EventName.input, call.arguments, origin: call.client.id))
                return .emptyObject
            }])]
        }
        let sender = try await host.connect("pane", kind: .pane, subscribe: [EventName.input])
        let watcher = try await host.connect("agent", kind: .mcp, subscribe: ["*"])

        _ = try await sender.request(HostMethod.inputTouch, params: ["phase": "down"], reason: nil, timeout: nil)
        host.hub.publish(HostEvent(EventName.input, ["phase": "marker"]))

        let seenByWatcher = try await inputs(2, from: watcher)
        let seenBySender = try await inputs(1, from: sender)

        #expect(seenByWatcher.map(\.data) == [["phase": "down"], ["phase": "marker"]])
        #expect(seenByWatcher.first?.origin == sender.welcome.client)
        #expect(seenBySender.map(\.data) == [["phase": "marker"]])
        try await host.stop()
    }

    @Test func idleRetirementWaitsUntilTheLastClientHasLeft() async throws {
        let sandbox = try HostSandbox()
        defer { sandbox.remove() }
        var options = RunningHost.quiet
        options.paneWindow = .milliseconds(300)
        let host = try await RunningHost.start(in: sandbox, options: options) { _ in
            [FakeEngine(name: "apps", table: ["app_list": { _ in ["apps": []] }])]
        }
        let pane = try await host.connect("pane", kind: .pane)

        try await Task.sleep(for: .milliseconds(900))
        let retiredWhileConnected = host.lifecycle.retirements
        _ = try await pane.request("app_list", params: .emptyObject, reason: nil, timeout: .seconds(2))
        let left = ContinuousClock.now
        pane.close()
        try await within(.seconds(5)) { try await host.task.value }
        let waited = ContinuousClock.now - left

        #expect(retiredWhileConnected.isEmpty)
        #expect(waited >= .milliseconds(300))
        #expect(host.lifecycle.retirements == [Retirement(udid: sandbox.record.udid, policy: .ephemeral, generation: host.lifecycle.generation)])
        #expect(!FileManager.default.fileExists(atPath: host.socket.path))
    }

    @Test func dispatcherRepeatsAToolThatIsSafeToRepeatAfterTheHostRestarts() async throws {
        let sandbox = try HostSandbox()
        defer { sandbox.remove() }
        let entered = Gate()
        let first = try await RunningHost.start(in: sandbox) { _ in
            [FakeEngine(name: "apps", table: ["app_terminate": { _ in
                entered.open()
                await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
                return .emptyObject
            }])]
        }
        let launcher = Relauncher {
            try await RunningHost.start(in: sandbox) { _ in
                [FakeEngine(name: "apps", table: ["app_terminate": { _ in ["generation": 2] }])]
            }
        }
        let dispatcher = ToolDispatcher(home: sandbox.home, client: ClientHello(name: "agent", kind: .mcp), fleet: [:], local: [:],
                                        resolve: { _ in sandbox.record }, launcher: launcher)

        let pending = Task { try await dispatcher.call("app_terminate", arguments: ["sim": "test", "bundle_id": "com.example"], reason: nil) }
        await entered.passage()
        try await first.stop()
        let answer = try await within(.seconds(10)) { try await pending.value }

        #expect(answer == ["generation": 2])
        #expect(launcher.started.count == 1)
        await dispatcher.close()
        for host in launcher.started { try await host.stop() }
    }

    @Test func toolThatIsNotSafeToRepeatIsNotSentAgainAfterTheHostStops() async throws {
        let sandbox = try HostSandbox()
        defer { sandbox.remove() }
        let entered = Gate()
        let first = try await RunningHost.start(in: sandbox) { _ in
            [FakeEngine(name: "automation", table: ["ui_tap": { _ in
                entered.open()
                await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
                return .emptyObject
            }])]
        }
        let launcher = Relauncher {
            try await RunningHost.start(in: sandbox) { _ in
                [FakeEngine(name: "automation", table: ["ui_tap": { _ in ["generation": 2] }])]
            }
        }
        let dispatcher = ToolDispatcher(home: sandbox.home, client: ClientHello(name: "agent", kind: .mcp), fleet: [:], local: [:],
                                        resolve: { _ in sandbox.record }, launcher: launcher)

        let pending = Task { try await dispatcher.call("ui_tap", arguments: ["sim": "test", "x": 10, "y": 10], reason: nil) }
        await entered.passage()
        try await first.stop()
        let failure = await #expect(throws: ToolFailure.self) { try await within(.seconds(10)) { try await pending.value } }

        #expect(failure?.code == "connection_lost")
        #expect(launcher.started.isEmpty)
        await dispatcher.close()
    }

    @Test func idleAgentConnectionIsReleasedSoTheSimulatorCanRetire() async throws {
        let sandbox = try HostSandbox()
        defer { sandbox.remove() }
        let host = try await RunningHost.start(in: sandbox) { _ in [FakeEngine(name: "automation", table: ["ui_wait": { _ in ["found": true] }])] }
        let launcher = Relauncher { throw SimRexError.unavailable("no second host") }
        let dispatcher = ToolDispatcher(home: sandbox.home, client: ClientHello(name: "agent", kind: .mcp), fleet: [:], local: [:],
                                        resolve: { _ in sandbox.record }, launcher: launcher, idleRelease: .milliseconds(100))
        let observer = try await HostConnection.connect(socket: host.socket, hello: ClientHello(name: "observer", kind: .cli), deadline: .after(.seconds(5)))

        _ = try await dispatcher.call("ui_wait", arguments: ["sim": "test"], reason: nil)
        let during = try await observer.request(HostMethod.status, params: .emptyObject, reason: nil, timeout: nil)
        let after = try await within(.seconds(5)) {
            while true {
                let status = try await observer.request(HostMethod.status, params: .emptyObject, reason: nil, timeout: nil)
                if status["clients"].intValue == 1 { return status }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        let again = try await dispatcher.call("ui_wait", arguments: ["sim": "test"], reason: nil)

        #expect(during["clients"].intValue == 2)
        #expect(after["clients"].intValue == 1)
        #expect(again == ["found": true])
        #expect(launcher.started.isEmpty)
        observer.close()
        await dispatcher.close()
        try await host.stop()
    }

    @Test func unreadableFrameIsAnsweredBeforeTheConnectionCloses() async throws {
        let sandbox = try HostSandbox()
        defer { sandbox.remove() }
        let host = try await RunningHost.start(in: sandbox) { _ in [] }

        let reply = try rawExchange(Data("this is not a frame\n".utf8), with: host.socket)
        let frame = try? WireFrame.parse(reply.prefix { $0 != 0x0A })

        guard case .response(let response) = frame else {
            Issue.record("the host closed the connection without a response frame")
            return
        }
        #expect(response.error?.code == "invalid_frame")
        try await host.stop()
    }

    @Test func paneThatAsksToStayKeepsTheNormalIdleWindow() async throws {
        let sandbox = try HostSandbox()
        defer { sandbox.remove() }
        var options = RunningHost.quiet
        options.paneWindow = .milliseconds(200)
        let host = try await RunningHost.start(in: sandbox, options: options) { _ in [] }
        let pane = try await host.connect("pane", kind: .pane)

        _ = try await pane.request(HostMethod.renew, params: ["stay": true], reason: nil, timeout: .seconds(2))
        pane.close()
        try await Task.sleep(for: .milliseconds(800))

        #expect(host.lifecycle.retirements.isEmpty)
        try await host.stop()
    }

    @Test func engineStillStartingDelaysOnlyTheToolsThatNeedIt() async throws {
        let sandbox = try HostSandbox()
        defer { sandbox.remove() }
        let journal = Journal()
        let screenLive = Gate()
        let host = try await RunningHost.start(in: sandbox) { _ in
            [
                FakeEngine(name: "logs", table: ["logs_query": { _ in ["lines": []] }]),
                FakeEngine(name: "apps", table: ["app_launch": { _ in
                    journal.note("launch")
                    return .emptyObject
                }]),
                FakeEngine(name: "display", table: [HostMethod.inputTouch: { _ in .emptyObject }], ready: screenLive),
            ]
        }
        let client = try await host.connect("agent")

        let read = try await client.request("logs_query", params: .emptyObject, reason: nil, timeout: .seconds(2))
        let early = try await client.request(HostMethod.status, params: .emptyObject, reason: nil, timeout: .seconds(2))
        let touch = await #expect(throws: ToolFailure.self) {
            try await client.request(HostMethod.inputTouch, params: .emptyObject, reason: nil, timeout: .milliseconds(200))
        }
        let launched = Task { try await client.request("app_launch", params: .emptyObject, reason: nil, timeout: nil) }
        try await Task.sleep(for: .milliseconds(100))
        let launchedBeforeTheScreen = journal.lines

        screenLive.open()
        _ = try await launched.value
        let late = try await client.request(HostMethod.status, params: .emptyObject, reason: nil, timeout: .seconds(2))

        #expect(read == ["lines": []])
        #expect(early["state"] == "starting")
        #expect(early["engines"]["display"] == ["state": "starting"])
        #expect(early["engines"]["logs"]["state"] == "up")
        #expect(touch?.code == "timed_out")
        #expect(launchedBeforeTheScreen.isEmpty)
        #expect(late["state"] == "running")
        try await host.stop()
    }

    @Test func cancelledRequestFreesTheQueueForTheNextTool() async throws {
        let sandbox = try HostSandbox()
        defer { sandbox.remove() }
        let entered = Gate()
        let host = try await RunningHost.start(in: sandbox) { _ in
            [FakeEngine(name: "apps", table: [
                "app_launch": { _ in
                    entered.open()
                    try await Task.sleep(for: .seconds(60))
                    return .emptyObject
                },
                "app_terminate": { _ in ["terminated": true] },
            ])]
        }
        let client = try await host.connect("agent")

        let launching = Task { try await client.request("app_launch", params: .emptyObject, reason: nil, timeout: nil) }
        await entered.passage()
        launching.cancel()
        let next = try await client.request("app_terminate", params: .emptyObject, reason: nil, timeout: .seconds(2))

        #expect(next == ["terminated": true])
        await #expect(throws: CancellationError.self) { try await launching.value }
        try await host.stop()
    }

    @Test func simUpIsRefusedBeforeBootWhenTheHomeIsTooLongForASocket() async throws {
        let journal = Journal()
        let home = Home(root: URL(fileURLWithPath: "/tmp/" + String(repeating: "h", count: 80)))
        let dispatcher = ToolDispatcher(home: home, client: ClientHello(name: "agent", kind: .mcp), fleet: ["sim_up": { _ in
            journal.note("booted")
            return .emptyObject
        }], local: [:], resolve: { _ in throw SimRexError.notFound("no simulator") }, launcher: Relauncher { throw SimRexError.unavailable("no host") })

        let failure = await #expect(throws: ToolFailure.self) { try await dispatcher.call("sim_up", arguments: .emptyObject, reason: nil) }

        #expect(failure?.code == "invalid")
        #expect(journal.lines.isEmpty)
        await dispatcher.close()
    }

    private func inputs(_ count: Int, from connection: HostConnection) async throws -> [HostEvent] {
        try await within(.seconds(5)) {
            var seen: [HostEvent] = []
            for await event in connection.events where event.name == EventName.input {
                seen.append(event)
                if seen.count == count { break }
            }
            return seen
        }
    }

    private func rawExchange(_ bytes: Data, with socket: URL) throws -> Data {
        let descriptor = try UnixSocket.connect(to: socket)
        defer { close(descriptor) }
        _ = bytes.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        var waiting = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        while poll(&waiting, 1, 2000) > 0 {
            let count = read(descriptor, &buffer, buffer.count)
            guard count > 0 else { break }
            received.append(buffer, count: count)
        }
        return received
    }
}

struct TimeLimitExceeded: Error {}

func within<Value: Sendable>(_ limit: Duration, _ operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
    try await withThrowingTaskGroup(of: Value.self) { group in
        group.addTask(operation: operation)
        group.addTask {
            try await Task.sleep(for: limit)
            throw TimeLimitExceeded()
        }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}

private final class Journal: Sendable {
    private let entries = Mutex<[String]>([])

    var lines: [String] { entries.withLock { $0 } }

    func note(_ line: String) {
        entries.withLock { $0.append(line) }
    }

    func waitFor(_ line: String) async throws {
        try await within(.seconds(5)) {
            while !self.lines.contains(line) { try await Task.sleep(for: .milliseconds(5)) }
        }
    }
}

private struct FakeEngine: HostEngine {
    let name: String
    let table: [String: ToolHandler]
    var ready: Gate?

    func start() async throws {
        await ready?.passage()
    }
    func stop() async {}
    func handlers() -> [String: ToolHandler] { table }
    func status() async -> JSONValue { ["rung": "fake"] }
}

private struct Retirement: Equatable {
    let udid: String
    let policy: Policy
    let generation: String?
}

private final class FakeLifecycle: HostLifecycle {
    private let record: SimRecord
    private let retired = Mutex<[Retirement]>([])
    let generation = UUID().uuidString

    init(record: SimRecord) {
        self.record = record
    }

    var retirements: [Retirement] { retired.withLock { $0 } }

    func currentRecord(udid: String) async -> SimRecord? {
        var current = record
        current.generation = generation
        return current
    }
    func touch(udid: String) async {}
    func refillSpare(like record: SimRecord) async {}
    func isSimulatorBooted(udid: String) async -> Bool { true }

    func retire(udid: String, policy: Policy, generation: String?, deadline: Deadline) async {
        retired.withLock { $0.append(Retirement(udid: udid, policy: policy, generation: generation)) }
    }
}

private struct NoLedger: FootprintRecording, ProfileRecording {
    func record(paths: [String], for udid: String) async {}
    func saveProfile(_ profile: ProfileSpec, for udid: String) async {}
}

private struct HostSandbox: Sendable {
    let home: Home
    let record: SimRecord

    init() throws {
        home = Home(root: URL(fileURLWithPath: "/tmp/srx-\(UUID().uuidString.prefix(8))"))
        try home.prepare()
        record = SimRecord(udid: "SIM-1", name: "test", deviceType: "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro",
                           runtime: "com.apple.CoreSimulator.SimRuntime.iOS-27-2", setPath: home.deviceSet.path, phase: .leased,
                           policy: .ephemeral, profile: .slim, idleSeconds: 1800)
    }

    func remove() {
        try? FileManager.default.removeItem(at: home.root)
    }
}

private final class RunningHost: Sendable {
    static var quiet: HostOptions {
        var options = HostOptions.standard
        options.watchesSignals = false
        return options
    }

    let hub: HostEventHub
    let lifecycle: FakeLifecycle
    let socket: URL
    let task: Task<Void, any Error>

    private init(hub: HostEventHub, lifecycle: FakeLifecycle, socket: URL, task: Task<Void, any Error>) {
        self.hub = hub
        self.lifecycle = lifecycle
        self.socket = socket
        self.task = task
    }

    @discardableResult
    static func start(in sandbox: HostSandbox, options: HostOptions = quiet, engines: (HostEventHub) -> [any HostEngine]) async throws -> RunningHost {
        let hub = HostEventHub()
        let lifecycle = FakeLifecycle(record: sandbox.record)
        let tools = Toolchain(developerDir: "/", simctl: "/usr/bin/false", xcodebuild: "/usr/bin/false", idbCompanion: nil, idb: nil, rex: nil,
                              selfPath: "/usr/bin/false")
        let context = SimContext(record: sandbox.record, home: sandbox.home, toolchain: tools, runner: SystemCommandRunner(),
                                 streamer: SystemCommandStreamer(), events: hub, footprint: NoLedger(), profiles: NoLedger())
        let runtime = HostRuntime(context: context, engines: engines(hub), lifecycle: lifecycle, eventHub: hub, options: options)
        let socket = sandbox.home.hostSocket(sandbox.record.udid)
        let host = RunningHost(hub: hub, lifecycle: lifecycle, socket: socket, task: Task { try await runtime.run() })
        try await within(.seconds(5)) {
            while !UnixSocket.isAnswering(socket) { try await Task.sleep(for: .milliseconds(5)) }
        }
        return host
    }

    func connect(_ name: String, kind: ClientKind = .cli, subscribe: [String] = []) async throws -> HostConnection {
        try await HostConnection.connect(socket: socket, hello: ClientHello(name: name, kind: kind, subscribe: subscribe), deadline: .after(.seconds(5)))
    }

    func stop() async throws {
        let control = try await connect("control", kind: .host)
        _ = try await control.request(HostMethod.stop, params: .emptyObject, reason: nil, timeout: .seconds(2))
        try await within(.seconds(10)) { try await self.task.value }
    }
}

private final class Relauncher: HostControlling {
    private let hosts = Mutex<[RunningHost]>([])
    private let launch: @Sendable () async throws -> RunningHost

    init(launch: @escaping @Sendable () async throws -> RunningHost) {
        self.launch = launch
    }

    var started: [RunningHost] { hosts.withLock { $0 } }

    func ensureRunning(udid: String, deadline: Deadline) async throws {
        let host = try await launch()
        hosts.withLock { $0.append(host) }
    }

    func stop(udid: String, deadline: Deadline) async {}
    func isRunning(udid: String) -> Bool { false }
}
