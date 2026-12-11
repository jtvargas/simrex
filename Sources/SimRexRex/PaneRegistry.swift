import Darwin
import Foundation
import SimRexCore

public enum ProcessBirth {
    public static func of(_ pid: Int32) -> Double? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
    }
}

public struct PaneEntry: Codable, Sendable, Equatable {
    public var block: String
    public var pid: Int32
    public var udid: String
    public var name: String
    public var started: Double?

    public init(block: String, pid: Int32, udid: String, name: String) {
        self.block = block
        self.pid = pid
        self.udid = udid
        self.name = name
        started = ProcessBirth.of(pid)
    }

    public var isAlive: Bool {
        guard kill(pid, 0) == 0 || errno == EPERM else { return false }
        guard let started else { return true }
        return ProcessBirth.of(pid) == started
    }
}

public struct PaneRegistry: Sendable {
    public static let servicesSignal = SIGUSR1
    private let folder: URL

    public init(home: Home) {
        folder = home.run.appendingPathComponent("panes")
    }

    public func register(_ entry: PaneEntry) throws {
        try AtomicFile.write(json: entry, to: file(entry.block))
    }

    public func unregister(block: String) {
        try? FileManager.default.removeItem(at: file(block))
    }

    public func entries() -> [PaneEntry] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url in
            guard let entry = try? AtomicFile.read(json: PaneEntry.self, from: url) else { return nil }
            if entry.isAlive { return entry }
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    public func entry(block: String) -> PaneEntry? {
        entries().first { $0.block == block }
    }

    public func entries(udid: String) -> [PaneEntry] {
        entries().filter { $0.udid == udid }
    }

    public func toggleServices(block: String) throws {
        guard let entry = entry(block: block) else {
            throw ToolFailure("no_pane", "no SimRex pane is registered for \(block)", hint: "open one with `simrex attach <sim>`")
        }
        kill(entry.pid, PaneRegistry.servicesSignal)
    }

    private func file(_ block: String) -> URL {
        let safe = block.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        return folder.appendingPathComponent(String(safe) + ".json")
    }
}
