import Foundation
import SimRexCore

struct HostLayout: Sendable {
    let varTmp: URL
    let tmp: URL
    let userTemp: URL
    let library: URL

    static let system = HostLayout(
        varTmp: URL(fileURLWithPath: "/private/var/tmp"),
        tmp: URL(fileURLWithPath: "/private/tmp"),
        userTemp: darwinUserTemp(),
        library: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library"))

    static let simDevicePrefix = "com.apple.CoreSimulator.SimDevice."
    static let launchdPrefix = "com.apple.launchd."

    var simulatorLogs: URL { library.appendingPathComponent("Logs/CoreSimulator") }
    var diagnosticReports: URL { library.appendingPathComponent("Logs/DiagnosticReports") }
    var bridgeLocks: URL { userTemp.appendingPathComponent("idb-sfb-v6") }
    var launchdSocketPrefix: String { varTmp.appendingPathComponent(Self.launchdPrefix).path }

    func hostFolders(_ udid: String) -> [String] {
        [
            varTmp.appendingPathComponent(Self.simDevicePrefix + udid).path,
            tmp.appendingPathComponent(Self.simDevicePrefix + udid).path,
            simulatorLogs.appendingPathComponent(udid).path,
        ]
    }

    func crashReports(containing needle: String) -> [String] {
        let manager = FileManager.default
        let wanted = Data(needle.utf8)
        guard let names = try? manager.contentsOfDirectory(atPath: diagnosticReports.path) else { return [] }
        return names.filter { $0.hasSuffix(".ips") }.sorted().compactMap { name in
            let url = diagnosticReports.appendingPathComponent(name)
            guard let body = try? Data(contentsOf: url, options: .mappedIfSafe), body.range(of: wanted) != nil else { return nil }
            return url.path
        }
    }

    func crashReports(ofCoalition udid: String) -> [String] {
        crashReports(containing: "\"coalitionName\" : \"\(Self.simDevicePrefix)\(udid)\"")
    }

    func abandonedBridgeLocks(since date: Date) -> [String] {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: bridgeLocks.path) else { return [] }
        let present = Set(names)
        return names.filter { $0.hasSuffix(".sock.lock") && !present.contains(String($0.dropLast(5))) }.compactMap { name in
            let path = bridgeLocks.appendingPathComponent(name).path
            guard let created = (try? manager.attributesOfItem(atPath: path))?[.creationDate] as? Date, created >= date else { return nil }
            return path
        }
    }

    func tempEntries(_ udid: String) -> [String] {
        let wanted = Self.simDevicePrefix + udid
        let names = (try? FileManager.default.contentsOfDirectory(atPath: userTemp.path)) ?? []
        return names.filter { $0.hasPrefix(wanted) }.sorted().map { userTemp.appendingPathComponent($0).path }
    }

    func deletionStaging(_ udid: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: userTemp.path)) ?? []
        return names.filter { $0.hasPrefix("Deleting-") }
            .map { userTemp.appendingPathComponent($0).appendingPathComponent(udid).path }
            .filter(PathProbe.exists)
    }

    func removeBridgeLockFolderIfEmpty() {
        rmdir(bridgeLocks.path)
    }

    private static func darwinUserTemp() -> URL {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        guard length > 0 else { return FileManager.default.temporaryDirectory }
        return URL(fileURLWithPath: String(decoding: buffer.prefix(length - 1).map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }
}

enum PathProbe {
    static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    static func created(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.creationDate] as? Date
    }

    static func ownedByCurrentUser(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_uid == getuid()
    }
}

struct MisdecodedTwin: Sendable {
    let home: Home

    func deviceFolder(_ udid: String) -> URL? {
        let path = home.deviceFolder(udid).path.decomposedStringWithCanonicalMapping
        guard path.utf8.contains(where: { $0 >= 0x80 }), let twin = String(data: Data(path.utf8), encoding: .macOSRoman) else { return nil }
        return URL(fileURLWithPath: twin)
    }

    func removeEmptyFolders(above folder: URL) {
        var parent = folder.deletingLastPathComponent()
        while parent.pathComponents.count > 2, rmdir(parent.path) == 0 {
            parent = parent.deletingLastPathComponent()
        }
    }
}

struct Sweeper: Sendable {
    let home: Home
    let layout: HostLayout

    func targets(for record: SimRecord) -> [String] {
        let recordFile = home.record(record.udid).path
        let candidates = layout.hostFolders(record.udid)
            + record.paths.compactMap(sweepable)
            + home.ownedPaths(record.udid).filter { $0 != recordFile }
            + layout.crashReports(ofCoalition: record.udid)
            + layout.abandonedBridgeLocks(since: record.createdAt)
            + layout.tempEntries(record.udid)
            + [MisdecodedTwin(home: home).deviceFolder(record.udid)?.path].compactMap { $0 }
        var seen = Set<String>()
        return candidates.filter { $0 != recordFile && seen.insert($0).inserted }
    }

    func deviceBytes(_ udid: String) async -> Int64 {
        await bytes(of: home.deviceFolder(udid))
    }

    func bytes(of folder: URL) async -> Int64 {
        FileManager.default.allocatedSize(of: folder)
    }

    func sweep(_ record: SimRecord) async -> Int64 {
        let manager = FileManager.default
        var freed: Int64 = 0
        for path in targets(for: record) where PathProbe.exists(path) {
            let bytes = manager.allocatedSize(of: URL(fileURLWithPath: path))
            if (try? manager.removeItem(atPath: path)) != nil { freed += bytes }
        }
        if let twin = MisdecodedTwin(home: home).deviceFolder(record.udid) { MisdecodedTwin(home: home).removeEmptyFolders(above: twin) }
        layout.removeBridgeLockFolderIfEmpty()
        return freed
    }

    func removeGhost(_ udid: String) async -> Int64 {
        let folder = home.deviceFolder(udid)
        guard PathProbe.exists(folder.path), !PathProbe.exists(folder.appendingPathComponent("device.plist").path) else { return 0 }
        let bytes = FileManager.default.allocatedSize(of: folder)
        return (try? FileManager.default.removeItem(at: folder)) != nil ? bytes : 0
    }

    func clearDeletionStaging(_ udid: String) async {
        for path in layout.deletionStaging(udid) {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    func lateLeftovers(_ udid: String) -> [String] {
        (layout.hostFolders(udid) + layout.tempEntries(udid) + layout.deletionStaging(udid)).filter(PathProbe.exists)
    }

    func remove(_ paths: [String]) async -> Int64 {
        let manager = FileManager.default
        return paths.reduce(into: Int64(0)) { freed, path in
            let bytes = manager.allocatedSize(of: URL(fileURLWithPath: path))
            if (try? manager.removeItem(atPath: path)) != nil { freed += bytes }
        }
    }

    private func sweepable(_ path: String) -> String? {
        let resolved = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        let protected = [layout.varTmp, layout.tmp, layout.userTemp, layout.library, home.root, home.deviceSet, home.ledger, home.run, home.logs,
                         home.snapshots, home.builds, FileManager.default.homeDirectoryForCurrentUser].map(\.standardizedFileURL.path)
        guard path.hasPrefix("/") || path.hasPrefix("~"), resolved.pathComponents.count >= 4, !protected.contains(resolved.path) else { return nil }
        return resolved.path
    }
}

struct Audit: Sendable {
    let home: Home
    let layout: HostLayout
    let runner: any CommandRunning
    let probe: ProcessProbe

    func leftovers(udid: String, recorded: [String], warmers: Set<Int32>, deadline: Deadline) async -> [String] {
        let twin = MisdecodedTwin(home: home).deviceFolder(udid)?.path
        var found = (layout.hostFolders(udid) + [home.deviceFolder(udid).path] + [twin].compactMap { $0 }).filter(PathProbe.exists)
        let shallowRoots = [layout.varTmp, layout.tmp, layout.userTemp] + ["Logs", "Caches", "Preferences", "Saved Application State"].map(layout.library.appendingPathComponent)
        for root in shallowRoots {
            search(root.path, for: udid, depth: 3, pruning: [], into: &found)
        }
        search(layout.library.appendingPathComponent("Developer").path, for: udid, depth: 4, pruning: ["DerivedData", "CoreDevice", "data"], into: &found)
        found += layout.crashReports(containing: "SimDevice.\(udid)")
        found += await processes(udid: udid, warmers: warmers, deadline: deadline)
        let claim = home.record(udid).path
        found += (recorded + home.ownedPaths(udid)).map { ($0 as NSString).expandingTildeInPath }.filter(PathProbe.exists)
        var seen = Set<String>()
        return found.filter { $0 != claim && seen.insert($0).inserted }
    }

    private func search(_ folder: String, for udid: String, depth: Int, pruning: Set<String>, into found: inout [String]) {
        guard depth > 0, let stream = opendir(folder) else { return }
        defer { closedir(stream) }
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            guard name != ".", name != "..", !pruning.contains(name) else { continue }
            let path = folder + "/" + name
            if name.contains(udid) {
                found.append(path)
                continue
            }
            guard depth > 1, isDirectory(path, type: entry.pointee.d_type) else { continue }
            search(path, for: udid, depth: depth - 1, pruning: pruning, into: &found)
        }
    }

    private func isDirectory(_ path: String, type: UInt8) -> Bool {
        if Int32(type) != DT_UNKNOWN { return Int32(type) == DT_DIR }
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    private func processes(udid: String, warmers: Set<Int32>, deadline: Deadline) async -> [String] {
        let pattern = "(launchd_sim|idb_companion|SimulatorFrameworkBridge|simrex host).*\(udid)"
        let output = try? await runner.run(Command("/usr/bin/pgrep", ["-fl", pattern]), deadline: deadline.sooner(of: .seconds(10)))
        let listed = (output?.text ?? "").split(whereSeparator: \.isNewline)
            .filter { line in Int32(line.prefix(while: \.isNumber)).map { !warmers.contains($0) } ?? true }
            .filter { !Self.isAuditHelper($0) }
        let seen = Set(listed.compactMap { Int32($0.prefix(while: \.isNumber)) })
        let carried = probe.carrying(udid).filter { !seen.contains($0.pid) && !warmers.contains($0.pid) }
        return listed.map { "process \($0.prefix(160))" } + carried.map(\.summary)
    }

    private static func isAuditHelper(_ line: Substring) -> Bool {
        line.split(separator: " ", maxSplits: 2).dropFirst().first.map { $0 == "pgrep" || $0.hasSuffix("/pgrep") } ?? false
    }
}

enum SocketProbe {
    static func folders(in listing: String, prefix: String) -> [String] {
        var found: [String] = []
        var rest = listing[...]
        while let range = rest.range(of: prefix) {
            let suffix = rest[range.upperBound...].prefix { $0.isASCII && ($0.isLetter || $0.isNumber) }
            if !suffix.isEmpty, !found.contains(prefix + suffix) { found.append(prefix + suffix) }
            rest = rest[range.upperBound...]
        }
        return found
    }

    static func folders(heldBy pids: [Int32], layout: HostLayout, runner: any CommandRunning, deadline: Deadline) async throws -> [String] {
        guard !pids.isEmpty else { return [] }
        let command = Command("/usr/sbin/lsof", ["-Fn", "-p", pids.map(String.init).joined(separator: ",")])
        let output = try await runner.run(command, deadline: deadline)
        return folders(in: output.text, prefix: layout.launchdSocketPrefix)
    }
}
