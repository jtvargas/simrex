import Foundation

public enum Policy: String, Codable, Sendable, CaseIterable {
    case ephemeral
    case keep
}

public enum SimPhase: String, Codable, Sendable {
    case spare
    case leased
    case kept
    case deleting
}

public struct ProfileSpec: Codable, Sendable, Equatable {
    public var name: String?
    public var description: String?
    public var except: [String]
    public var keep: [String]

    public init(name: String? = nil, description: String? = nil, except: [String] = [], keep: [String] = []) {
        self.name = name
        self.description = description
        self.except = except
        self.keep = keep
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        except = try container.decodeIfPresent([String].self, forKey: .except) ?? []
        keep = try container.decodeIfPresent([String].self, forKey: .keep) ?? []
    }

    public static let slim = ProfileSpec(name: "slim")
    public static let stockName = "stock"
    public var isStock: Bool { name == ProfileSpec.stockName }
    public static let stock = ProfileSpec(name: stockName)
}

public struct SimRecord: Codable, Sendable, Equatable, Identifiable {
    public var udid: String
    public var name: String
    public var deviceType: String
    public var runtime: String
    public var setPath: String
    public var phase: SimPhase
    public var policy: Policy
    public var profile: ProfileSpec
    public var idleSeconds: Int
    public var createdAt: Date
    public var lastUsedAt: Date
    public var holder: String?
    public var project: String?
    public var paths: [String]
    public var generation: String?
    package var transitionPID: Int32?

    public var id: String { udid }

    public init(udid: String, name: String, deviceType: String, runtime: String, setPath: String, phase: SimPhase, policy: Policy,
                profile: ProfileSpec, idleSeconds: Int, createdAt: Date = Date(), lastUsedAt: Date = Date(), holder: String? = nil,
                project: String? = nil, paths: [String] = []) {
        self.udid = udid
        self.name = name
        self.deviceType = deviceType
        self.runtime = runtime
        self.setPath = setPath
        self.phase = phase
        self.policy = policy
        self.profile = profile
        self.idleSeconds = idleSeconds
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.holder = holder
        self.project = project
        self.paths = paths
    }

    public var deviceName: String {
        deviceType.split(separator: ".").last.map { $0.replacingOccurrences(of: "-", with: " ") } ?? deviceType
    }

    public var osVersion: String {
        let tail = runtime.replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.", with: "")
        let parts = tail.split(separator: "-")
        let numbers = parts.dropFirst().prefix { $0.allSatisfy(\.isNumber) }
        return "\(parts.first ?? "") \(numbers.joined(separator: "."))"
    }
}

public struct Tombstone: Codable, Sendable, Equatable {
    public var udid: String
    public var name: String
    public var deletedAt: Date
    public var freedBytes: Int64
    public var leftovers: [String]

    public init(udid: String, name: String, deletedAt: Date = Date(), freedBytes: Int64, leftovers: [String]) {
        self.udid = udid
        self.name = name
        self.deletedAt = deletedAt
        self.freedBytes = freedBytes
        self.leftovers = leftovers
    }
}
