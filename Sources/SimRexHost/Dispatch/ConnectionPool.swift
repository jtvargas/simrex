import Foundation
import SimRexCore

actor ConnectionPool {
    private static let handshake = Duration.seconds(5)
    private static let launch = Duration.seconds(20)

    private let home: Home
    private let hello: ClientHello
    private let launcher: any HostControlling
    private let idleRelease: Duration?
    private var open: [String: HostConnection] = [:]
    private var opening: [String: Task<HostConnection, any Error>] = [:]
    private var inFlight: [String: Int] = [:]
    private var releases: [String: Task<Void, Never>] = [:]

    init(home: Home, hello: ClientHello, launcher: any HostControlling, idleRelease: Duration? = nil) {
        self.home = home
        self.hello = hello
        self.launcher = launcher
        self.idleRelease = idleRelease
    }

    func began(_ udid: String) {
        inFlight[udid, default: 0] += 1
        releases.removeValue(forKey: udid)?.cancel()
    }

    func ended(_ udid: String) {
        let left = (inFlight[udid] ?? 1) - 1
        inFlight[udid] = left > 0 ? left : nil
        guard left <= 0, let idleRelease else { return }
        releases[udid]?.cancel()
        releases[udid] = Task {
            guard (try? await Task.sleep(for: idleRelease)) != nil else { return }
            self.releaseIfIdle(udid)
        }
    }

    private func releaseIfIdle(_ udid: String) {
        guard inFlight[udid] == nil, !Task.isCancelled else { return }
        releases[udid] = nil
        open.removeValue(forKey: udid)?.close()
    }

    func connection(for record: SimRecord) async throws -> HostConnection {
        if let connection = open[record.udid], connection.isOpen { return connection }
        open[record.udid] = nil
        if let pending = opening[record.udid] { return try await pending.value }
        let dialing = Task { try await dial(record) }
        opening[record.udid] = dialing
        defer { opening[record.udid] = nil }
        let connection = try await dialing.value
        open[record.udid] = connection
        return connection
    }

    func discard(_ connection: HostConnection, for udid: String) {
        connection.close()
        if open[udid] === connection { open[udid] = nil }
    }

    func drop(_ udid: String) {
        open.removeValue(forKey: udid)?.close()
    }

    func closeAll() {
        for release in releases.values { release.cancel() }
        releases = [:]
        for connection in open.values { connection.close() }
        open = [:]
    }

    private nonisolated func dial(_ record: SimRecord) async throws -> HostConnection {
        let socket = home.hostSocket(record.udid)
        do {
            return try await HostConnection.connect(socket: socket, hello: hello, deadline: .after(Self.handshake))
        } catch let failure as ToolFailure where HostFailure.meansNoHost(failure) {
            do {
                try await launcher.ensureRunning(udid: record.udid, deadline: .after(Self.launch))
            } catch let refusal as ToolFailure where refusal.code == HostFailure.notRunningCode {
                throw refusal
            } catch {
                throw HostFailure.notRunning(record.name, detail: ToolFailure(error).message)
            }
            return try await HostConnection.connect(socket: socket, hello: hello, deadline: .after(Self.handshake))
        }
    }
}
