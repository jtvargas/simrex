import Foundation
import SimRexCore
import SimRexDisplay
import SimRexHost
import SimRexLifecycle

extension InputEngine: ClientObserving {}

struct StandingHost: HostControlling {
    func ensureRunning(udid: String, deadline: Deadline) async throws {}
    func stop(udid: String, deadline: Deadline) async {}
    func isRunning(udid: String) -> Bool { true }
}

struct FleetLifecycle: HostLifecycle {
    let fleet: Fleet
    let boot: BootProbe

    func currentRecord(udid: String) async -> SimRecord? {
        try? await fleet.resolve(udid)
    }

    func touch(udid: String) async {
        await fleet.touch(udid)
    }

    func retire(udid: String, policy: Policy, generation: String?, deadline: Deadline) async {
        _ = try? await fleet.down(udid, policy: policy == .ephemeral ? .delete : .keep, generation: generation, deadline: deadline)
    }

    func refillSpare(like record: SimRecord) async {
        await fleet.refillSpare(like: record)
    }

    func isSimulatorBooted(udid: String) async -> Bool {
        await boot.isBooted(udid: udid)
    }
}

struct BootProbe: Sendable {
    private struct Listing: Decodable {
        struct Device: Decodable {
            let udid: String
            let state: String
        }

        let devices: [String: [Device]]
    }

    private static let patience = Duration.seconds(15)

    let toolchain: Toolchain
    let runner: any CommandRunning
    let setPath: String

    func isBooted(udid: String) async -> Bool {
        if let known = DeviceFiles(setPath: setPath, udid: udid).isBooted { return known }
        let command = toolchain.simctlCommand(set: setPath, ["list", "devices", "--json"])
        guard let output = try? await runner.checked(command, deadline: .after(Self.patience)),
              let listing = try? JSONDecoder().decode(Listing.self, from: output.stdout) else { return true }
        return listing.devices.values.joined().contains { $0.udid == udid && $0.state == "Booted" }
    }
}

struct DeviceFiles {
    private static let bootedState = 3
    private static let launchd = "launchd_sim"

    let setPath: String
    let udid: String

    var isBooted: Bool? {
        guard let state else { return nil }
        guard state == Self.bootedState else { return false }
        return launchdIsAlive ? true : nil
    }

    private var folder: URL { URL(fileURLWithPath: setPath).appendingPathComponent(udid) }

    private var state: Int? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("device.plist")),
              let record = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return record["state"] as? Int
    }

    private var launchdIsAlive: Bool {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("data/var/run/syslog.pid"), encoding: .utf8),
              let logger = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), let parent = Self.process(logger)?.parent,
              Self.process(parent)?.name == Self.launchd else { return false }
        return Self.arguments(parent)?.range(of: Data("\(udid)/data/var/run/".utf8)) != nil
    }

    private static func process(_ pid: pid_t) -> (parent: pid_t, name: String)? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let name = withUnsafeBytes(of: info.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let short = withUnsafeBytes(of: info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (pid_t(info.pbi_ppid), name.isEmpty ? short : name)
    }

    private static func arguments(_ pid: pid_t) -> Data? {
        var query = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&query, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&query, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return Data(buffer.prefix(size))
    }
}
