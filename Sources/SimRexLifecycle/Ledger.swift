import Foundation
import SimRexCore

extension SimRecord {
    var transitioning: Bool { transitionPID.map(ProcessClaim.isAlive) ?? false }

    mutating func beginDeletion() {
        phase = .deleting
        holder = ProcessClaim.deleting.mark()
        transitionPID = nil
    }
}

struct Ledger: Sendable {
    let home: Home

    func all() throws -> [SimRecord] {
        try snapshot().records
    }

    func snapshot(includeSpares: Bool = true) throws -> (records: [SimRecord], damaged: [String]) {
        guard PathProbe.exists(home.ledger.path) else { return ([], []) }
        var records: [SimRecord] = []
        var damaged: [String] = []
        for name in try FileManager.default.contentsOfDirectory(atPath: home.ledger.path) where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let udid = String(name.dropLast(5))
            guard let saved = record(udid) else {
                damaged.append(udid)
                continue
            }
            if includeSpares || saved.phase != .spare { records.append(saved) }
        }
        records.sort { $0.createdAt == $1.createdAt ? $0.udid < $1.udid : $0.createdAt < $1.createdAt }
        damaged.sort()
        return (records, damaged)
    }

    func record(_ udid: String) -> SimRecord? {
        guard let saved = try? AtomicFile.read(json: SimRecord.self, from: home.record(udid)), saved.udid == udid else { return nil }
        return saved
    }

    func salvagedPaths(_ udid: String) -> [String] {
        (try? AtomicFile.read(json: Remnant.self, from: home.record(udid)))?.paths ?? []
    }

    private struct Remnant: Decodable {
        let paths: [String]
    }

    func insert(_ record: SimRecord, unless conflicts: (SimRecord) -> Bool = { _ in false }) throws -> SimRecord? {
        try locked {
            if let existing = try all().first(where: { $0.udid == record.udid || conflicts($0) }) { return existing }
            try AtomicFile.write(json: record, to: home.record(record.udid))
            return nil
        }
    }

    @discardableResult
    func update(_ udid: String, _ change: (inout SimRecord) throws -> Void) throws -> SimRecord? {
        try locked {
            guard var record = record(udid) else { return nil }
            let before = record
            try change(&record)
            if record != before { try AtomicFile.write(json: record, to: home.record(udid)) }
            return record
        }
    }

    func claim(_ choose: ([SimRecord]) throws -> SimRecord?) throws -> SimRecord? {
        try locked {
            guard let selected = try choose(all()) else { return nil }
            try AtomicFile.write(json: selected, to: home.record(selected.udid))
            return selected
        }
    }

    enum Origin { case tracked, unrecorded, damaged, warmer }

    func claimRetirement(_ snapshot: SimRecord, policy: DownPolicy, origin: Origin = .tracked,
                         when eligible: (SimRecord) -> Bool = { _ in true }) throws -> SimRecord? {
        try locked {
            var current: SimRecord
            switch origin {
            case .tracked, .warmer:
                guard let found = record(snapshot.udid), found.generation == snapshot.generation, found.phase == snapshot.phase,
                      found.holder == snapshot.holder, !found.transitioning else { return nil }
                if found.phase == .deleting && ProcessClaim.deleting.isHeld(found.holder) { return nil }
                if found.phase == .spare && ProcessClaim.warming.isHeld(found.holder) && origin != .warmer { return nil }
                current = found
            case .unrecorded:
                guard !PathProbe.exists(home.record(snapshot.udid).path) else { return nil }
                current = snapshot
            case .damaged:
                guard policy == .delete, record(snapshot.udid) == nil, PathProbe.exists(home.record(snapshot.udid).path) else { return nil }
                current = snapshot
            }
            guard eligible(current) else { return nil }
            if policy == .delete {
                current.beginDeletion()
            } else {
                current.phase = .kept
                current.transitionPID = getpid()
            }
            try AtomicFile.write(json: current, to: home.record(current.udid))
            return current
        }
    }

    @discardableResult
    func finishTransition(_ claim: SimRecord, restoring phase: SimPhase? = nil) throws -> SimRecord {
        let completed = try update(claim.udid) { current in
            guard current.transitionPID == getpid(), current.phase == claim.phase, current.generation == claim.generation else {
                throw Self.conflict(claim.udid)
            }
            current.transitionPID = nil
            if let phase { current.phase = phase }
            else if current.phase == .kept { current.generation = nil }
        }
        guard let completed else { throw Self.conflict(claim.udid) }
        return completed
    }

    func finishDeletion(_ claim: SimRecord, tombstone: Tombstone) throws {
        try locked {
            guard let current = record(claim.udid), current.udid == tombstone.udid, current.phase == .deleting,
                  current.holder == claim.holder, current.generation == claim.generation else { throw Self.conflict(claim.udid) }
            try AtomicFile.write(json: tombstone, to: home.tombstone(claim.udid))
            try FileManager.default.removeItem(at: home.record(claim.udid))
        }
    }

    static func conflict(_ udid: String) -> ToolFailure {
        ToolFailure("conflict", "the lease for \(udid) changed or another lifecycle operation is in progress",
                    hint: "call sim_list to check which simulator is current", retryable: true)
    }

    func entomb(_ tombstone: Tombstone) throws {
        try locked { try AtomicFile.write(json: tombstone, to: home.tombstone(tombstone.udid)) }
    }

    func tombstone(_ udid: String) -> Tombstone? {
        try? AtomicFile.read(json: Tombstone.self, from: home.tombstone(udid))
    }

    func tombstones() -> [Tombstone] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.tombstones.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.sorted()
            .compactMap { try? AtomicFile.read(json: Tombstone.self, from: home.tombstones.appendingPathComponent($0)) }
    }

    func locked<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: home.tombstones, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return try FileLock(home.lockFile).withLock(body)
    }
}
