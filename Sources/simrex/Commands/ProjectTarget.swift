import Foundation
import SimRexCore

struct ProjectTarget: Sendable {
    let root: URL
    let containers: [URL]

    static func discover(directory: String? = nil, project: String? = nil, workspace: String? = nil) throws -> Self {
        guard project == nil || workspace == nil else {
            throw ToolFailure("invalid", "--project and --workspace select different build containers", hint: "pass only one of them")
        }
        let manager = FileManager.default
        let start = try Self.folder(directory ?? manager.currentDirectoryPath)
        if let path = workspace ?? project {
            let container = try Self.folder(path, relativeTo: start)
            let suffix = workspace == nil ? "xcodeproj" : "xcworkspace"
            guard container.pathExtension == suffix else {
                throw ToolFailure("invalid", "\(path) is not a .\(suffix)", hint: "pass the .xcodeproj with --project or the .xcworkspace with --workspace")
            }
            return Self(root: container.deletingLastPathComponent(), containers: [container])
        }

        var folder = start
        let home = manager.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        while folder.path != "/" && (folder == start || folder.path != home) {
            let entries: [String]
            do {
                entries = try manager.contentsOfDirectory(atPath: folder.path)
            } catch {
                guard folder != start else {
                    throw ToolFailure("not_found", "cannot read \(folder.path)", hint: "pass --directory with the folder that contains the Xcode project")
                }
                break
            }
            if let target = target(in: folder, entries: entries) { return target }
            if (folder == start || entries.contains(".git")), entries.contains("ios") {
                let ios = folder.appendingPathComponent("ios", isDirectory: true).resolvingSymlinksInPath()
                if let contents = try? manager.contentsOfDirectory(atPath: ios.path), let target = target(in: ios, entries: contents) { return target }
            }
            if directory != nil || entries.contains(".git") || folder.path == home { break }
            folder.deleteLastPathComponent()
        }
        return Self(root: start, containers: [])
    }

    private static func target(in root: URL, entries: [String]) -> Self? {
        var containers: [URL] = []
        for name in entries where !name.hasPrefix(".") && (name.hasSuffix(".xcworkspace") || name.hasSuffix(".xcodeproj")) {
            let item = root.appendingPathComponent(name, isDirectory: true)
            if isFolder(item) { containers.append(item) }
        }
        guard !containers.isEmpty else { return nil }
        let workspaces = containers.filter { $0.pathExtension == "xcworkspace" }
        return Self(root: root, containers: (workspaces.isEmpty ? containers : workspaces).sorted { $0.path < $1.path })
    }

    private static func folder(_ path: String, relativeTo base: URL? = nil) throws -> URL {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true, relativeTo: base)
            .absoluteURL.resolvingSymlinksInPath().standardizedFileURL
        guard !path.isEmpty, isFolder(url) else {
            throw ToolFailure("not_found", "no directory at \(url.path)", hint: "check --directory and the path to the .xcodeproj or .xcworkspace")
        }
        return url
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    static func resolve(_ explicit: String?) async throws -> String {
        try await Composition.withClient { client in
            if let explicit { return try await client.resolve(explicit).udid }
            let target = try discover()
            return try await target.simulator(in: client.fleet.list(includeSpares: false))
        }
    }

    func simulator(in records: [SimRecord]) throws -> String {
        let matches = records.filter { record in
            guard record.phase == .leased || record.phase == .kept, let path = record.project, path.hasPrefix("/") else { return false }
            return path == root.path || URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL.path == root.path
        }
        guard let only = matches.first else {
            throw ToolFailure("sim_not_found", "no simulator belongs to \(root.path)", hint: "run simrex run from the project, or use simrex list and pass a simulator explicitly")
        }
        guard matches.count == 1 else {
            let choices = matches.map { "\($0.name) (\($0.udid))" }.joined(separator: ", ")
            throw ToolFailure("ambiguous_sim", "more than one simulator belongs to \(root.path): \(choices)", hint: "pass the simulator's UDID explicitly")
        }
        return only.udid
    }
}
