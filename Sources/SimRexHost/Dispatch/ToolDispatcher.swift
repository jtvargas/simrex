import Foundation
import SimRexCore

public final class ToolDispatcher: ToolDispatching {
    private enum Route {
        case fleet
        case local
        case host
        case unknown
    }

    private static let up = "sim_up"
    private static let down = "sim_down"
    private static let simArgument = "sim"
    private static let statusShortcuts = ["services", "screen", "log_cursor"]
    private static let hostPrefixes = ["host_", "input_"]
    private static let defaultTimeout = Duration.seconds(30)
    private static let summaryEngines = ["services", "logs"]
    private static let summaryPatience = Duration.seconds(3)
    private static let starting = "starting"
    private static let adoption = (key: "adopt_profile", method: "services_adopt", limit: Duration.seconds(120))

    private let home: Home
    private let caller: ClientInfo
    private let fleet: [String: ToolHandler]
    private let local: [String: ToolHandler]
    private let resolve: @Sendable (String) async throws -> SimRecord
    private let pool: ConnectionPool

    public static let agentIdleRelease = Duration.seconds(60)

    public init(home: Home, client: ClientHello, fleet: [String: ToolHandler], local: [String: ToolHandler],
                resolve: @escaping @Sendable (String) async throws -> SimRecord, launcher: any HostControlling, idleRelease: Duration? = nil) {
        self.home = home
        caller = ClientInfo(id: ClientInfo.host.id, name: client.name, kind: client.kind)
        self.fleet = fleet
        self.local = local
        self.resolve = resolve
        pool = ConnectionPool(home: home, hello: client, launcher: launcher, idleRelease: idleRelease)
    }

    public func call(_ name: String, arguments: JSONValue, reason: String?) async throws -> JSONValue {
        try home.inspect()
        switch Self.route(name) {
        case .fleet: return try await callFleet(name, arguments, reason)
        case .local: return try await invoke(local[name], name, arguments, reason)
        case .host: return try await forward(name, arguments, reason)
        case .unknown: throw HostFailure.unknownTool(name, known: ToolCatalog.all.map(\.name))
        }
    }

    public func events(for sim: String) async throws -> AsyncStream<HostEvent> {
        try await pool.connection(for: try await resolve(sim)).events
    }

    public func close() async {
        await pool.closeAll()
    }

    private static func route(_ name: String) -> Route {
        switch ToolCatalog.spec(name)?.scope {
        case .fleet: .fleet
        case .local: .local
        case .sim: .host
        case nil: hostPrefixes.contains(where: name.hasPrefix) ? .host : .unknown
        }
    }

    private func callFleet(_ name: String, _ arguments: JSONValue, _ reason: String?) async throws -> JSONValue {
        switch name {
        case Self.up:
            let socket = home.hostSocket(UUID().uuidString)
            guard socket.path.utf8.count <= UnixSocket.longestPath else { throw HostFailure.homeTooLong(socket, allowed: UnixSocket.longestPath) }
            return await withStatus(try await invoke(fleet[name], name, arguments, reason))
        case Self.down:
            let cached = await cachedSimulator(arguments[Self.simArgument].stringValue)
            let result = try await invoke(fleet[name], name, arguments, reason)
            if let cached { await pool.drop(cached) }
            return result
        default:
            return try await invoke(fleet[name], name, arguments, reason)
        }
    }

    private func invoke(_ handler: ToolHandler?, _ name: String, _ arguments: JSONValue, _ reason: String?) async throws -> JSONValue {
        guard let handler else { throw HostFailure.notServed(name) }
        let limit = ToolCatalog.spec(name)?.timeout ?? Self.defaultTimeout
        return try await handler(ToolCall(name: name, arguments: arguments, reason: reason, client: caller, deadline: .after(limit)))
    }

    private func forward(_ name: String, _ arguments: JSONValue, _ reason: String?, timeout: Duration? = nil) async throws -> JSONValue {
        guard let handle = arguments[Self.simArgument].stringValue, !handle.isEmpty else { throw HostFailure.missingSim(name) }
        let record = try await resolve(handle)
        await pool.began(record.udid)
        do {
            let result = try await send(name, arguments, reason, timeout: timeout, to: record)
            await pool.ended(record.udid)
            return result
        } catch {
            await pool.ended(record.udid)
            throw error
        }
    }

    private func send(_ name: String, _ arguments: JSONValue, _ reason: String?, timeout: Duration?, to record: SimRecord) async throws -> JSONValue {
        let connection = try await pool.connection(for: record)
        do {
            return try await connection.deliver(name, params: arguments, reason: reason, timeout: timeout)
        } catch is Undelivered {
            await pool.discard(connection, for: record.udid)
        } catch let failure as ToolFailure where failure.code == HostFailure.connectionLostCode && !connection.isOpen {
            await pool.discard(connection, for: record.udid)
            guard ToolCatalog.spec(name)?.repeatable == true else { throw HostFailure.interrupted(name, on: record.name) }
        }
        return try await pool.connection(for: record).request(name, params: arguments, reason: reason, timeout: timeout)
    }

    private func cachedSimulator(_ handle: String?) async -> String? {
        guard let handle else { return nil }
        return try? await resolve(handle).udid
    }

    private func withStatus(_ result: JSONValue) async -> JSONValue {
        guard let handle = result[Self.simArgument].stringValue else { return result }
        var merged = result
        let sim: JSONValue = [Self.simArgument: .string(handle)]
        let settle: JSONValue = ["engines": JSONValue(Self.summaryEngines), "within_ms": JSONValue(Self.summaryPatience.milliseconds)]
        await adoptProfile(in: &merged, of: sim)
        do {
            _ = try? await forward(HostMethod.settle, sim.merging(settle), nil)
            let status = try await forward(HostMethod.status, sim, nil)
            for key in Self.statusShortcuts where !status[key].isNull { merged[key] = status[key] }
            let starting = (status["engines"].objectValue ?? [:]).filter { $0.value["state"].stringValue == Self.starting }.keys.sorted()
            if !starting.isEmpty { merged[Self.starting] = JSONValue(starting) }
        } catch {
            merged["warning"] = .string("the simulator is up but sim_status failed: \(ToolFailure(error).message); call sim_status")
        }
        return merged
    }

    private func adoptProfile(in result: inout JSONValue, of sim: JSONValue) async {
        guard var fields = result.objectValue, let profile = fields.removeValue(forKey: Self.adoption.key) else { return }
        do {
            _ = try await forward(Self.adoption.method, sim.merging(["profile": profile]), nil, timeout: Self.adoption.limit)
            fields["warning"] = nil
        } catch {
            let failure = ToolFailure(error)
            fields["warning"] = .string("the simulator is up but its profile was not changed: \(failure.message)\(failure.hint.map { "; \($0)" } ?? "")")
        }
        result = .object(fields)
    }
}
