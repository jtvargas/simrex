import Foundation
import SimRexCore

struct Acquisition: Sendable {
    let request: UpRequest

    init(_ input: UpRequest) throws {
        var request = input
        request.name = input.name.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        if let project = input.project {
            guard project.hasPrefix("/") else {
                throw ToolFailure("invalid", "project must be an absolute path", hint: "pass the full path of the project folder")
            }
            request.project = Self.canonical(project)
        }
        self.request = request
    }

    private static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL.path
    }

    func matches(_ record: SimRecord) -> Bool {
        guard record.phase != .spare else { return false }
        if let name = request.name {
            if UUID(uuidString: name) != nil { return record.udid.caseInsensitiveCompare(name) == .orderedSame }
            return record.name == name
        }
        guard let project = request.project, let owner = record.project, owner.hasPrefix("/"),
              owner == project || Self.canonical(owner) == project else { return false }
        return DeviceCatalog.matches(record, device: request.device, os: request.os)
    }

    func existing(in records: [SimRecord]) throws -> SimRecord? {
        let candidates = records.filter(matches)
        guard let record = candidates.first else { return nil }
        guard candidates.count == 1 else {
            throw ToolFailure("ambiguous_sim", "more than one simulator matches this request",
                              hint: "pass a UDID as name: \(candidates.map(\.udid).joined(separator: ", "))")
        }
        guard record.phase != .deleting else { throw Ledger.conflict(record.udid) }
        guard DeviceCatalog.matches(record, device: request.device, os: request.os) else {
            throw ToolFailure("conflict", "'\(record.name)' is a \(record.deviceName) running \(record.osVersion), not the requested configuration",
                              hint: "use a different name to create a simulator, or omit device and os to resume this one")
        }
        return record
    }

    func lease(_ record: inout SimRecord, name: String, profile: ProfileSpec) {
        record.name = name
        record.project = request.project
        record.policy = request.policy ?? .ephemeral
        record.idleSeconds = Fleet.idleSeconds(request.idleMinutes) ?? Fleet.defaultIdleSeconds
        record.holder = request.holder
        record.profile = profile
        begin(&record)
    }

    func begin(_ record: inout SimRecord) {
        record.phase = .leased
        record.generation = UUID().uuidString
        record.transitionPID = getpid()
        record.lastUsedAt = Date()
    }

    func renew(_ snapshot: SimRecord, in ledger: Ledger, profile: ProfileSpec?) throws -> SimRecord {
        let renewed = try ledger.claim { records in
            guard var record = try existing(in: records), record.udid == snapshot.udid, record.phase == snapshot.phase,
                  record.generation == snapshot.generation, !record.transitioning else { return nil }
            record.policy = request.policy ?? record.policy
            record.idleSeconds = Fleet.idleSeconds(request.idleMinutes) ?? record.idleSeconds
            record.holder = request.holder ?? record.holder
            if let profile { record.profile = profile }
            begin(&record)
            return record
        }
        guard let renewed else { throw Ledger.conflict(snapshot.udid) }
        return renewed
    }

    func leaseSpare(in ledger: Ledger, name: String, target: DeviceTarget, profile: ProfileSpec) throws -> SimRecord? {
        try ledger.claim { records in
            guard try existing(in: records) == nil, !records.contains(where: { $0.phase != .spare && $0.name == name }),
                  var spare = records.first(where: {
                      $0.phase == .spare && $0.holder == nil && $0.deviceType == target.deviceType
                          && $0.runtime == target.runtime && $0.profile.name == profile.name
                  }) else { return nil }
            lease(&spare, name: name, profile: profile)
            return spare
        }
    }
}
