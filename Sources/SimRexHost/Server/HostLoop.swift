import Foundation
import SimRexCore

actor HostLoop {
    struct Parts: Sendable {
        let record: SimRecord
        let lifecycle: any HostLifecycle
        let hub: HostEventHub
        let options: HostOptions
        let table: MethodTable
        let roster: EngineRoster
        let readiness: EngineReadiness
        let ingress: HostIngress
        let reporter: StatusReporter
        let clientObservers: [any ClientObserving]
        let post: HostSignal.Post
    }

    private struct RenewParams: Decodable {
        let idleMinutes: Double?
        let policy: Policy?
        let stay: Bool?

        enum CodingKeys: String, CodingKey {
            case idleMinutes = "idle_minutes"
            case policy, stay
        }
    }

    private struct NoteParams: Decodable {
        let text: String
    }

    private struct CancelParams: Decodable {
        let request: Int
    }

    private struct SettleParams: Decodable {
        let engines: [String]?
        let withinMilliseconds: Int?

        enum CodingKeys: String, CodingKey {
            case engines
            case withinMilliseconds = "within_ms"
        }
    }

    private let parts: Parts
    private let started = ContinuousClock.now
    private var clients = ClientRegistry()
    private var requests = RequestBoard()
    private var lanes = ToolLanes()
    private var human = HumanControl()
    private var lease: LeaseBook
    private(set) var retirementGeneration: String?
    private var revision = 0
    private var idleTimer: Task<Void, Never>?
    private var idleGeneration = 0
    private var lastLedgerTouch: ContinuousClock.Instant?
    private var refill: Task<Void, Never>?

    init(_ parts: Parts) {
        self.parts = parts
        lease = LeaseBook(record: parts.record, paneWindow: parts.options.paneWindow)
    }

    var policy: Policy { lease.policy }

    func serve(_ signals: AsyncStream<HostSignal>) async -> StopReason {
        armIdleTimer()
        for await signal in signals {
            if let reason = await handle(signal) { return reason }
        }
        return .requested
    }

    func windDown() {
        idleTimer?.cancel()
        requests.abandonAll()
    }

    func disconnectAll() {
        clients.closeAll(reason: "the host stopped")
    }

    func finishRefill(cancelling: Bool) async {
        if cancelling { refill?.cancel() }
        await refill?.value
    }

    func statusBase() -> JSONValue {
        lease.summary.merging([
            "sim": .string(parts.record.udid),
            "name": .string(parts.record.name),
            "policy": .string(lease.policy.rawValue),
            "idle_minutes": JSONValue(lease.window.seconds / 60),
            "uptime_s": JSONValue(Int(started.duration(to: .now).seconds)),
            "revision": JSONValue(revision),
        ])
    }

    private func handle(_ signal: HostSignal) async -> StopReason? {
        switch signal {
        case .accepted(let connection): clients.admit(connection, ingress: parts.ingress, post: parts.post)
        case .frame(let client, .hello(let hello), _): welcome(client, hello)
        case .frame(let client, .request(let request), let permit): return receive(request, from: client, admission: permit)
        case .frame: break
        case .laneReady(let lane):
            if let next = lanes.advance(lane), let entry = requests[next] { run(entry) }
        case .closed(let client): farewell(client)
        case .finished(let ticket, let outcome): complete(ticket, outcome)
        case .engineChanged: revision += 1
        case .enginesSettled: refillSpare()
        case .idleElapsed(let generation): return await retireIfIdle(generation)
        case .ledger(let record):
            lease.adopt(record)
            armIdleTimer()
        case .stop(let reason): return reason
        }
        return nil
    }

    private func welcome(_ client: Int, _ hello: ClientHello) {
        guard let channel = clients.channel(client) else { return }
        guard hello.wire == SimRex.wireVersion else {
            let mismatch = HostFailure.wireMismatch(host: SimRex.wireVersion, client: hello.wire)
            respond(to: client, request: HostWire.handshakeRequest, .failure(mismatch), revision: revision)
            channel.close(reason: "wire version mismatch")
            return
        }
        guard let info = clients.identify(client, as: hello) else {
            respond(to: client, request: HostWire.handshakeRequest, .failure(HostFailure.outOfTurn), revision: revision)
            channel.close(reason: "the client sent hello twice")
            return
        }
        let welcome = HostWelcome(client: client, udid: parts.record.udid, name: parts.record.name, revision: revision)
        guard let line = try? WireFrame.welcome(welcome).line(), channel.send(line, backlogLimit: HostWire.replyBacklog) else { return }
        parts.hub.subscribe(client: client, topics: hello.subscribe) { channel.send($0, backlogLimit: HostWire.eventBacklog) }
        guard info.kind != .host else { return }
        lease.join(client, kind: info.kind)
        armIdleTimer()
        publishLease()
    }

    private func farewell(_ client: Int) {
        guard let session = clients.remove(client) else { return }
        parts.hub.unsubscribe(client: client)
        human.disconnected(client)
        requests.abandon(client: client)
        guard let info = session.info else { return }
        for observer in parts.clientObservers {
            Task { await observer.clientDisconnected(info) }
        }
        guard lease.leave(client) else { return }
        publishLease()
        armIdleTimer()
        touchLedger()
        if lease.count == 0 { refreshLedger() }
    }

    private func receive(_ request: WireRequest, from client: Int, admission: HostIngress.Permit) -> StopReason? {
        guard let info = clients.info(client) else {
            respond(to: client, request: request.id, .failure(HostFailure.outOfTurn), revision: revision)
            clients.channel(client)?.close(reason: "the client sent a request before hello")
            return nil
        }
        lease.noteActivity()
        if lease.count == 0 { armIdleTimer() }
        if lastLedgerTouch.map({ $0.duration(to: .now) >= parts.options.ledgerTouch }) ?? true { touchLedger() }
        if let reason = request.reason, !reason.isEmpty, request.method != HostMethod.note {
            publishNote(reason, tool: request.method, by: info)
        }
        switch request.method {
        case HostMethod.stop:
            respond(to: client, request: request.id, .success(["stopping": true]), revision: revision)
            return .requested
        case HostMethod.renew:
            respond(to: client, request: request.id, Result { try renew(request.params, by: client) }.mapError(ToolFailure.init), revision: revision)
        case HostMethod.note:
            respond(to: client, request: request.id, Result { try note(request.params, by: info) }.mapError(ToolFailure.init), revision: revision)
        case HostMethod.cancel:
            respond(to: client, request: request.id, Result { try cancel(request.params, by: client) }.mapError(ToolFailure.init), revision: revision)
        case HostMethod.settle:
            let readiness = parts.readiness
            submit(request, by: info, admission: admission, on: .concurrent, after: nil) { call in
                let params = try call.decode(SettleParams.self)
                return ["starting": JSONValue(await readiness.settled(params.engines, within: .milliseconds(max(0, params.withinMilliseconds ?? 0))))]
            }
        case HostMethod.status:
            let reporter = parts.reporter
            submit(request, by: info, admission: admission, on: .concurrent, after: nil) { _ in await reporter.report(onto: await self.statusBase()) }
        default:
            guard let route = parts.table[request.method] else {
                respond(to: client, request: request.id, .failure(HostFailure.unknownMethod(request.method, known: parts.table.names)), revision: revision)
                return nil
            }
            let roster = parts.roster
            let lane = ToolLanes.lane(for: request.method)
            let everything = lane == .serial || ToolCatalog.usesScreen(request.method)
            submit(request, by: info, admission: admission, on: lane, after: everything ? parts.readiness.all : parts.readiness.gate(for: route.engine)) { call in
                if let reason = roster.startFailure(of: route.engine) { throw HostFailure.engineDown(route.engine, reason: reason) }
                return try await route.handler(call)
            }
        }
        return nil
    }

    private func renew(_ params: JSONValue, by client: Int) throws -> JSONValue {
        let params = try (params.isNull ? JSONValue.emptyObject : params).decoded(RenewParams.self)
        if let minutes = params.idleMinutes, !(minutes > 0 && minutes.isFinite) {
            throw ToolFailure("invalid", "idle_minutes must be greater than 0", hint: "pass the minutes to wait with no client, for example 30")
        }
        lease.choose(window: params.idleMinutes.map { .seconds($0 * 60) }, policy: params.policy)
        if let stay = params.stay { lease.stay(client, stay) }
        lease.noteActivity()
        revision += 1
        armIdleTimer()
        publishLease()
        return lease.summary.merging(["idle_minutes": JSONValue(lease.window.seconds / 60), "policy": .string(lease.policy.rawValue)])
    }

    private func note(_ params: JSONValue, by info: ClientInfo) throws -> JSONValue {
        publishNote(try params.decoded(NoteParams.self).text, tool: HostMethod.note, by: info)
        return .emptyObject
    }

    private func cancel(_ params: JSONValue, by client: Int) throws -> JSONValue {
        ["cancelled": .bool(requests.cancel(client: client, request: try params.decoded(CancelParams.self).request))]
    }

    private func submit(_ request: WireRequest, by info: ClientInfo, admission: HostIngress.Permit, on lane: ToolLanes.Lane,
                        after gate: Gate?, operation: @escaping ToolHandler) {
        let paneInput = info.kind == .pane && lane == .input ? HumanControl.Input(request) : nil
        let agentMutation = info.kind != .pane && (lane == .input || (lane == .serial && ToolCatalog.usesScreen(request.method)))
        if agentMutation && (human.active || requests.hasPaneInput) {
            respond(to: info.id, request: request.id, .failure(HostFailure.humanControl), revision: revision)
            return
        }
        if paneInput != nil { requests.yieldToHuman() }
        let limit = max(.milliseconds(1), request.timeoutMs.map { .milliseconds($0) } ?? ToolCatalog.spec(request.method)?.timeout ?? parts.options.defaultTimeout)
        let call = ToolCall(name: request.method, arguments: request.params, reason: request.reason, client: info, deadline: .after(limit))
        let ticket = requests.ticket()
        let post = parts.post
        let job = ToolJob(call: call, admission: admission, limit: limit, grace: parts.options.cancelGrace, operation: operation) { post(.finished(ticket, $0)) }
        let entry = RequestBoard.Entry(client: info.id, request: request.id, lane: lane, gate: gate, paneInput: paneInput,
                                       agentMutation: agentMutation, revision: revision, job: job)
        requests.track(entry, as: ticket)
        if lanes.canStart(ticket, on: lane) { run(entry) }
    }

    private func run(_ entry: RequestBoard.Entry) {
        Task { [post = parts.post] in
            await entry.job.run(after: entry.gate)
            if entry.lane != .concurrent { post(.laneReady(entry.lane)) }
        }
    }

    private func complete(_ ticket: Int, _ outcome: ToolJob.Outcome) {
        guard let entry = requests.close(ticket) else { return }
        lanes.removePending(ticket, on: entry.lane)
        if let input = entry.paneInput, case .success = outcome, clients.info(entry.client) != nil {
            human.applied(input, by: entry.client)
        }
        let mutates = entry.lane != .concurrent
        if mutates { revision += 1 }
        respond(to: entry.client, request: entry.request, outcome, revision: mutates ? revision : entry.revision)
    }

    private func respond(to client: Int, request: Int, _ outcome: ToolJob.Outcome, revision: Int) {
        guard let channel = clients.channel(client), let line = ResponseLine.encode(outcome, request: request, revision: revision) else { return }
        channel.send(line, backlogLimit: HostWire.replyBacklog)
    }

    private func publishNote(_ text: String, tool: String, by info: ClientInfo) {
        parts.hub.publish(HostEvent(EventName.note, [
            "text": .string(text), "tool": .string(tool), "client": .string(info.name), "client_kind": .string(info.kind.rawValue),
        ], origin: info.id))
    }

    private func publishLease() {
        parts.hub.publish(HostEvent(EventName.lease, lease.summary))
    }

    private func touchLedger() {
        lastLedgerTouch = .now
        Task { [parts] in await parts.lifecycle.touch(udid: parts.record.udid) }
    }

    private func refreshLedger() {
        Task { [parts] in
            if let record = await parts.lifecycle.currentRecord(udid: parts.record.udid) { parts.post(.ledger(record)) }
        }
    }

    private func refillSpare() {
        refill = Task { [parts] in await parts.lifecycle.refillSpare(like: parts.record) }
    }

    private func armIdleTimer() {
        idleTimer?.cancel()
        idleGeneration += 1
        guard let deadline = lease.idleDeadline else {
            idleTimer = nil
            return
        }
        idleTimer = Task { [generation = idleGeneration, post = parts.post] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            if !Task.isCancelled { post(.idleElapsed(generation)) }
        }
    }

    private func retireIfIdle(_ generation: Int) async -> StopReason? {
        guard generation == idleGeneration, lease.idleDeadline != nil else { return nil }
        guard let record = await parts.lifecycle.currentRecord(udid: parts.record.udid) else { return .requested }
        lease.adopt(record)
        guard let deadline = lease.idleDeadline else { return nil }
        guard deadline <= .now else {
            armIdleTimer()
            return nil
        }
        retirementGeneration = record.generation
        return .idle
    }
}
