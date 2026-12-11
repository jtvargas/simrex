import Foundation
import SimRexCore

public struct UpRequest: Sendable, Equatable {
    public var name: String?
    public var device: String?
    public var os: String?
    public var profile: String?
    public var requires: [String]
    public var policy: Policy?
    public var idleMinutes: Int?
    public var project: String?
    public var holder: String?

    public init(name: String? = nil, device: String? = nil, os: String? = nil, profile: String? = nil, requires: [String] = [],
                policy: Policy? = nil, idleMinutes: Int? = nil, project: String? = nil, holder: String? = nil) {
        self.name = name
        self.device = device
        self.os = os
        self.profile = profile
        self.requires = requires
        self.policy = policy
        self.idleMinutes = idleMinutes
        self.project = project
        self.holder = holder
    }
}

public enum UpSource: String, Codable, Sendable {
    case existing
    case spare
    case cold
}

public struct UpResult: Sendable, Equatable {
    public var record: SimRecord
    public var bootMilliseconds: Int
    public var source: UpSource
    public var warning: String?
    public var adoptProfile: ProfileSpec?
    public var acquired: Bool { source != .existing }

    public init(record: SimRecord, bootMilliseconds: Int, source: UpSource, warning: String? = nil, adoptProfile: ProfileSpec? = nil) {
        self.record = record
        self.bootMilliseconds = bootMilliseconds
        self.source = source
        self.warning = warning
        self.adoptProfile = adoptProfile
    }
}

public enum UpPhase: String, Codable, Sendable {
    case resolving
    case leasing
    case creating
    case seeding
    case booting
    case recording
    case host

    public var words: String {
        switch self {
        case .resolving: "choosing the device"
        case .leasing: "taking the warm spare"
        case .creating: "creating the simulator"
        case .seeding: "applying the service profile"
        case .booting: "booting"
        case .recording: "recording what it wrote"
        case .host: "starting the host"
        }
    }
}

public struct UpProgress: Sendable, Equatable {
    public var phase: UpPhase
    public var detail: String?

    public init(_ phase: UpPhase, detail: String? = nil) {
        self.phase = phase
        self.detail = detail
    }
}

public enum DownPolicy: String, Codable, Sendable, CaseIterable {
    case delete
    case keep
}

public struct DownResult: Sendable, Equatable {
    public var policy: DownPolicy
    public var freedBytes: Int64
    public var leftovers: [String]
    public var already: Bool

    public init(policy: DownPolicy, freedBytes: Int64, leftovers: [String], already: Bool) {
        self.policy = policy
        self.freedBytes = freedBytes
        self.leftovers = leftovers
        self.already = already
    }

    public var json: JSONValue {
        ["policy": .string(policy.rawValue), "freed_bytes": JSONValue(freedBytes), "leftovers": JSONValue(leftovers), "already": .bool(already)]
    }
}

public struct GCReport: Sendable, Equatable {
    public enum Reason: String, Codable, Sendable {
        case deviceMissing = "device_missing"
        case interruptedDelete = "interrupted_delete"
        case abandonedSpare = "abandoned_spare"
        case excessSpare = "excess_spare"
        case unrecorded
        case ghost
        case idle
        case lateLeftover = "late_leftover"
        case orphanProcesses = "orphan_processes"
    }

    public struct Collected: Sendable, Equatable {
        public var udid: String
        public var name: String?
        public var reason: Reason
        public var policy: DownPolicy
        public var freedBytes: Int64
        public var leftovers: [String]
    }

    public enum ForeignKind: String, Codable, Sendable {
        case deviceStore = "device_store"
        case simulatorLogs = "simulator_logs"
        case launchdSockets = "launchd_sockets"
    }

    public struct ForeignOrphan: Sendable, Equatable {
        public var path: String
        public var kind: ForeignKind
        public var bytes: Int64
    }

    public var collected: [Collected] = []
    public var foreign: [ForeignOrphan] = []
    public var foreignDeleted = false
    public var problems: [String] = []

    public var freedBytes: Int64 {
        collected.reduce(0) { $0 + $1.freedBytes } + (foreignDeleted ? foreign.reduce(0) { $0 + $1.bytes } : 0)
    }

    public var leftovers: [String] { collected.flatMap(\.leftovers) }
    public var already: Bool { collected.isEmpty && (foreign.isEmpty || !foreignDeleted) }

    public var json: JSONValue {
        let kinds = Dictionary(grouping: foreign, by: \.kind)
        let hint: JSONValue = foreign.isEmpty || foreignDeleted
            ? .null
            : "these belong to simulators SimRex did not create and that are in neither the default device set nor a running simulator; run gc with include_foreign to delete them"
        return [
            "collected": .array(collected.map {
                ["sim": .string($0.udid), "name": JSONValue($0.name), "reason": .string($0.reason.rawValue), "policy": .string($0.policy.rawValue),
                 "freed_bytes": JSONValue($0.freedBytes), "leftovers": JSONValue($0.leftovers)]
            }),
            "foreign": [
                "deleted": .bool(foreignDeleted),
                "count": JSONValue(foreign.count),
                "bytes": JSONValue(foreign.reduce(0) { $0 + $1.bytes }),
                "by_kind": .object(Dictionary(uniqueKeysWithValues: kinds.map { ($0.key.rawValue, JSONValue($0.value.count)) })),
                "paths": JSONValue(foreign.map(\.path)),
                "hint": hint,
            ],
            "freed_bytes": JSONValue(freedBytes),
            "leftovers": JSONValue(leftovers),
            "problems": JSONValue(problems),
            "already": .bool(already),
        ]
    }
}

public struct SnapshotResult: Sendable, Equatable {
    public var udid: String
    public var name: String
    public var path: String
    public var bytes: Int64
    public var shutDown: Bool
    public var skipped: [String]

    public var json: JSONValue {
        var notes: [String] = []
        if shutDown { notes.append("the simulator was running and has been shut down; call sim_up with its name to boot it again") }
        if !skipped.isEmpty { notes.append("\(skipped.count) files macOS keeps private to a system daemon could not be read and are not in the copy") }
        return ["sim": .string(udid), "snapshot": .string(name), "path": .string(path), "size_bytes": JSONValue(bytes), "shut_down": .bool(shutDown),
                "skipped": JSONValue(skipped.count), "notes": JSONValue(notes)]
    }
}
