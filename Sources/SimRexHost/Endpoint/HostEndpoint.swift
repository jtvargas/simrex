import Foundation
import SimRexCore

struct HostEndpoint: Sendable {
    private enum Attempt {
        case claimed(HostEndpoint)
        case held(Int32?)
    }

    let listening: Int32
    private let lock: Int32
    private let presence: HostPresence

    static func claim(home: Home, udid: String, patience: Duration) async throws -> HostEndpoint {
        let presence = HostPresence(home: home, udid: udid)
        _ = try UnixSocket.address(for: presence.socket)
        try FileManager.default.createDirectory(at: home.runFolder(udid), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let deadline = Deadline.after(patience)
        while true {
            switch try attempt(presence) {
            case .claimed(let endpoint): return endpoint
            case .held(let pid):
                let owner = pid.map { "pid \($0)" } ?? "another process"
                guard !presence.isAnswering else {
                    throw SimRexError.conflict("a host (\(owner)) already serves \(udid) at \(presence.socket.path)")
                }
                guard !deadline.expired else {
                    throw SimRexError.conflict("\(owner) holds \(presence.pidFile.path) but does not answer; stop it, then start the host again")
                }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    func release() {
        unlink(presence.socket.path)
        unlink(presence.pidFile.path)
        close(lock)
    }

    private static func attempt(_ presence: HostPresence) throws -> Attempt {
        let lock = open(presence.pidFile.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard lock >= 0 else {
            throw SimRexError.unavailable("cannot open \(presence.pidFile.path): \(UnixSocket.describe(errno))")
        }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            let pid = PidFile.read(lock)
            close(lock)
            return .held(pid)
        }
        guard PidFile.isCurrent(lock, at: presence.pidFile) else {
            close(lock)
            return .held(nil)
        }
        do {
            guard !presence.isAnswering else {
                throw SimRexError.conflict("something that is not a SimRex host listens on \(presence.socket.path); remove it and start the host again")
            }
            unlink(presence.socket.path)
            let listening = try UnixSocket.listen(at: presence.socket)
            guard PidFile.write(getpid(), to: lock) else {
                let code = errno
                close(listening)
                unlink(presence.socket.path)
                throw SimRexError.unavailable("cannot write \(presence.pidFile.path): \(UnixSocket.describe(code))")
            }
            return .claimed(HostEndpoint(listening: listening, lock: lock, presence: presence))
        } catch {
            close(lock)
            throw error
        }
    }
}
