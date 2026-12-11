import Foundation
import SimRexCore

public struct HostLauncher: HostControlling {
    private static let hello = ClientHello(name: "simrex-launcher", kind: .host)
    private static let lockName = "launch.lock"
    private static let handshake = Duration.seconds(5)
    private static let stopRequest = Duration.seconds(2)
    private static let gracefulExit = Duration.seconds(8)
    private static let escalation: [(signal: Int32, wait: Duration)] = [(SIGTERM, .seconds(2)), (SIGKILL, .seconds(1))]

    private let home: Home
    private let toolchain: Toolchain

    public init(home: Home, toolchain: Toolchain) {
        self.home = home
        self.toolchain = toolchain
    }

    public func isRunning(udid: String) -> Bool {
        UnixSocket.isAnswering(home.hostSocket(udid))
    }

    public func ensureRunning(udid: String, deadline: Deadline) async throws {
        if try await answers(udid, deadline) { return }
        let folder = home.runFolder(udid)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = try await LaunchLock.acquire(at: folder.appendingPathComponent(Self.lockName), deadline: deadline)
        defer { lock.release() }
        if try await answers(udid, deadline) { return }
        let child = try HostSpawner(home: home, executable: toolchain.selfPath).spawn(udid: udid)
        try await awaitWelcome(udid, from: child, deadline)
    }

    public func stop(udid: String, deadline: Deadline) async {
        let presence = HostPresence(home: home, udid: udid)
        let responsive = await requestStop(at: presence.socket, deadline)
        var gone = await presence.vanishes(within: responsive ? min(deadline.remaining, Self.gracefulExit) : .zero)
        for step in Self.escalation where !gone {
            guard let pid = presence.holder()?.pid, pid != getpid() else { break }
            kill(pid, step.signal)
            gone = await presence.vanishes(within: step.wait)
        }
        presence.sweep()
    }

    private func requestStop(at socket: URL, _ deadline: Deadline) async -> Bool {
        let limit = deadline.sooner(of: Self.stopRequest)
        do {
            let connection = try await HostConnection.connect(socket: socket, hello: Self.hello, deadline: limit)
            defer { connection.close() }
            _ = try await connection.request(HostMethod.stop, params: .emptyObject, reason: nil, timeout: limit.remaining)
            return true
        } catch let failure as ToolFailure {
            return failure.code != HostFailure.timedOutCode
        } catch {
            return true
        }
    }

    private func answers(_ udid: String, _ deadline: Deadline) async throws -> Bool {
        do {
            try await HostConnection.connect(socket: home.hostSocket(udid), hello: Self.hello, deadline: deadline.sooner(of: Self.handshake)).close()
            return true
        } catch let failure as ToolFailure where HostFailure.meansNoHost(failure) {
            return false
        }
    }

    private func awaitWelcome(_ udid: String, from child: SpawnedHost, _ deadline: Deadline) async throws {
        var pause = Duration.milliseconds(10)
        while true {
            if try await answers(udid, deadline) { return }
            if let exit = child.exit() {
                if try await answers(udid, deadline) { return }
                let log = home.hostLog(udid)
                let said = HostLog.lastLine(of: log)
                if exit.signal == 0, let said { throw HostFailure.refused(said) }
                throw SimRexError.launchFailed(command: "simrex host \(udid)", detail: "it \(exit.description): \(said ?? "nothing was logged to \(log.path)")")
            }
            try deadline.check("waiting for the host of \(udid) to answer; see \(home.hostLog(udid).path)")
            try await Task.sleep(for: pause)
            pause = min(pause * 2, .milliseconds(200))
        }
    }
}
