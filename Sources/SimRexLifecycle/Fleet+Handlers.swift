import Foundation
import SimRexCore

extension Fleet {
    public nonisolated func handlers() -> [String: ToolHandler] {
        [
            "sim_list": { call in
                let params: ListParams = try call.decode()
                return try await self.listing(includeSpares: params.spares ?? false, freshSizes: params.sizes ?? false, deadline: call.deadline)
            },
            "sim_up": { call in
                let params: UpParams = try call.decode()
                let request = UpRequest(name: params.name, device: params.device, os: params.os, profile: params.profile, requires: params.requires ?? [],
                                        policy: params.policy, idleMinutes: params.idleMinutes, project: params.project, holder: call.client.name)
                return Self.describe(try await self.up(request, deadline: call.deadline))
            },
            "sim_down": { call in
                let params: DownParams = try call.decode()
                return try await self.down(params.sim, policy: params.policy, deadline: call.deadline).json
            },
        ]
    }

    private func listing(includeSpares: Bool, freshSizes: Bool, deadline: Deadline) async throws -> JSONValue {
        let records = try await list(includeSpares: includeSpares)
        var states = Dictionary(records.map { ($0.udid, DeviceFile(folder: home.deviceFolder($0.udid)).state) }, uniquingKeysWith: { first, _ in first })
        let adrift = records.filter { $0.phase == .leased && states[$0.udid] == .booted && !hosts.isRunning(udid: $0.udid) }
        let cache = SizeCache(home: home)
        var sizes = cache.load()
        if freshSizes || !adrift.isEmpty || !cache.covers(records.filter { states[$0.udid] != .missing }.map(\.udid), in: sizes) {
            let devices = try await simctl.devices(deadline: deadline)
            var bytes: [String: Int64] = [:]
            for record in records { states[record.udid] = .missing }
            for device in devices {
                states[device.udid] = device.isBooted ? .booted : .shutdown
                bytes[device.udid] = device.dataBytes > 0 ? device.dataBytes : await sweeper.deviceBytes(device.udid)
            }
            sizes = cache.store(bytes)
        }
        for record in adrift where states[record.udid] == .booted {
            await reviveHost(record.udid, deadline: deadline)
        }
        let stamp = ISO8601DateFormatter()
        var listing: JSONValue = ["sims": .array(records.map { record in
            [
                "sim": .string(record.udid), "name": .string(record.name), "device": .string(record.deviceName), "os": .string(record.osVersion),
                "state": .string(Self.state(of: record, device: states[record.udid] ?? .missing)), "phase": .string(record.phase.rawValue),
                "policy": .string(record.policy.rawValue), "idle_minutes": JSONValue(record.idleSeconds / 60),
                "last_used": .string(stamp.string(from: record.lastUsedAt)), "size_bytes": JSONValue(sizes?.bytes[record.udid] ?? 0),
            ]
        })]
        let damaged = ledger.unreadable()
        if !damaged.isEmpty { listing["problems"] = JSONValue(damaged.map(Self.damagedRecordProblem)) }
        return listing
    }

    private func reviveHost(_ udid: String, deadline: Deadline) async {
        let limit = deadline.sooner(of: Self.revivalPatience)
        guard (try? await simctl.bootstatus(udid, deadline: limit) { _ in }) != nil else { return }
        await recordHeldSockets(udid, deadline: limit)
        try? await hosts.ensureRunning(udid: udid, deadline: limit)
    }

    private static let revivalPatience = Duration.seconds(5)

    private static func state(of record: SimRecord, device: DeviceFile.State) -> String {
        if device == .missing { return "missing" }
        if record.phase == .spare { return record.holder == nil ? "spare" : "warming" }
        return device == .booted ? "booted" : "shutdown"
    }

    private static func describe(_ result: UpResult) -> JSONValue {
        let record = result.record
        var fields: JSONValue = [
            "sim": .string(record.udid), "name": .string(record.name), "device": .string(record.deviceName), "os": .string(record.osVersion),
            "state": "booted", "boot_ms": JSONValue(result.bootMilliseconds), "source": .string(result.source.rawValue),
            "policy": .string(record.policy.rawValue), "idle_minutes": JSONValue(record.idleSeconds / 60),
        ]
        if let warning = result.warning { fields["warning"] = .string(warning) }
        if let profile = result.adoptProfile {
            var adopted: JSONValue = ["except": JSONValue(profile.except), "keep": JSONValue(profile.keep)]
            if let name = profile.name { adopted["name"] = .string(name) }
            fields["adopt_profile"] = adopted
        }
        return fields
    }

    private struct ListParams: Decodable {
        let spares: Bool?
        let sizes: Bool?
    }

    private struct UpParams: Decodable {
        let name: String?
        let device: String?
        let os: String?
        let profile: String?
        let requires: [String]?
        let policy: Policy?
        let idleMinutes: Int?
        let project: String?

        private enum CodingKeys: String, CodingKey {
            case name, device, os, profile, requires, policy, project
            case idleMinutes = "idle_minutes"
        }
    }

    private struct DownParams: Decodable {
        let sim: String
        let policy: DownPolicy?

        private enum CodingKeys: String, CodingKey {
            case sim, policy
        }
    }
}
