import Foundation
import SimRexCore

struct Ledger: Sendable {
    let home: Home

    func all() throws -> [SimRecord] {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: home.ledger.path) else { return [] }
        return names.filter { $0.hasSuffix(".json") }.sorted()
            .compactMap { try? AtomicFile.read(json: SimRecord.self, from: home.ledger.appendingPathComponent($0)) }
            .sorted { $0.createdAt == $1.createdAt ? $0.udid < $1.udid : $0.createdAt < $1.createdAt }
    }

    func record(_ udid: String) -> SimRecord? {
        try? AtomicFile.read(json: SimRecord.self, from: home.record(udid))
    }

    func unreadable() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.ledger.path)) ?? []
        return names.filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.map { String($0.dropLast(5)) }.filter { record($0) == nil }.sorted()
    }

    func salvagedPaths(_ udid: String) -> [String] {
        (try? AtomicFile.read(json: Remnant.self, from: home.record(udid)))?.paths ?? []
    }

    private struct Remnant: Decodable {
        let paths: [String]
    }

    func insert(_ record: SimRecord, unless conflicts: (SimRecord) -> Bool = { _ in false }) throws -> SimRecord? {
        try locked {
            if let existing = try all().first(where: { $0.udid != record.udid && conflicts($0) }) { return existing }
            try AtomicFile.write(json: record, to: home.record(record.udid))
            return nil
        }
    }

    @discardableResult
    func update(_ udid: String, _ change: (inout SimRecord) -> Void) throws -> SimRecord? {
        try locked {
            guard var record = record(udid) else { return nil }
            let before = record
            change(&record)
            if record != before { try AtomicFile.write(json: record, to: home.record(udid)) }
            return record
        }
    }

    func claim(where matches: (SimRecord) -> Bool, _ change: (inout SimRecord) -> Void) throws -> SimRecord? {
        try locked {
            guard var record = try all().first(where: matches) else { return nil }
            change(&record)
            try AtomicFile.write(json: record, to: home.record(record.udid))
            return record
        }
    }

    func remove(_ udid: String) throws {
        try locked { try FileManager.default.removeIfPresent(home.record(udid).path) }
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

    private func locked<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: home.tombstones, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return try FileLock(home.lockFile).withLock(body)
    }
}
