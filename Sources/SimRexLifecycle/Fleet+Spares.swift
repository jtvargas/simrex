import Foundation
import SimRexCore

extension Ledger {
    enum SparePlan {
        case done
        case evict(SimRecord)
        case warm(SimRecord)
        case create
    }

    private static func matches(_ spare: SimRecord, _ wanted: SimRecord) -> Bool {
        spare.deviceType == wanted.deviceType && spare.runtime == wanted.runtime && spare.profile.name == wanted.profile.name
    }

    func planSpare(like wanted: SimRecord?, limit: Int) throws -> SparePlan {
        var create = false
        let selected = try claim { records in
            let spares = records.filter { $0.phase == .spare }
            let match = wanted.flatMap { target in spares.first { Self.matches($0, target) } }
            let needsSlot = wanted != nil && match == nil && limit > 0
            if spares.count > limit || (needsSlot && spares.count == limit) {
                let free = spares.lazy.filter { $0.holder == nil || ProcessClaim.warming.isAbandoned($0.holder) }
                guard var victim = free.min(by: { $0.lastUsedAt < $1.lastUsedAt }) else { return nil }
                victim.beginDeletion()
                return victim
            }
            if var abandoned = match, ProcessClaim.warming.isAbandoned(abandoned.holder) {
                abandoned.holder = ProcessClaim.warming.mark()
                return abandoned
            }
            create = needsSlot
            return nil
        }
        guard let selected else { return create ? .create : .done }
        return selected.phase == .deleting ? .evict(selected) : .warm(selected)
    }

    func admitSpare(_ spare: SimRecord, limit: Int) throws -> Bool {
        try claim { records in
            let spares = records.lazy.filter { $0.phase == .spare }
            guard spares.count < limit, !spares.contains(where: { Self.matches($0, spare) }),
                  !records.contains(where: { $0.udid == spare.udid }) else { return nil }
            return spare
        } != nil
    }
}

extension Fleet {
    public func refillSpare(like record: SimRecord) async {
        let deadline = Deadline.after(.seconds(240))
        guard (try? home.prepare()) != nil, let spare = try? await spareToWarm(like: record, deadline: deadline) else { return }
        let udid = spare.udid
        do {
            try await services.seed(udid: udid, runtime: spare.runtime, profile: spare.profile, deadline: deadline)
            try await simctl.boot(udid, deadline: deadline)
            try await simctl.bootstatus(udid, deadline: deadline) { _ in }
            await recordSockets(udid, deadline: deadline)
            try await simctl.shutdown(udid, deadline: deadline)
            try ledger.update(udid) { current in
                guard current.phase == .spare, current.holder == spare.holder else { return }
                current.holder = nil
            }
        } catch {
            if let claim = try? ledger.claimRetirement(spare, policy: .delete, origin: .warmer) {
                _ = try? await eraseClaimed(claim, deadline: .after(.seconds(60)))
            }
        }
    }

    private func spareToWarm(like record: SimRecord, deadline: Deadline) async throws -> SimRecord? {
        while !deadline.expired, !Task.isCancelled {
            switch try ledger.planSpare(like: record, limit: spareLimit) {
            case .done: return nil
            case .warm(let spare): return spare
            case .evict(let victim): _ = try await eraseClaimed(victim, deadline: deadline)
            case .create: return try await createSpare(like: record, deadline: deadline)
            }
        }
        return nil
    }

    private func createSpare(like record: SimRecord, deadline: Deadline) async throws -> SimRecord? {
        let shortType = record.deviceType.split(separator: ".").last.map(String.init) ?? record.deviceType
        let name = "simrex-spare-\(shortType)-\(record.profile.name ?? "custom")"
        let udid = try await simctl.create(name: name, deviceType: record.deviceType, runtime: record.runtime, deadline: deadline)
        let spare = SimRecord(
            udid: udid, name: name, deviceType: record.deviceType, runtime: record.runtime, setPath: home.deviceSet.path, phase: .spare,
            policy: .ephemeral, profile: record.profile, idleSeconds: record.idleSeconds, holder: ProcessClaim.warming.mark(),
            paths: layout.hostFolders(udid))
        if (try? ledger.admitSpare(spare, limit: spareLimit)) == true { return spare }
        if ledger.record(udid) == nil { try await simctl.delete(udid, deadline: .after(.seconds(30))) }
        return nil
    }
}
