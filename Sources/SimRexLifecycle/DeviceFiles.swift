import Foundation
import SimRexCore

struct DeviceFile: Sendable {
    enum State: Sendable, Equatable {
        case booted
        case shutdown
        case missing
    }

    private static let bootedCode = 3

    let folder: URL

    var state: State {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("device.plist")) else { return .missing }
        let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        return plist?["state"] as? Int == Self.bootedCode ? .booted : .shutdown
    }
}

struct SizeCache: Sendable {
    struct Snapshot: Codable, Sendable {
        var takenAt: Date
        var bytes: [String: Int64]
    }

    static let freshness: TimeInterval = 300

    let home: Home

    private var file: URL { home.cache.appendingPathComponent("sizes.json") }

    func load() -> Snapshot? {
        try? AtomicFile.read(json: Snapshot.self, from: file)
    }

    func store(_ bytes: [String: Int64]) -> Snapshot {
        let snapshot = Snapshot(takenAt: Date(), bytes: bytes)
        try? AtomicFile.write(json: snapshot, to: file)
        return snapshot
    }

    func covers(_ udids: [String], in snapshot: Snapshot?) -> Bool {
        guard let snapshot, Date().timeIntervalSince(snapshot.takenAt) <= Self.freshness else { return udids.isEmpty }
        return udids.allSatisfy { snapshot.bytes[$0] != nil }
    }
}
