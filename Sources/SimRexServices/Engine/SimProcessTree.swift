import Darwin
import Foundation

struct SimProcessTree: Sendable {
    struct Member: Sendable {
        let pid: pid_t
        let name: String
        let started: Date
    }

    let members: [Member]

    var bytes: Int64 {
        members.reduce(0) { $0 + Self.footprint($1.pid) }
    }

    func oldest(named name: String) -> Member? {
        members.lazy.filter { $0.name == name }.min { ($0.started, $0.pid) < ($1.started, $1.pid) }
    }

    static func capture(udid: String) -> SimProcessTree? {
        let all = processes()
        guard let root = root(udid: udid, among: all) else { return nil }
        var children: [pid_t: [pid_t]] = [:]
        for (pid, process) in all { children[process.parent, default: []].append(pid) }
        var members: [Member] = []
        var seen: Set<pid_t> = []
        var stack = [root]
        while let pid = stack.popLast() {
            guard seen.insert(pid).inserted, let process = all[pid] else { continue }
            members.append(Member(pid: pid, name: process.name, started: process.started))
            stack.append(contentsOf: children[pid] ?? [])
        }
        return SimProcessTree(members: members)
    }

    private struct Process {
        let parent: pid_t
        let name: String
        let started: Date
    }

    private static func root(udid: String, among all: [pid_t: Process]) -> pid_t? {
        let marker = Data("\(udid)/data/var/run/launchd_bootstrap".utf8)
        return all.filter { $0.value.name == "launchd_sim" }.keys.sorted().first { arguments($0)?.range(of: marker) != nil }
    }

    private static func processes() -> [pid_t: Process] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [:] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 256)
        let filled = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        var result: [pid_t: Process] = [:]
        for pid in pids.prefix(max(0, Int(filled))) where pid > 0 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { continue }
            let long = text(info.pbi_name)
            let start = TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000
            result[pid] = Process(parent: pid_t(info.pbi_ppid), name: long.isEmpty ? text(info.pbi_comm) : long,
                                  started: Date(timeIntervalSince1970: start))
        }
        return result
    }

    private static func text<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static func arguments(_ pid: pid_t) -> Data? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return Data(buffer.prefix(size))
    }

    private static func footprint(_ pid: pid_t) -> Int64 {
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? Int64(usage.ri_phys_footprint) : 0
    }
}
