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
                return try await self.down(params.sim, policy: params.policy, generation: params.generation, deadline: call.deadline).json
            },
        ]
    }

    private func listing(includeSpares: Bool, freshSizes: Bool, deadline: Deadline) async throws -> JSONValue {
        let (records, damaged) = try ledger.snapshot(includeSpares: includeSpares)
        let cache = SizeCache(home: home)
        let sizes: SizeCache.Snapshot?
        var states: [String: DeviceFile.State] = [:]
        if freshSizes, !records.isEmpty {
            let wanted = Set(records.map(\.udid))
            var bytes: [String: Int64] = [:]
            for device in try await simctl.devices(deadline: deadline) where wanted.contains(device.udid) {
                states[device.udid] = device.isBooted ? .booted : .shutdown
                bytes[device.udid] = device.dataBytes > 0 ? device.dataBytes : await sweeper.deviceBytes(device.udid)
            }
            sizes = cache.store(bytes)
        } else {
            sizes = records.isEmpty ? nil : cache.load()
        }
        let stamp = ISO8601DateFormatter()
        var listing: JSONValue = ["sims": .array(records.map { record -> JSONValue in
            let state = freshSizes ? states[record.udid] ?? .missing : DeviceFile(folder: home.deviceFolder(record.udid)).state
            let bytes = sizes?.bytes[record.udid]
            return [
                "sim": .string(record.udid), "name": .string(record.name), "device": .string(record.deviceName), "os": .string(record.osVersion),
                "state": .string(Self.state(of: record, device: state)), "phase": .string(record.phase.rawValue),
                "policy": .string(record.policy.rawValue), "idle_minutes": JSONValue(record.idleSeconds / 60),
                "project": JSONValue(record.project),
                "last_used": .string(stamp.string(from: record.lastUsedAt)), "size_bytes": bytes.map { JSONValue($0) } ?? .null,
            ]
        })]
        if !damaged.isEmpty { listing["problems"] = JSONValue(damaged.map(Self.damagedRecordProblem)) }
        return listing
    }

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
            "acquired": .bool(result.acquired), "generation": JSONValue(record.generation), "project": JSONValue(record.project),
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
        let generation: String?
    }
}
