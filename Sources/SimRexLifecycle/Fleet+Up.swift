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
        let requestedName = request.name.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        if let requestedName, let existing = try namedRecord(requestedName),
           let result = try await resume(existing, request, deadline: deadline, report: report) {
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
        if let leased = try await leaseSpare(name: name, target: target, profile: profile, request: request, deadline: deadline, report: report) {
            return try await start(leased, source: .spare, deadline: deadline, report: report)
        }
        if let requestedName, let rival = try namedRecord(requestedName),
           let result = try await resume(rival, request, deadline: deadline, report: report) {
            return result
        }
        report(UpProgress(.creating))
        let udid = try await simctl.create(name: name, deviceType: target.deviceType, runtime: target.runtime, deadline: deadline)
        let record = SimRecord(
            udid: udid, name: name, deviceType: target.deviceType, runtime: target.runtime, setPath: home.deviceSet.path, phase: .leased,
            policy: request.policy ?? .ephemeral, profile: profile, idleSeconds: Self.idleSeconds(request.idleMinutes) ?? Self.defaultIdleSeconds,
            holder: request.holder, project: request.project, paths: layout.hostFolders(udid))
        let rival: SimRecord?
        do {
            rival = try ledger.insert(record) { $0.name == name && ($0.phase == .leased || $0.phase == .kept) }
        } catch {
            _ = try? await simctl.delete(udid, deadline: .after(.seconds(30)))
            throw error
        }
        if let rival {
            _ = try? await simctl.delete(udid, deadline: .after(.seconds(30)))
            guard let result = try await resume(rival, request, deadline: deadline, report: report) else {
                throw ToolFailure("conflict", "another caller was creating '\(name)' at the same time", hint: "call sim_up again with the same name", retryable: true)
            }
            return result
        }
        return try await start(record, source: .cold, deadline: deadline, report: report)
    }

    public func refillSpare(like record: SimRecord) async {
        let deadline = Deadline.after(.seconds(240))
        guard (try? home.prepare()) != nil, let spare = await spareToWarm(like: record, deadline: deadline) else { return }
        let udid = spare.udid
        do {
            try await services.seed(udid: udid, runtime: spare.runtime, profile: spare.profile, deadline: deadline)
            try await simctl.boot(udid, deadline: deadline)
            try await simctl.bootstatus(udid, deadline: deadline) { _ in }
            await recordSockets(udid, deadline: deadline)
            try await simctl.shutdown(udid, deadline: deadline)
            try ledger.update(udid) { $0.holder = nil }
        } catch {
            _ = await erase(ledger.record(udid) ?? spare, deadline: .after(.seconds(60)))
        }
    }

    private func spareToWarm(like record: SimRecord, deadline: Deadline) async -> SimRecord? {
        let abandoned = try? ledger.claim(where: { Self.isSpare($0, like: record) && ProcessClaim.warming.isAbandoned($0.holder) }) {
            $0.holder = ProcessClaim.warming.mark()
        }
        if let abandoned { return abandoned }
        guard let records = try? ledger.all(), !records.contains(where: { Self.isSpare($0, like: record) }) else { return nil }
        let shortType = record.deviceType.split(separator: ".").last.map(String.init) ?? record.deviceType
        let name = "simrex-spare-\(shortType)-\(record.profile.name ?? "custom")"
        guard let udid = try? await simctl.create(name: name, deviceType: record.deviceType, runtime: record.runtime, deadline: deadline) else { return nil }
        let spare = SimRecord(
            udid: udid, name: name, deviceType: record.deviceType, runtime: record.runtime, setPath: home.deviceSet.path, phase: .spare,
            policy: .ephemeral, profile: record.profile, idleSeconds: record.idleSeconds, holder: ProcessClaim.warming.mark(),
            paths: layout.hostFolders(udid))
        let inserted = (try? ledger.insert(spare) { Self.isSpare($0, like: record) } == nil) ?? false
        guard inserted else {
            _ = try? await simctl.delete(udid, deadline: .after(.seconds(30)))
            return nil
        }
        return spare
    }

    private static func isSpare(_ candidate: SimRecord, like record: SimRecord) -> Bool {
        candidate.phase == .spare && candidate.deviceType == record.deviceType && candidate.runtime == record.runtime
            && candidate.profile.name == record.profile.name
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

    private func namedRecord(_ handle: String) throws -> SimRecord? {
        let usable = try ledger.all().filter { $0.phase == .leased || $0.phase == .kept }
        return usable.first { $0.udid.caseInsensitiveCompare(handle) == .orderedSame } ?? usable.first { $0.name == handle }
    }

    private func resume(_ existing: SimRecord, _ request: UpRequest, deadline: Deadline, report: @Sendable (UpProgress) -> Void) async throws -> UpResult? {
        guard let device = try await simctl.device(existing.udid, deadline: deadline) else {
            _ = await erase(existing, deadline: deadline)
            return nil
        }
        let wanted = try requestedProfile(request, for: existing)
        let renewed = try ledger.update(existing.udid) { record in
            record.phase = .leased
            record.lastUsedAt = Date()
            record.policy = request.policy ?? record.policy
            record.idleSeconds = Self.idleSeconds(request.idleMinutes) ?? record.idleSeconds
            record.holder = request.holder ?? record.holder
            record.project = request.project ?? record.project
            if let wanted, !device.isBooted { record.profile = wanted }
        }
        guard let renewed else { return nil }
        if device.isBooted {
            if !hosts.isRunning(udid: renewed.udid) {
                report(UpProgress(.booting))
                do {
                    try await simctl.bootstatus(renewed.udid, deadline: deadline) { _ in }
                } catch {
                    throw deletedMeanwhile(renewed.udid) ?? retryable(error, hint: "call sim_up again with the name '\(renewed.name)' to retry, or sim_down to remove it")
                }
                await recordHeldSockets(renewed.udid, deadline: deadline)
            }
            report(UpProgress(.host))
            try await ensureHost(renewed.udid, deadline: deadline)
            let unapplied = wanted.flatMap { $0 != renewed.profile ? $0 : nil }
            return UpResult(record: renewed, bootMilliseconds: 0, source: .existing,
                            warning: unapplied == nil ? nil : Self.runningProfileWarning(renewed.name), adoptProfile: unapplied)
        }
        if !device.isShutdown {
            try await simctl.shutdown(renewed.udid, deadline: deadline)
        }
        await reapOrphans(renewed.udid, deadline: deadline)
        return try await start(renewed, source: .existing, deadline: deadline, report: report)
    }

    private func requestedProfile(_ request: UpRequest, for record: SimRecord) throws -> ProfileSpec? {
        if request.profile != nil { return try services.resolveProfile(named: request.profile, requires: request.requires) }
        guard !request.requires.isEmpty else { return nil }
        return try services.adding(requires: request.requires, to: record.profile)
    }

    private static func runningProfileWarning(_ name: String) -> String {
        "'\(name)' is already running, so the requested profile and features were not applied; call services_require to switch features on now, or sim_down with policy keep and sim_up again to boot with them"
    }

    private func leaseSpare(name: String, target: DeviceTarget, profile: ProfileSpec, request: UpRequest, deadline: Deadline,
                            report: @Sendable (UpProgress) -> Void) async throws -> SimRecord? {
        let leased = try ledger.claim(where: {
            $0.phase == .spare && $0.holder == nil && $0.deviceType == target.deviceType && $0.runtime == target.runtime && $0.profile.name == profile.name
        }) { record in
            record.name = name
            record.phase = .leased
            record.policy = request.policy ?? .ephemeral
            record.profile = profile
            record.idleSeconds = Self.idleSeconds(request.idleMinutes) ?? Self.defaultIdleSeconds
            record.holder = request.holder
            record.project = request.project
            record.lastUsedAt = Date()
        }
        guard let leased else { return nil }
        report(UpProgress(.leasing))
        do {
            try await simctl.rename(leased.udid, to: name, deadline: deadline)
            return leased
        } catch {
            _ = await erase(leased, deadline: deadline)
            return nil
        }
    }

    private func start(_ record: SimRecord, source: UpSource, deadline: Deadline, report: @Sendable (UpProgress) -> Void) async throws -> UpResult {
        let retryHint = "call sim_up again with the name '\(record.name)' to retry, or sim_down to remove it"
        let clock = ContinuousClock()
        let began = clock.now
        do {
            report(UpProgress(.seeding))
            try await services.seed(udid: record.udid, runtime: record.runtime, profile: record.profile, deadline: deadline)
            report(UpProgress(.booting))
            try await simctl.boot(record.udid, deadline: deadline)
            try await simctl.bootstatus(record.udid, deadline: deadline) { stage in
                report(UpProgress(.booting, detail: "\(stage.summary) (\(stage.elapsed))"))
            }
        } catch {
            throw deletedMeanwhile(record.udid) ?? retryable(error, hint: retryHint)
        }
        let bootMilliseconds = began.duration(to: clock.now).milliseconds
        report(UpProgress(.recording))
        await recordSockets(record.udid, deadline: deadline)
        report(UpProgress(.host))
        try await ensureHost(record.udid, deadline: deadline)
        return UpResult(record: ledger.record(record.udid) ?? record, bootMilliseconds: bootMilliseconds, source: source)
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

    private func recordSockets(_ udid: String, deadline: Deadline) async {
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
