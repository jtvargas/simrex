import Foundation
import SimRexCore

actor LineWriter {
    private let handle: FileHandle
    private let descriptor: Int32
    private var isOpen = true

    init(_ handle: FileHandle) {
        self.handle = handle
        self.descriptor = handle.fileDescriptor
        _ = fcntl(descriptor, F_SETNOSIGPIPE, 1)
    }

    nonisolated var readerIsGone: Bool {
        var probe = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        return poll(&probe, 1, 0) > 0 && probe.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0
    }

    func send(_ message: JSONValue) {
        guard isOpen else { return }
        var line = Array(message.serialized.utf8)
        line.append(0x0A)
        guard let failure = Self.writeAll(line, to: descriptor) else { return }
        isOpen = false
        Diagnostics.report("output closed (\(String(cString: strerror(failure)))); further replies are dropped")
    }

    private static func writeAll(_ bytes: [UInt8], to descriptor: Int32) -> Int32? {
        bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written > 0 {
                    offset += written
                    continue
                }
                let code = written == 0 ? EIO : errno
                switch code {
                case EINTR: continue
                case EAGAIN:
                    var waiting = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&waiting, 1, 1000)
                default: return code
                }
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
