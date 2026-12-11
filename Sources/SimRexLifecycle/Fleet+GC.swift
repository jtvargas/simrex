import Foundation
import SimRexCore

extension Fleet {
    public func gc(includeForeign: Bool = false, deadline: Deadline) async throws -> GCReport {
        try home.prepare()
        var report = GCReport()
        let records = try ledger.all()
        let devices = try await simctl.devices(deadline: deadline)
        let present = Set(devices.map(\.udid))
        let recorded = Set(records.map(\.udid))
        let damaged = ledger.unreadable()
        report.problems += damaged.map(Self.damagedRecordProblem)
        report.collected += await reapStrayProcesses(records: records, deadline: deadline)

        for record in records {
            if let reason = reasonToCollect(record, devicePresent: present.contains(record.udid)) {
                report.collected.append(await collect(record, reason: reason, deadline: deadline))
            } else if isIdle(record) {
                report.collected.append(try await retire(record, deadline: deadline))
            }
        }
        for device in devices where !recorded.contains(device.udid) && !damaged.contains(device.udid) && ledger.record(device.udid) == nil
            && isSettled(home.deviceFolder(device.udid)) {
            let stray = SimRecord(udid: device.udid, name: device.name, deviceType: device.deviceType, runtime: device.runtime,
                                  setPath: home.deviceSet.path, phase: .deleting, policy: .ephemeral, profile: .stock, idleSeconds: 0)
            report.collected.append(await collect(stray, reason: .unrecorded, deadline: deadline))
        }
        for udid in ghostFolders(excluding: present) {
            let ghost = SimRecord(udid: udid, name: "", deviceType: "", runtime: "", setPath: home.deviceSet.path, phase: .deleting,
                                  policy: .ephemeral, profile: .stock, idleSeconds: 0)
            report.collected.append(await collect(ghost, reason: .ghost, deadline: deadline))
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
        if record.phase == .deleting { return ProcessClaim.deleting.isHeld(record.holder) ? nil : .interruptedDelete }
        if !devicePresent { return .deviceMissing }
        if record.phase == .spare, ProcessClaim.warming.isAbandoned(record.holder) { return .abandonedSpare }
        return nil
    }

    private func reapStrayProcesses(records: [SimRecord], deadline: Deadline) async -> [GCReport.Collected] {
        let setPrefix = home.deviceSet.path + "/"
        let mine = processes.simulatorProcesses().filter {
            URL(fileURLWithPath: $0.dataPath).resolvingSymlinksInPath().path.hasPrefix(setPrefix)
        }
        var collected: [GCReport.Collected] = []
        for udid in Set(mine.map(\.udid)).sorted() {
            guard !(await reapOrphans(udid, deadline: deadline)).isEmpty else { continue }
            let limit = deadline.sooner(of: .seconds(3))
            while !limit.expired, !processes.carrying(udid).isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let record = records.first { $0.udid == udid }
            collected.append(GCReport.Collected(
                udid: udid, name: record?.name ?? ledger.tombstone(udid)?.name, reason: .orphanProcesses, policy: record == nil ? .delete : .keep,
                freedBytes: 0, leftovers: processes.carrying(udid).map(\.summary)))
        }
        return collected
    }

    private func isIdle(_ record: SimRecord) -> Bool {
        record.phase == .leased && Date() > record.lastUsedAt.addingTimeInterval(TimeInterval(record.idleSeconds)) && !hosts.isRunning(udid: record.udid)
    }

    private func collect(_ record: SimRecord, reason: GCReport.Reason, deadline: Deadline) async -> GCReport.Collected {
        await hosts.stop(udid: record.udid, deadline: deadline)
        let outcome = await erase(record, deadline: deadline)
        return GCReport.Collected(udid: record.udid, name: record.name.isEmpty ? nil : record.name, reason: reason, policy: .delete,
                                  freedBytes: outcome.freedBytes, leftovers: outcome.leftovers)
    }

    private func retire(_ record: SimRecord, deadline: Deadline) async throws -> GCReport.Collected {
        let result = try await down(record.udid, policy: nil, deadline: deadline)
        return GCReport.Collected(udid: record.udid, name: record.name, reason: .idle, policy: result.policy, freedBytes: result.freedBytes,
                                  leftovers: result.leftovers)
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
        guard ledger.record(tombstone.udid) == nil else { return nil }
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
