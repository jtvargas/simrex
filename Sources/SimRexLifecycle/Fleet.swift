import Foundation
import SimRexCore

public actor Fleet: FootprintRecording, ProfileRecording {
    let home: Home
    let toolchain: Toolchain
    let runner: any CommandRunning
    let services: any ServiceProvisioning
    let hosts: any HostControlling
    let simctl: Simctl
    let ledger: Ledger
    let layout: HostLayout
    let sweeper: Sweeper
    let audit: Audit
    let processes: ProcessProbe
    let spareLimit = max(0, ProcessInfo.processInfo.environment["SIMREX_SPARE_LIMIT"].flatMap(Int.init) ?? 1)

    public init(home: Home, toolchain: Toolchain, runner: any CommandRunning, services: any ServiceProvisioning, hosts: any HostControlling) {
        let layout = HostLayout.system
        let ledger = Ledger(home: home)
        self.home = home
        self.toolchain = toolchain
        self.runner = runner
        self.services = services
        self.hosts = hosts
        self.layout = layout
        self.ledger = ledger
        simctl = Simctl(toolchain: toolchain, runner: runner, setPath: home.deviceSet.path)
        sweeper = Sweeper(home: home, layout: layout)
        processes = .system
        audit = Audit(home: home, layout: layout, runner: runner, probe: .system)
    }

    public func list(includeSpares: Bool) async throws -> [SimRecord] {
        try ledger.snapshot(includeSpares: includeSpares).records
    }

    public func resolve(_ handle: String) async throws -> SimRecord {
        guard let match = try lookup(handle) else {
            throw ToolFailure("sim_not_found", "no simulator matches '\(handle)'", hint: "call sim_list to see the handles, or sim_up to start one")
        }
        guard match.phase != .deleting, !(match.phase == .kept && match.transitioning) else {
            throw Ledger.conflict(match.udid)
        }
        return match
    }

    public func touch(_ udid: String) async {
        _ = try? ledger.update(udid) { if $0.phase == .leased { $0.lastUsedAt = Date() } }
    }

    public func record(paths: [String], for udid: String) async {
        _ = try? ledger.update(udid) { record in
            record.paths += paths.filter { !record.paths.contains($0) }
        }
    }

    public func saveProfile(_ profile: ProfileSpec, for udid: String) async throws {
        let saved = try ledger.update(udid) { record in
            guard record.phase != .deleting else { throw Ledger.conflict(udid) }
            record.profile = profile
        }
        guard saved != nil else {
            throw ToolFailure("sim_not_found", "the profile could not be saved because the record for \(udid) is missing",
                              hint: "call sim_list to see the available simulators")
        }
    }

    func lookup(_ handle: String) throws -> SimRecord? {
        let wanted = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        let records = try ledger.all()
        if let exact = records.first(where: { $0.udid.caseInsensitiveCompare(wanted) == .orderedSame }) { return exact }
        let named = records.filter { $0.name == wanted && $0.phase != .spare }
        let live = named.filter { $0.phase != .deleting }
        if live.count > 1 {
            throw ToolFailure("ambiguous_sim", "\(live.count) simulators are named '\(wanted)'",
                              hint: "pass the UDID instead: \(live.map(\.udid).joined(separator: ", "))")
        }
        return live.first ?? named.first
    }

    func retryable(_ error: any Error, hint: String) -> ToolFailure {
        var failure = ToolFailure(error)
        failure.hint = failure.hint ?? hint
        failure.retryable = true
        return failure
    }
}
