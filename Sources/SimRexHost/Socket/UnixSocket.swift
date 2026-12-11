import Foundation
import SimRexCore

enum UnixSocket {
    static let longestPath = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1

    private static let bufferBytes: Int32 = 512 * 1024
    private static let backlog: Int32 = 128

    static func address(for url: URL) throws -> sockaddr_un {
        var address = sockaddr_un()
        let path = Array(url.path.utf8)
        guard path.count <= longestPath else {
            throw SimRexError.invalid(
                "the socket path is \(path.count) bytes and macOS allows \(longestPath): \(url.path). Point SIMREX_HOME at a shorter folder")
        }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        return address
    }

    static func connect(to url: URL) throws -> Int32 {
        var address = try address(for: url)
        let descriptor = try open()
        while call(Darwin.connect, descriptor, &address) != 0 {
            let code = errno
            if code == EINTR { continue }
            Darwin.close(descriptor)
            throw HostFailure.unreachable(url, detail: describe(code))
        }
        guard prepare(descriptor) else {
            let code = errno
            Darwin.close(descriptor)
            throw HostFailure.unreachable(url, detail: describe(code))
        }
        return descriptor
    }

    static func listen(at url: URL) throws -> Int32 {
        var address = try address(for: url)
        let descriptor = try open()
        guard call(Darwin.bind, descriptor, &address) == 0, chmod(url.path, 0o600) == 0, Darwin.listen(descriptor, backlog) == 0, prepare(descriptor) else {
            let code = errno
            Darwin.close(descriptor)
            throw SimRexError.unavailable("cannot listen on \(url.path): \(describe(code))")
        }
        return descriptor
    }

    static func isAnswering(_ url: URL) -> Bool {
        guard let descriptor = try? connect(to: url) else { return false }
        Darwin.close(descriptor)
        return true
    }

    static func prepare(_ descriptor: Int32) -> Bool {
        var enabled: Int32 = 1
        var size = bufferBytes
        let length = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(descriptor, SOL_SOCKET, SO_SNDBUF, &size, length)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVBUF, &size, length)
        let flags = fcntl(descriptor, F_GETFL)
        return flags >= 0
            && fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0
            && fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0
            && setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, length) == 0
    }

    static func describe(_ code: Int32) -> String {
        String(cString: strerror(code))
    }

    private static func open() throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw SimRexError.unavailable("cannot create a socket: \(describe(errno))") }
        return descriptor
    }

    private static func call(_ operation: (Int32, UnsafePointer<sockaddr>?, socklen_t) -> Int32, _ descriptor: Int32, _ address: inout sockaddr_un) -> Int32 {
        withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { operation(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
}
