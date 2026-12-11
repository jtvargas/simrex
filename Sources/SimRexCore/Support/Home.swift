import Foundation

public struct Home: Sendable, Equatable {
    public let root: URL

    public init(root: URL) {
        self.root = root.resolvingSymlinksInPath().standardizedFileURL
    }

    public static func resolve(environment: [String: String] = ProcessInfo.processInfo.environment) -> Home {
        if let custom = environment["SIMREX_HOME"], !custom.isEmpty {
            return Home(root: URL(fileURLWithPath: (custom as NSString).expandingTildeInPath))
        }
        return Home(root: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".simrex"))
    }

    public var deviceSet: URL { root.appendingPathComponent("set") }
    public var ledger: URL { root.appendingPathComponent("ledger") }
    public var tombstones: URL { ledger.appendingPathComponent("tombstones") }
    public var lockFile: URL { root.appendingPathComponent("lock") }
    public var run: URL { root.appendingPathComponent("run") }
    public var logs: URL { root.appendingPathComponent("logs") }
    public var snapshots: URL { root.appendingPathComponent("snapshots") }
    public var exports: URL { root.appendingPathComponent("exports") }
    public var builds: URL { root.appendingPathComponent("builds") }
    public var profiles: URL { root.appendingPathComponent("profiles") }
    public var rex: URL { root.appendingPathComponent("rex") }
    public var cache: URL { root.appendingPathComponent("cache") }
    public var capabilities: URL { cache.appendingPathComponent("capabilities.json") }

    public func record(_ udid: String) -> URL { ledger.appendingPathComponent("\(udid).json") }
    public func tombstone(_ udid: String) -> URL { tombstones.appendingPathComponent("\(udid).json") }
    public func deviceFolder(_ udid: String) -> URL { deviceSet.appendingPathComponent(udid) }
    public func runFolder(_ udid: String) -> URL { run.appendingPathComponent(udid) }
    public func hostSocket(_ udid: String) -> URL { runFolder(udid).appendingPathComponent("host.sock") }
    public func hostPidFile(_ udid: String) -> URL { runFolder(udid).appendingPathComponent("host.pid") }
    public func hostLog(_ udid: String) -> URL { logFolder(udid).appendingPathComponent("host.log") }
    public func companionSocket(_ udid: String) -> URL { runFolder(udid).appendingPathComponent("idb.sock") }
    public func companionTemp(_ udid: String) -> URL { runFolder(udid).appendingPathComponent("tmp") }
    public func logFolder(_ udid: String) -> URL { logs.appendingPathComponent(udid) }
    public func snapshotFolder(_ udid: String) -> URL { snapshots.appendingPathComponent(udid) }
    public func buildFolder(_ udid: String) -> URL { builds.appendingPathComponent(udid) }

    public func prepare() throws {
        try inspect()
        let manager = FileManager.default
        for folder in [root, deviceSet, ledger, tombstones, run, logs, snapshots, exports, builds, profiles, rex, cache] {
            do {
                try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            } catch {
                throw unusable("\(folder.path) cannot be created (\(Self.reason(error)))")
            }
            guard access(folder.path, W_OK | X_OK) == 0 else { throw unusable("\(folder.path) cannot be written to") }
        }
    }

    public func inspect() throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isFolder) else { return }
        guard isFolder.boolValue else { throw unusable("it is a file, not a folder") }
        guard access(root.path, R_OK | X_OK) == 0 else { throw unusable("it cannot be read") }
    }

    private func unusable(_ why: String) -> ToolFailure {
        ToolFailure("home_unusable", "the SimRex home \(root.path) cannot be used: \(why)",
                    hint: "set SIMREX_HOME to a folder you can write to, or fix the permissions of \(root.path)")
    }

    private static func reason(_ error: any Error) -> String {
        guard let cause = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError, cause.domain == NSPOSIXErrorDomain else {
            return error.localizedDescription
        }
        return String(cString: strerror(Int32(cause.code)))
    }

    public func ownedPaths(_ udid: String) -> [String] {
        [record(udid), runFolder(udid), logFolder(udid), snapshotFolder(udid), buildFolder(udid)].map(\.path)
    }
}
