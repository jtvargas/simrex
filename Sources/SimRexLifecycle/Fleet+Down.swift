import Foundation
import SimRexCore

struct Erasure: Sendable {
    let tombstone: Tombstone
    let byRival: Bool
}

extension Fleet {
    public func down(_ handle: String, policy: DownPolicy?, deadline: Deadline) async throws -> DownResult {
        guard let record = try await known(handle, deadline: deadline) else {
            let tombstone = ledger.tombstone(handle.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
            return DownResult(policy: policy ?? .delete, freedBytes: 0, leftovers: tombstone?.leftovers ?? [], already: true)
        }
        let chosen = record.phase == .deleting ? .delete : policy ?? (record.policy == .ephemeral ? .delete : .keep)
        await hosts.stop(udid: record.udid, deadline: deadline)
        switch chosen {
        case .delete:
            let outcome = await erasure(of: record, deadline: deadline)
            return DownResult(policy: .delete, freedBytes: outcome.byRival ? 0 : outcome.tombstone.freedBytes,
                              leftovers: outcome.tombstone.leftovers, already: outcome.byRival)
        case .keep:
            await recordHeldSockets(record.udid, deadline: deadline)
            let wasRunning: Bool
            do {
                wasRunning = try await simctl.shutdown(record.udid, deadline: deadline)
            } catch {
                throw retryable(error, hint: "call sim_down again, or sim_down with policy delete to remove it")
            }
            await reapOrphans(record.udid, deadline: deadline)
            try ledger.update(record.udid) { $0.phase = .kept }
            return DownResult(policy: .keep, freedBytes: 0, leftovers: [], already: !wasRunning && record.phase == .kept)
        }
    }

    private func known(_ handle: String, deadline: Deadline) async throws -> SimRecord? {
        if let listed = try lookup(handle) { return listed }
        let udid = handle.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard UUID(uuidString: udid) != nil else { return nil }
        let device = try? await simctl.device(udid, deadline: deadline)
        guard device != nil || PathProbe.exists(home.record(udid).path) else { return nil }
        return SimRecord(udid: udid, name: device?.name ?? udid, deviceType: device?.deviceType ?? "", runtime: device?.runtime ?? "",
                         setPath: home.deviceSet.path, phase: .kept, policy: .keep, profile: .stock, idleSeconds: 0,
                         paths: layout.hostFolders(udid) + ledger.salvagedPaths(udid))
    }

    func erase(_ record: SimRecord, deadline: Deadline) async -> Tombstone {
        await erasure(of: record, deadline: deadline).tombstone
    }

    func erasure(of record: SimRecord, deadline: Deadline) async -> Erasure {
        let udid = record.udid
        let held = await heldSockets(udid, deadline: deadline)
        let mark = ProcessClaim.deleting.mark()
        var marked = claimErase(udid, mark: mark, sockets: held, takingOver: false)
        if marked.rival {
            if await finishedByRival(udid, rival: ProcessClaim.deleting.owner(of: marked.record?.holder), deadline: deadline) {
                let written = ledger.tombstone(udid) ?? Tombstone(udid: udid, name: record.name, freedBytes: 0, leftovers: [])
                return Erasure(tombstone: written, byRival: true)
            }
            marked = claimErase(udid, mark: mark, sockets: held, takingOver: true)
        }
        var doomed = marked.record ?? record
        doomed.paths += held.filter { !doomed.paths.contains($0) }
        _ = try? await simctl.shutdown(udid, deadline: deadline.sooner(of: .seconds(60)))
        await reapOrphans(udid, deadline: deadline)
        var freed = await sweeper.deviceBytes(udid)
        _ = try? await simctl.delete(udid, deadline: deadline.sooner(of: .seconds(60)))
        _ = await sweeper.removeGhost(udid)
        freed += await sweeper.sweep(doomed)
        await sweeper.clearDeletionStaging(udid)
        let settle = deadline.sooner(of: Self.settlePatience)
        var leftovers = await audit.leftovers(udid: udid, recorded: doomed.paths, warmers: spareWarmers(), deadline: deadline)
        var pause = Self.firstSettlePause
        var confirmed = false
        while !confirmed {
            let wasClean = leftovers.isEmpty
            if !wasClean {
                guard !settle.expired else { break }
                await reapOrphans(udid, deadline: deadline)
                _ = await sweeper.removeGhost(udid)
                await sweeper.clearDeletionStaging(udid)
                freed += await sweeper.sweep(doomed)
                try? await Task.sleep(for: pause)
                pause = min(pause * 2, Self.longestSettlePause)
            }
            leftovers = await audit.leftovers(udid: udid, recorded: doomed.paths, warmers: spareWarmers(), deadline: deadline)
            confirmed = wasClean && leftovers.isEmpty
        }
        if leftovers.contains(home.deviceFolder(udid).path) {
            freed -= await sweeper.deviceBytes(udid)
        }
        let tombstone = Tombstone(udid: udid, name: record.name, freedBytes: max(0, freed), leftovers: leftovers)
        try? ledger.entomb(tombstone)
        return Erasure(tombstone: tombstone, byRival: false)
    }

    @discardableResult
    func reapOrphans(_ udid: String, deadline: Deadline) async -> [SimProcess] {
        let orphans = processes.carrying(udid)
        guard !orphans.isEmpty else { return [] }
        let alive: Bool
        do {
            alive = try await simctl.launchdPid(udid, deadline: deadline.sooner(of: .seconds(10))) != nil
        } catch {
            return []
        }
        guard !alive else { return [] }
        for orphan in orphans { kill(orphan.pid, SIGKILL) }
        return orphans
    }

    private func claimErase(_ udid: String, mark: String, sockets: [String], takingOver: Bool) -> (record: SimRecord?, rival: Bool) {
        var rival = false
        let entry = try? ledger.update(udid) { entry in
            if !takingOver, entry.phase == .deleting, ProcessClaim.deleting.isHeld(entry.holder) {
                rival = true
                return
            }
            entry.phase = .deleting
            entry.holder = mark
            entry.paths += sockets.filter { !entry.paths.contains($0) }
        }
        return (entry, rival)
    }

    private func finishedByRival(_ udid: String, rival: pid_t?, deadline: Deadline) async -> Bool {
        guard let rival else { return false }
        let limit = deadline.sooner(of: Self.rivalErasePatience)
        while ledger.record(udid) != nil || ledger.tombstone(udid) == nil {
            guard ProcessClaim.isAlive(rival), !limit.expired, (try? await Task.sleep(for: Self.rivalErasePoll)) != nil else { return false }
        }
        return true
    }

    private func spareWarmers() -> Set<Int32> {
        Set(((try? ledger.all()) ?? []).filter { $0.phase == .spare }.compactMap { ProcessClaim.warming.owner(of: $0.holder) })
    }

    static let settlePatience = Duration.seconds(12)
    static let firstSettlePause = Duration.milliseconds(100)
    static let longestSettlePause = Duration.seconds(1)
    static let rivalErasePatience = Duration.seconds(60)
    static let rivalErasePoll = Duration.milliseconds(100)
}
