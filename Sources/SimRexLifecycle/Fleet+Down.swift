import Foundation
import SimRexCore

extension Fleet {
    public func down(_ handle: String, policy: DownPolicy?, generation: String? = nil, deadline: Deadline) async throws -> DownResult {
        let handle = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        let udid = handle.uppercased()
        if generation != nil, UUID(uuidString: udid) == nil {
            throw ToolFailure("invalid", "a generation requires the simulator's UDID", hint: "pass both sim and generation from the same sim_up result")
        }
        guard let (record, origin) = try await known(handle, guarded: generation != nil, deadline: deadline) else {
            let tombstone = UUID(uuidString: udid) == nil ? nil : ledger.tombstone(udid)
            return DownResult(policy: policy ?? .delete, freedBytes: 0, leftovers: tombstone?.leftovers ?? [], already: true)
        }
        if let generation, record.udid != udid || generation != record.generation {
            throw Ledger.conflict(record.udid)
        }
        let chosen = record.phase == .deleting ? .delete : policy ?? (record.policy == .ephemeral ? .delete : .keep)
        if origin == .damaged && chosen != .delete {
            throw ToolFailure("invalid", Self.damagedRecordProblem(record.udid))
        }
        guard let claim = try ledger.claimRetirement(record, policy: chosen, origin: origin) else {
            if chosen == .delete, let tombstone = try await rivalDeletion(of: record, deadline: deadline) {
                return DownResult(policy: .delete, freedBytes: 0, leftovers: tombstone.leftovers, already: true)
            }
            throw Ledger.conflict(record.udid)
        }
        return try await retire(claim, previousPhase: record.phase, deadline: deadline)
    }

    private func known(_ handle: String, guarded: Bool, deadline: Deadline) async throws -> (SimRecord, Ledger.Origin)? {
        let udid = handle.uppercased()
        if guarded {
            if let listed = ledger.record(udid) { return (listed, .tracked) }
            if PathProbe.exists(home.record(udid).path) { throw Ledger.conflict(udid) }
            return nil
        }
        if let listed = try lookup(handle) { return (listed, .tracked) }
        guard UUID(uuidString: udid) != nil else { return nil }
        let device = try? await simctl.device(udid, deadline: deadline)
        let damaged = PathProbe.exists(home.record(udid).path)
        guard device != nil || damaged else { return nil }
        let record = SimRecord(udid: udid, name: device?.name ?? udid, deviceType: device?.deviceType ?? "", runtime: device?.runtime ?? "",
                               setPath: home.deviceSet.path, phase: .kept, policy: .keep, profile: .stock, idleSeconds: 0,
                               paths: layout.hostFolders(udid) + ledger.salvagedPaths(udid))
        return (record, damaged ? .damaged : .unrecorded)
    }

    func retire(_ claim: SimRecord, previousPhase: SimPhase, deadline: Deadline) async throws -> DownResult {
        if claim.phase == .deleting {
            let result = try await eraseClaimed(claim, deadline: deadline)
            return DownResult(policy: .delete, freedBytes: result.freedBytes, leftovers: result.leftovers, already: false)
        }
        await hosts.stop(udid: claim.udid, deadline: deadline)
        await recordHeldSockets(claim.udid, deadline: deadline)
        do {
            let wasRunning = try await simctl.shutdown(claim.udid, deadline: deadline)
            await reapOrphans(claim.udid, deadline: deadline)
            try ledger.finishTransition(claim)
            return DownResult(policy: .keep, freedBytes: 0, leftovers: [], already: !wasRunning && previousPhase == .kept)
        } catch {
            _ = try? ledger.finishTransition(claim, restoring: previousPhase)
            throw retryable(error, hint: "call sim_down again, or sim_down with policy delete to remove it")
        }
    }

    func eraseClaimed(_ claim: SimRecord, deadline: Deadline) async throws -> Tombstone {
        let udid = claim.udid
        await hosts.stop(udid: udid, deadline: deadline)
        await recordHeldSockets(udid, deadline: deadline)
        guard let doomed = ledger.record(udid), doomed.phase == .deleting, doomed.holder == claim.holder,
              doomed.generation == claim.generation else { throw Ledger.conflict(udid) }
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
        let tombstone = Tombstone(udid: udid, name: doomed.name, freedBytes: max(0, freed), leftovers: leftovers)
        do {
            try ledger.finishDeletion(claim, tombstone: tombstone)
        } catch {
            _ = try? ledger.update(udid) { if $0.phase == .deleting && $0.holder == claim.holder { $0.holder = nil } }
            throw error
        }
        return tombstone
    }

    @discardableResult
    func reapOrphans(_ udid: String, deadline: Deadline, when eligible: () -> Bool = { true }) async -> [SimProcess] {
        let orphans = processes.carrying(udid)
        guard !orphans.isEmpty else { return [] }
        let alive: Bool
        do {
            alive = try await simctl.launchdPid(udid, deadline: deadline.sooner(of: .seconds(10))) != nil
        } catch {
            return []
        }
        guard !alive else { return [] }
        return (try? ledger.locked { () -> [SimProcess] in
            guard eligible() else { return [] }
            for orphan in orphans { kill(orphan.pid, SIGKILL) }
            return orphans
        }) ?? []
    }

    private func rivalDeletion(of snapshot: SimRecord, deadline: Deadline) async throws -> Tombstone? {
        let limit = deadline.sooner(of: Self.rivalErasePatience)
        while let current = ledger.record(snapshot.udid) {
            guard current.phase == .deleting, current.generation == snapshot.generation,
                  ProcessClaim.deleting.isHeld(current.holder), !limit.expired else { return nil }
            try await Task.sleep(for: Self.rivalErasePoll)
        }
        return ledger.tombstone(snapshot.udid)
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
