import Foundation

public struct FileLock: Sendable {
    public let url: URL

    public init(_ url: URL) {
        self.url = url
    }

    public func withLock<T>(deadline: Deadline = .after(.seconds(30)), _ body: () throws -> T) throws -> T {
        let descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw SimRexError.unavailable("cannot open lock \(url.path): \(String(cString: strerror(errno)))") }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else {
                throw SimRexError.unavailable("cannot lock \(url.path): \(String(cString: strerror(errno)))")
            }
            try deadline.check("waiting for lock \(url.lastPathComponent)")
            usleep(20_000)
        }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}

public enum AtomicFile {
    private static let suffixLength = 8
    private static let staleAfter: TimeInterval = 60

    public static func write(_ data: Data, to url: URL, permissions: Int = 0o644) throws {
        let manager = FileManager.default
        let destination = (try? manager.destinationOfSymbolicLink(atPath: url.path)) == nil ? url : url.resolvingSymlinksInPath()
        let folder = destination.deletingLastPathComponent(), prefix = ".\(destination.lastPathComponent)."
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appendingPathComponent(prefix + UUID().uuidString.prefix(suffixLength))
        do {
            try data.write(to: temporary)
            try manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: temporary.path)
            guard rename(temporary.path, destination.path) == 0 else {
                throw SimRexError.unavailable("cannot replace \(destination.path): \(String(cString: strerror(errno)))")
            }
        } catch {
            try? manager.removeItem(at: temporary)
            throw error
        }
        removeAbandoned(in: folder, named: prefix)
    }

    private static func removeAbandoned(in folder: URL, named prefix: String) {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.hasPrefix(prefix) && name.count == prefix.count + suffixLength {
            let path = folder.appendingPathComponent(name).path
            guard let written = (try? manager.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
                  written.timeIntervalSinceNow < -staleAfter else { continue }
            try? manager.removeItem(atPath: path)
        }
    }

    public static func write<T: Encodable>(json value: T, to url: URL, permissions: Int = 0o600) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try write(encoder.encode(value) + Data("\n".utf8), to: url, permissions: permissions)
    }

    public static func read<T: Decodable>(json type: T.Type, from url: URL) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: Data(contentsOf: url))
    }
}

extension FileManager {
    public func removeIfPresent(_ path: String) throws {
        guard fileExists(atPath: path) || (try? destinationOfSymbolicLink(atPath: path)) != nil else { return }
        try removeItem(atPath: path)
    }

    public func allocatedSize(of url: URL) -> Int64 {
        var isDirectory: ObjCBool = false
        guard fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        if !isDirectory.boolValue {
            return Int64((try? url.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0)
        }
        guard let enumerator = enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true }) else { return 0 }
        var total: Int64 = 0
        for case let item as URL in enumerator {
            total += Int64((try? item.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}
