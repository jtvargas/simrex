import Darwin
import Foundation

struct SimProcess: Sendable, Equatable {
    let pid: pid_t
    let udid: String
    let executable: String
    let dataPath: String

    var summary: String {
        "process \(pid) \(executable.split(separator: "/").last.map(String.init) ?? executable) (simulator daemon)"
    }
}

struct ProcessProbe: Sendable {
    let simulatorProcesses: @Sendable () -> [SimProcess]

    static let system = ProcessProbe { ProcessArguments.simulatorProcesses() }

    func carrying(_ udid: String) -> [SimProcess] {
        simulatorProcesses().filter { $0.udid == udid }
    }
}

enum ProcessArguments {
    private static let udidKey = Array("SIMULATOR_UDID=".utf8)
    private static let dataKey = Array("SIMULATOR_SHARED_RESOURCES_DIRECTORY=".utf8)

    static func simulatorProcesses() -> [SimProcess] {
        let expected = proc_listallpids(nil, 0)
        guard expected > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(expected) + 64)
        let listed = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard listed > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: argumentLimit())
        return pids.prefix(Int(listed)).compactMap { pid in
            guard pid > 0, let size = load(pid, into: &buffer) else { return nil }
            return simulatorProcess(pid: pid, arguments: buffer[..<size])
        }
    }

    static func simulatorProcess(pid: pid_t, arguments bytes: ArraySlice<UInt8>) -> SimProcess? {
        let header = MemoryLayout<Int32>.size
        guard bytes.count > header, mentionsSimulator(bytes) else { return nil }
        let argumentCount = bytes.prefix(header).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var cursor = bytes.startIndex + header
        func field() -> ArraySlice<UInt8>? {
            guard cursor < bytes.endIndex else { return nil }
            let end = bytes[cursor...].firstIndex(of: 0) ?? bytes.endIndex
            defer { cursor = min(end + 1, bytes.endIndex) }
            return bytes[cursor..<end]
        }
        guard let executable = field() else { return nil }
        while cursor < bytes.endIndex, bytes[cursor] == 0 { cursor += 1 }
        for _ in 0..<max(0, argumentCount) { _ = field() }
        var udid: String?
        var dataPath = ""
        while let entry = field() {
            if entry.starts(with: udidKey) { udid = String(decoding: entry.dropFirst(udidKey.count), as: UTF8.self) }
            if entry.starts(with: dataKey) { dataPath = String(decoding: entry.dropFirst(dataKey.count), as: UTF8.self) }
        }
        guard let udid else { return nil }
        return SimProcess(pid: pid, udid: udid, executable: String(decoding: executable, as: UTF8.self), dataPath: dataPath)
    }

    private static func mentionsSimulator(_ bytes: ArraySlice<UInt8>) -> Bool {
        bytes.withUnsafeBytes { raw in
            udidKey.withUnsafeBytes { key in memmem(raw.baseAddress, raw.count, key.baseAddress, key.count) != nil }
        }
    }

    private static func load(_ pid: pid_t, into buffer: inout [UInt8]) -> Int? {
        var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = buffer.count
        guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0, size > 0 else { return nil }
        return size
    }

    private static func argumentLimit() -> Int {
        var name: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var limit: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctl(&name, 2, &limit, &size, nil, 0) == 0, limit > 0 else { return 1 << 20 }
        return Int(limit)
    }
}

struct ProcessClaim: Sendable {
    let prefix: String

    static let warming = ProcessClaim(prefix: "warming:")
    static let deleting = ProcessClaim(prefix: "deleting:")

    func mark() -> String {
        "\(prefix)\(getpid()):\(UUID().uuidString.prefix(8))"
    }

    func owner(of holder: String?) -> pid_t? {
        guard let holder, holder.hasPrefix(prefix) else { return nil }
        return pid_t(holder.dropFirst(prefix.count).prefix(while: \.isNumber))
    }

    func isAbandoned(_ holder: String?) -> Bool {
        guard let pid = owner(of: holder) else { return false }
        return !Self.isAlive(pid)
    }

    func isHeld(_ holder: String?) -> Bool {
        owner(of: holder).map(Self.isAlive) ?? false
    }

    static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno != ESRCH
    }
}
