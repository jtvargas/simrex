import Foundation
import SimRexCore

struct LaunchLock: Sendable {
    private let descriptor: Int32

    static func acquire(at url: URL, deadline: Deadline) async throws -> LaunchLock {
        let descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw SimRexError.unavailable("cannot open \(url.path): \(UnixSocket.describe(errno))")
        }
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            do {
                try deadline.check("waiting for another client to finish starting the host (\(url.path))")
                try await Task.sleep(for: .milliseconds(20))
            } catch {
                close(descriptor)
                throw error
            }
        }
        return LaunchLock(descriptor: descriptor)
    }

    func release() {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}
