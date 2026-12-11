import Foundation
import SimRexCore

struct HostPresence: Sendable {
    struct Holder: Sendable {
        let pid: Int32?
    }

    let socket: URL
    let pidFile: URL

    init(home: Home, udid: String) {
        socket = home.hostSocket(udid)
        pidFile = home.hostPidFile(udid)
    }

    var isAnswering: Bool { UnixSocket.isAnswering(socket) }

    var isGone: Bool { holder() == nil && !isAnswering }

    func holder() -> Holder? {
        let descriptor = open(pidFile.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        if flock(descriptor, LOCK_SH | LOCK_NB) == 0 {
            flock(descriptor, LOCK_UN)
            return nil
        }
        return errno == EWOULDBLOCK ? Holder(pid: PidFile.read(descriptor)) : nil
    }

    func vanishes(within limit: Duration) async -> Bool {
        let deadline = Deadline.after(limit)
        while !isGone {
            guard !deadline.expired, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    func sweep() {
        let descriptor = open(pidFile.path, O_RDWR | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT && !isAnswering { unlink(socket.path) }
            return
        }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return }
        defer { flock(descriptor, LOCK_UN) }
        guard PidFile.isCurrent(descriptor, at: pidFile), !isAnswering else { return }
        unlink(socket.path)
        unlink(pidFile.path)
    }
}
