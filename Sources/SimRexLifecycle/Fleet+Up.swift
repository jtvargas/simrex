import Foundation
import SimRexCore

extension Fleet {
    public func up(_ request: UpRequest, deadline: Deadline, progress: (@Sendable (UpProgress) -> Void)? = nil) async throws -> UpResult {
        try home.prepare()
        let scope = ProgressScope.report
        let report: @Sendable (UpProgress) -> Void = { step in
            progress?(step)
            scope?(step.phase.words)
        }
        let acquisition = try Acquisition(request)
        let requestedName = acquisition.request.name
        if let existing = try acquisition.existing(in: ledger.all()),
           let result = try await resume(existing, acquisition, deadline: deadline, report: report) {
            return result
        }
        if let requestedName, UUID(uuidString: requestedName) != nil {
            throw ToolFailure("sim_not_found", "no simulator has the UDID \(requestedName)",
                              hint: "call sim_list to see the handles, or pass a name to sim_up to start a new simulator")
        }
        report(UpProgress(.resolving))
        let profile = try services.resolveProfile(named: request.profile, requires: request.requires)
        let target = try await catalog(deadline: deadline).resolve(device: request.device, os: request.os)
        let name = requestedName ?? "sim-" + UUID().uuidString.prefix(6).lowercased()
        if spareLimit > 0, let leased = try acquisition.leaseSpare(in: ledger, name: name, target: target, profile: profile) {
            report(UpProgress(.leasing))
            if try await renameSpare(leased, deadline: deadline) {
                return try await start(leased, source: .spare, deadline: deadline, report: report)
            }
        }
        if let rival = try acquisition.existing(in: ledger.all()),
           let result = try await resume(rival, acquisition, deadline: deadline, report: report) {
            return result
        }
        report(UpProgress(.creating))
        let udid = try await simctl.create(name: name, deviceType: target.deviceType, runtime: target.runtime, deadline: deadline)
        var record = SimRecord(
            udid: udid, name: name, deviceType: target.deviceType, runtime: target.runtime, setPath: home.deviceSet.path, phase: .leased,
            policy: request.policy ?? .ephemeral, profile: profile, idleSeconds: Self.idleSeconds(request.idleMinutes) ?? Self.defaultIdleSeconds,
            holder: request.holder, project: acquisition.request.project, paths: layout.hostFolders(udid))
        acquisition.begin(&record)
        let rival: SimRecord?
        do {
            rival = try ledger.insert(record) { acquisition.matches($0) || ($0.name == name && $0.phase != .spare) }
        } catch {
            if ledger.record(udid) == nil { _ = try? await simctl.delete(udid, deadline: .after(.seconds(30))) }
            throw error
        }
        if let rival {
            if rival.udid != udid { _ = try? await simctl.delete(udid, deadline: .after(.seconds(30))) }
            guard let existing = try acquisition.existing(in: ledger.all()), existing.udid == rival.udid,
                  let result = try await resume(existing, acquisition, deadline: deadline, report: report) else {
                throw ToolFailure("conflict", "another caller was creating '\(name)' at the same time", hint: "call sim_up again with the same name", retryable: true)
            }
            return result
        }
        return try await start(record, source: .cold, deadline: deadline, report: report)
    }

    static let defaultIdleSeconds = 1800

    static func idleSeconds(_ minutes: Int?) -> Int? {
        minutes.map { max(1, $0) * 60 }
    }

    func catalog(deadline: Deadline) async throws -> DeviceCatalog {
        async let runtimes = simctl.runtimes(deadline: deadline)
        async let deviceTypes = simctl.deviceTypes(deadline: deadline)
        return try await DeviceCatalog(runtimes: runtimes, deviceTypes: deviceTypes)
    }

    private func renameSpare(_ leased: SimRecord, deadline: Deadline) async throws -> Bool {
        do {
            try await simctl.rename(leased.udid, to: leased.name, deadline: deadline)
            return true
        } catch {
            let released = try ledger.finishTransition(leased)
            guard let claim = try ledger.claimRetirement(released, policy: .delete) else { throw Ledger.conflict(leased.udid) }
            _ = try await eraseClaimed(claim, deadline: deadline)
            try Task.checkCancellation()
            return false
        }
    }

    private func resume(_ existing: SimRecord, _ acquisition: Acquisition, deadline: Deadline,
                        report: @Sendable (UpProgress) -> Void) async throws -> UpResult? {
        var snapshot = existing
        while snapshot.transitioning {
            guard snapshot.phase == .leased, !deadline.expired else { throw Ledger.conflict(existing.udid) }
            try await Task.sleep(for: .milliseconds(100))
            guard let current = ledger.record(existing.udid), current.phase == .leased,
                  current.generation == existing.generation else { throw Ledger.conflict(existing.udid) }
            snapshot = current
        }
        guard let device = try await simctl.device(snapshot.udid, deadline: deadline) else {
            guard let claim = try ledger.claimRetirement(snapshot, policy: .delete, when: { !hosts.isRunning(udid: $0.udid) }) else {
                throw Ledger.conflict(snapshot.udid)
            }
            _ = try await eraseClaimed(claim, deadline: deadline)
            return nil
        }
        let wanted = try requestedProfile(acquisition.request, for: snapshot)
        let renewed = try acquisition.renew(snapshot, in: ledger, profile: device.isBooted ? nil : wanted)
        return try await start(renewed, source: .existing, device: device, wanted: wanted, deadline: deadline, report: report)
    }

    private func requestedProfile(_ request: UpRequest, for record: SimRecord) throws -> ProfileSpec? {
        if request.profile != nil { return try services.resolveProfile(named: request.profile, requires: request.requires) }
        guard !request.requires.isEmpty else { return nil }
        return try services.adding(requires: request.requires, to: record.profile)
    }

    private static func runningProfileWarning(_ name: String) -> String {
        "'\(name)' is already running, so the requested profile and features were not applied; call services_require to switch features on now, or sim_down with policy keep and sim_up again to boot with them"
    }

    private func start(_ record: SimRecord, source: UpSource, device: SimDevice? = nil, wanted: ProfileSpec? = nil,
                       deadline: Deadline, report: @Sendable (UpProgress) -> Void) async throws -> UpResult {
        do {
            let elapsed: Int
            if let device, device.isBooted {
                if !hosts.isRunning(udid: record.udid) {
                    report(UpProgress(.booting))
                    try await simctl.bootstatus(record.udid, deadline: deadline) { _ in }
                    await recordHeldSockets(record.udid, deadline: deadline)
                }
                elapsed = 0
            } else {
                if let device {
                    if !device.isShutdown { try await simctl.shutdown(record.udid, deadline: deadline) }
                    await reapOrphans(record.udid, deadline: deadline)
                }
                elapsed = try await boot(record, deadline: deadline, report: report)
            }
            report(UpProgress(.host))
            try await ensureHost(record.udid, deadline: deadline)
            let completed = try ledger.finishTransition(record)
            let unapplied = wanted.flatMap { $0 != completed.profile ? $0 : nil }
            return UpResult(record: completed, bootMilliseconds: elapsed, source: source,
                            warning: unapplied == nil ? nil : Self.runningProfileWarning(completed.name), adoptProfile: unapplied)
        } catch {
            _ = try? ledger.finishTransition(record)
            throw retryable(error, hint: "call sim_up again with the name '\(record.name)' to retry, or sim_down to remove it")
        }
    }

    private func boot(_ record: SimRecord, deadline: Deadline, report: @Sendable (UpProgress) -> Void) async throws -> Int {
        let clock = ContinuousClock()
        let began = clock.now
        report(UpProgress(.seeding))
        try await services.seed(udid: record.udid, runtime: record.runtime, profile: record.profile, deadline: deadline)
        report(UpProgress(.booting))
        try await simctl.boot(record.udid, deadline: deadline)
        try await simctl.bootstatus(record.udid, deadline: deadline) { stage in
            report(UpProgress(.booting, detail: "\(stage.summary) (\(stage.elapsed))"))
        }
        let bootMilliseconds = began.duration(to: clock.now).milliseconds
        report(UpProgress(.recording))
        await recordSockets(record.udid, deadline: deadline)
        return bootMilliseconds
    }

    private func ensureHost(_ udid: String, deadline: Deadline) async throws {
        do {
            try await hosts.ensureRunning(udid: udid, deadline: deadline)
        } catch {
            throw deletedMeanwhile(udid) ?? retryable(error, hint: "the simulator is booted but its host did not start; call sim_up again with the same name")
        }
    }

    private func deletedMeanwhile(_ udid: String) -> ToolFailure? {
        if let phase = ledger.record(udid)?.phase, phase != .deleting { return nil }
        return ToolFailure("conflict", "the simulator was deleted by another caller while it was starting",
                           hint: "call sim_up again to start a new one", retryable: true)
    }

    func heldSockets(_ udid: String, deadline: Deadline) async -> [String] {
        let limit = deadline.sooner(of: .seconds(10))
        guard let pid = try? await simctl.launchdPid(udid, deadline: limit) else { return [] }
        return (try? await SocketProbe.folders(heldBy: [pid], layout: layout, runner: runner, deadline: limit)) ?? []
    }

    func recordHeldSockets(_ udid: String, deadline: Deadline) async {
        let found = await heldSockets(udid, deadline: deadline)
        guard !found.isEmpty else { return }
        _ = try? ledger.update(udid) { record in
            record.paths += found.filter { !record.paths.contains($0) }
        }
    }

    func recordSockets(_ udid: String, deadline: Deadline) async {
        var folders: [String] = []
        for attempt in 0..<5 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(200)) }
            folders = await heldSockets(udid, deadline: deadline)
            if folders.count >= 3 { break }
        }
        let found = folders
        _ = try? ledger.update(udid) { record in
            record.paths += found.filter { !record.paths.contains($0) }
            record.lastUsedAt = Date()
        }
    }
}
