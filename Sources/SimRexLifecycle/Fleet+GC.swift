import Foundation
import SimRexCore

extension Fleet {
    public func gc(includeForeign: Bool = false, deadline: Deadline) async throws -> GCReport {
        try home.prepare()
        var report = GCReport()
        let (records, damaged) = try ledger.snapshot()
        let devices = try await simctl.devices(deadline: deadline)
        let present = Set(devices.map(\.udid))
        let recorded = Set(records.map(\.udid))
        report.problems += damaged.map(Self.damagedRecordProblem)
        report.collected += await reapStrayProcesses(records: records, deadline: deadline)

        for record in records {
            let devicePresent = present.contains(record.udid)
            guard let reason = reasonToCollect(record, devicePresent: devicePresent) else { continue }
            let policy: DownPolicy = reason == .idle && record.policy == .keep ? .keep : .delete
            guard let claim = try ledger.claimRetirement(record, policy: policy, when: { current in
                current.lastUsedAt == record.lastUsedAt && reasonToCollect(current, devicePresent: devicePresent) == reason
            }) else { continue }
            report.collected.append(try await collect(claim, previousPhase: record.phase, reason: reason, deadline: deadline))
        }
        while !deadline.expired, case .evict(let claim) = try ledger.planSpare(like: nil, limit: spareLimit) {
            report.collected.append(try await collect(claim, previousPhase: .spare, reason: .excessSpare, deadline: deadline))
        }
        for device in devices where !recorded.contains(device.udid) && !damaged.contains(device.udid) && ledger.record(device.udid) == nil
            && isSettled(home.deviceFolder(device.udid)) {
            let stray = SimRecord(udid: device.udid, name: device.name, deviceType: device.deviceType, runtime: device.runtime,
                                  setPath: home.deviceSet.path, phase: .deleting, policy: .ephemeral, profile: .stock, idleSeconds: 0)
            guard let claim = try ledger.claimRetirement(stray, policy: .delete, origin: .unrecorded, when: {
                !hosts.isRunning(udid: $0.udid) && isSettled(home.deviceFolder($0.udid))
            }) else { continue }
            report.collected.append(try await collect(claim, previousPhase: .deleting, reason: .unrecorded, deadline: deadline))
        }
        for udid in ghostFolders(excluding: present) where !recorded.contains(udid) && !damaged.contains(udid) {
            let ghost = SimRecord(udid: udid, name: "", deviceType: "", runtime: "", setPath: home.deviceSet.path, phase: .deleting,
                                  policy: .ephemeral, profile: .stock, idleSeconds: 0)
            guard let claim = try ledger.claimRetirement(ghost, policy: .delete, origin: .unrecorded, when: {
                !hosts.isRunning(udid: $0.udid) && !PathProbe.exists(home.deviceFolder($0.udid).appendingPathComponent("device.plist").path)
            }) else { continue }
            report.collected.append(try await collect(claim, previousPhase: .deleting, reason: .ghost, deadline: deadline))
        }

        let tombstones = ledger.tombstones()
        for tombstone in tombstones where !present.contains(tombstone.udid) && !report.collected.contains(where: { $0.udid == tombstone.udid }) {
            if let late = await collectLate(tombstone) { report.collected.append(late) }
        }

        await findForeign(into: &report, ownDevices: present.union(tombstones.map(\.udid)), deadline: deadline)
        if includeForeign, !report.foreign.isEmpty {
            _ = await sweeper.remove(report.foreign.map(\.path))
            report.foreign = report.foreign.filter { !PathProbe.exists($0.path) }
            report.foreignDeleted = true
        }
        return report
    }

    static func damagedRecordProblem(_ udid: String) -> String {
        "the ledger record of \(udid) cannot be read, so the simulator was left as it is; call sim_down with this UDID and policy delete to remove it"
    }

    private func reasonToCollect(_ record: SimRecord, devicePresent: Bool) -> GCReport.Reason? {
        guard !record.transitioning else { return nil }
        if record.phase == .deleting { return ProcessClaim.deleting.isHeld(record.holder) ? nil : .interruptedDelete }
        if record.phase == .spare, ProcessClaim.warming.isHeld(record.holder) { return nil }
        if !devicePresent { return hosts.isRunning(udid: record.udid) ? nil : .deviceMissing }
        if record.phase == .spare, ProcessClaim.warming.isAbandoned(record.holder) { return .abandonedSpare }
        return isIdle(record) ? .idle : nil
    }

    private func reapStrayProcesses(records: [SimRecord], deadline: Deadline) async -> [GCReport.Collected] {
        let setPrefix = home.deviceSet.path + "/"
        let mine = processes.simulatorProcesses().filter {
            URL(fileURLWithPath: $0.dataPath).resolvingSymlinksInPath().path.hasPrefix(setPrefix)
        }
        var collected: [GCReport.Collected] = []
        for udid in Set(mine.map(\.udid)).sorted() {
            let record = records.first { $0.udid == udid }
            let reaped = await reapOrphans(udid, deadline: deadline) {
                guard !hosts.isRunning(udid: udid), ledger.record(udid) == record else { return false }
                guard let record else {
                    let folder = home.deviceFolder(udid)
                    return !PathProbe.exists(home.record(udid).path) && (!PathProbe.exists(folder.path) || isSettled(folder))
                }
                return !record.transitioning && record.phase != .deleting
                    && !(record.phase == .spare && ProcessClaim.warming.isHeld(record.holder))
            }
            guard !reaped.isEmpty else { continue }
            let limit = deadline.sooner(of: .seconds(3))
            while !limit.expired, !processes.carrying(udid).isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
            }
            collected.append(GCReport.Collected(
                udid: udid, name: record?.name ?? ledger.tombstone(udid)?.name, reason: .orphanProcesses, policy: record == nil ? .delete : .keep,
                freedBytes: 0, leftovers: processes.carrying(udid).map(\.summary)))
        }
        return collected
    }

    private func isIdle(_ record: SimRecord) -> Bool {
        record.phase == .leased && Date() > record.lastUsedAt.addingTimeInterval(TimeInterval(record.idleSeconds)) && !hosts.isRunning(udid: record.udid)
    }

    private func collect(_ claim: SimRecord, previousPhase: SimPhase, reason: GCReport.Reason, deadline: Deadline) async throws -> GCReport.Collected {
        let result = try await retire(claim, previousPhase: previousPhase, deadline: deadline)
        return GCReport.Collected(udid: claim.udid, name: claim.name.isEmpty ? nil : claim.name, reason: reason, policy: result.policy,
                                  freedBytes: result.freedBytes, leftovers: result.leftovers)
    }

    private func isSettled(_ folder: URL) -> Bool {
        guard let created = PathProbe.created(folder.path) else { return false }
        return Date().timeIntervalSince(created) > 60
    }

    private func ghostFolders(excluding present: Set<String>) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.deviceSet.path)) ?? []
        return names.sorted().filter { name in
            let folder = home.deviceSet.appendingPathComponent(name)
            return UUID(uuidString: name) != nil && !present.contains(name) && isSettled(folder)
                && !PathProbe.exists(folder.appendingPathComponent("device.plist").path)
        }
    }

    private func collectLate(_ tombstone: Tombstone) async -> GCReport.Collected? {
        guard !PathProbe.exists(home.record(tombstone.udid).path), !hosts.isRunning(udid: tombstone.udid) else { return nil }
        let late = sweeper.lateLeftovers(tombstone.udid)
        guard !late.isEmpty else { return nil }
        let freed = await sweeper.remove(late)
        let remaining = late.filter(PathProbe.exists)
        var updated = tombstone
        updated.freedBytes += freed
        updated.leftovers = tombstone.leftovers.filter { !late.contains($0) && (!$0.hasPrefix("/") || PathProbe.exists($0)) } + remaining
        try? ledger.entomb(updated)
        return GCReport.Collected(udid: tombstone.udid, name: tombstone.name.isEmpty ? nil : tombstone.name, reason: .lateLeftover, policy: .delete,
                                  freedBytes: freed, leftovers: remaining)
    }

    private func findForeign(into report: inout GCReport, ownDevices: Set<String>, deadline: Deadline) async {
        let limit = deadline.sooner(of: .seconds(30))
        let records = (try? ledger.all()) ?? []
        let defaultSet = Simctl(toolchain: toolchain, runner: runner, setPath: nil)
        guard let defaultDevices = try? await defaultSet.devices(deadline: limit) else {
            report.problems.append("could not list the default device set, so foreign leftovers were not checked; run gc again")
            return
        }
        guard let running = try? await runner.run(Command("/usr/bin/pgrep", ["-fl", "launchd_sim"]), deadline: limit) else {
            report.problems.append("could not list running simulators, so foreign leftovers were not checked; run gc again")
            return
        }
        let runningLines = running.text.split(whereSeparator: \.isNewline)
        let runningUDIDs = runningLines.flatMap { line in line.split(separator: "/").map(String.init).filter { UUID(uuidString: $0) != nil } }
        let known = ownDevices.union(records.map(\.udid)).union(defaultDevices.map(\.udid)).union(runningUDIDs)

        let stores = [(layout.varTmp, GCReport.ForeignKind.deviceStore, HostLayout.simDevicePrefix), (layout.tmp, .deviceStore, HostLayout.simDevicePrefix),
                      (layout.userTemp, .deviceStore, HostLayout.simDevicePrefix), (layout.simulatorLogs, .simulatorLogs, "")]
        var orphans: [(String, GCReport.ForeignKind)] = []
        for (folder, kind, prefix) in stores {
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() where name.hasPrefix(prefix) {
                let udid = String(name.dropFirst(prefix.count).prefix(36))
                let path = folder.appendingPathComponent(name).path
                if UUID(uuidString: udid) != nil, !known.contains(udid), isSettled(URL(fileURLWithPath: path)) { orphans.append((path, kind)) }
            }
        }

        let pids = runningLines.compactMap { Int32($0.prefix { $0.isNumber }) }
        if let held = try? await SocketProbe.folders(heldBy: pids, layout: layout, runner: runner, deadline: limit) {
            let claimed = Set(held).union(records.flatMap(\.paths))
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: layout.varTmp.path)) ?? []).sorted()
            for name in names where name.hasPrefix(HostLayout.launchdPrefix) {
                let path = layout.varTmp.appendingPathComponent(name).path
                if !claimed.contains(path), PathProbe.ownedByCurrentUser(path), isSettled(URL(fileURLWithPath: path)) {
                    orphans.append((path, .launchdSockets))
                }
            }
        } else {
            report.problems.append("could not read the sockets held by running simulators, so launchd socket folders were not checked; run gc again")
        }

        let manager = FileManager.default
        report.foreign = orphans.map { path, kind in
            GCReport.ForeignOrphan(path: path, kind: kind, bytes: manager.allocatedSize(of: URL(fileURLWithPath: path)))
        }
    }
}
