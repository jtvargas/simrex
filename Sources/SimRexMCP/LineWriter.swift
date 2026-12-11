import Foundation
import SimRexCore
import Synchronization

final class LineWriter: Sendable {
    private static let maximumBacklog = 32 << 20
    private static let stallLimit = Duration.seconds(5)
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        return encoder
    }()

    private struct State {
        var pending = Data()
        var outstanding = 0
        var writing = false
        var closed = false
    }

    private let handle: FileHandle
    private let descriptor: Int32
    private let queue = DispatchQueue(label: "simrex.mcp.output")
    private let state = Mutex(State())
    private let onFailure: @Sendable () -> Void

    init(_ handle: FileHandle, onFailure: @escaping @Sendable () -> Void) {
        self.handle = handle
        descriptor = handle.fileDescriptor
        self.onFailure = onFailure
    }

    func start() -> Int32? {
        let flags = fcntl(descriptor, F_GETFL)
        _ = fcntl(descriptor, F_SETNOSIGPIPE, 1)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
            fail(errno)
            return nil
        }
        return flags
    }

    var readerIsGone: Bool {
        var probe = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        return poll(&probe, 1, 0) > 0 && probe.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0
    }

    func send(_ message: JSONValue) {
        guard var line = try? Self.encoder.encode(message) else { return fail(EINVAL) }
        line.append(0x0A)
        let overflow = state.withLock { state in
            guard !state.closed else { return false }
            guard line.count <= Self.maximumBacklog - state.outstanding else { return true }
            if state.pending.isEmpty { state.pending = line } else { state.pending.append(line) }
            state.outstanding += line.count
            if !state.writing {
                state.writing = true
                queue.async { self.pump() }
            }
            return false
        }
        if overflow { fail(ENOBUFS) }
    }

    func finish(restoring flags: Int32) async {
        await withCheckedContinuation { done in
            queue.async {
                self.close()
                _ = fcntl(self.descriptor, F_SETFL, flags)
                done.resume()
            }
        }
    }

    @discardableResult
    func close() -> Bool {
        state.withLock { state in
            guard !state.closed else { return false }
            state.closed = true
            state.pending = Data()
            return true
        }
    }

    private func fail(_ code: Int32) {
        guard close() else { return }
        onFailure()
        Diagnostics.report("output closed (\(String(cString: strerror(code)))); pending replies discarded")
    }

    private func pump() {
        while let data = state.withLock({ state -> Data? in
            guard !state.pending.isEmpty else {
                state.writing = false
                return nil
            }
            defer { state.pending = Data() }
            return state.pending
        }) {
            if let code = writeAll(data) {
                fail(code)
                return
            }
            state.withLock { $0.outstanding -= data.count }
        }
    }

    private func writeAll(_ data: Data) -> Int32? {
        data.withUnsafeBytes { bytes in
            var offset = 0
            var lastWrite = ContinuousClock.now
            while offset < bytes.count {
                if state.withLock({ $0.closed }) { return ECANCELED }
                let count = write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                if count > 0 {
                    lastWrite = .now
                    offset += count
                    continue
                }
                let code = count == 0 ? EIO : errno
                if code == EINTR { continue }
                guard code == EAGAIN || code == EWOULDBLOCK else { return code }
                if lastWrite.duration(to: .now) >= Self.stallLimit { return ETIMEDOUT }
                var waiting = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                if poll(&waiting, 1, 100) < 0, errno != EINTR { return errno }
                if waiting.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 { return EPIPE }
            }
            return nil
        }
    }
}

enum Diagnostics {
    static func report(_ text: String) {
        _ = fcntl(STDERR_FILENO, F_SETNOSIGPIPE, 1)
        let line = Array("simrex mcp: \(text)\n".utf8)
        _ = line.withUnsafeBytes { write(STDERR_FILENO, $0.baseAddress, $0.count) }
    }
}
