import Foundation
import SimRexCore

public struct ServiceCatalog: Sendable {
    public struct AlwaysEnabled: Sendable, Decodable, Equatable {
        public let label: String
        public let reason: String
    }

    public struct Category: Sendable, Decodable, Equatable, Identifiable {
        public let id: String
        public let name: String
        public let description: String
        public let downside: String
        public let approxMemoryMB: Int
        public let labels: [String]
        public let alwaysEnabled: [AlwaysEnabled]
    }

    public struct Feature: Sendable, Decodable, Equatable, Identifiable {
        public let id: String
        public let name: String
        public let labels: [String]
    }

    public struct PlatformException: Sendable, Decodable, Equatable {
        public let platform: String
        public let label: String
        public let reason: String
    }

    public struct Attribution: Sendable, Decodable, Equatable {
        public let project: String
        public let url: String
        public let commit: String
        public let license: String
        public let copyright: String
        public let licenseText: String
    }

    public let categories: [Category]
    public let features: [Feature]
    public let descriptions: [String: String]
    public let forbidden: Set<String>
    public let platformExceptions: [PlatformException]
    public let alwaysEnabled: [String: String]
    public let attribution: Attribution
    public let slimmable: Set<String>
    public let managed: Set<String>
    let persistenceMinimums: [String: String]

    public static func load() throws -> ServiceCatalog {
        try shared.get()
    }

    private static let shared = Result<ServiceCatalog, any Error> {
        try ServiceCatalog(data: Data(CatalogData.json.utf8))
    }

    init(data: Data) throws {
        let document: Document
        do { document = try JSONDecoder().decode(Document.self, from: data) } catch {
            throw SimRexError.invalid("services catalogue cannot be decoded: \(error)")
        }
        categories = document.categories
        features = document.features
        descriptions = document.serviceDescriptions
        forbidden = Set(document.forbiddenLabels)
        platformExceptions = document.platformExceptions
        attribution = document.source
        persistenceMinimums = document.persistentOverridesMinimumVersion
        let always = document.categories.flatMap(\.alwaysEnabled)
        alwaysEnabled = Dictionary(always.map { ($0.label, $0.reason) }, uniquingKeysWith: { first, _ in first })
        slimmable = Set(document.categories.flatMap(\.labels))
        managed = slimmable.union(alwaysEnabled.keys)
        let wedging = managed.intersection(forbidden).sorted()
        guard wedging.isEmpty else {
            throw SimRexError.invalid("services catalogue manages forbidden labels that wedge a simulator: \(wedging.joined(separator: ", "))")
        }
        let overlap = slimmable.intersection(alwaysEnabled.keys).sorted()
        guard overlap.isEmpty else {
            throw SimRexError.invalid("services catalogue lists always-enabled labels as slimmable: \(overlap.joined(separator: ", "))")
        }
        let strangers = Set(document.features.flatMap(\.labels)).subtracting(managed).sorted()
        guard strangers.isEmpty else {
            throw SimRexError.invalid("services catalogue features name unmanaged labels: \(strangers.joined(separator: ", "))")
        }
    }

    public func category(_ id: String) -> Category? {
        categories.first { $0.id == id }
    }

    public func feature(_ id: String) -> Feature? {
        features.first { $0.id == id }
    }

    public func resolve(ids: [String]) throws -> (categories: [String], labels: [String]) {
        var chosenCategories: Set<String> = []
        var chosenLabels: Set<String> = []
        for id in ids {
            if category(id) != nil { chosenCategories.insert(id) }
            else if managed.contains(id) { chosenLabels.insert(id) }
            else {
                throw ToolFailure("unknown_service", "'\(id)' is neither a category id nor a managed launchd label",
                                  hint: "categories: \(categories.map(\.id).joined(separator: ", ")); call services_status with detail daemons for labels")
            }
        }
        return (chosenCategories.sorted(), chosenLabels.sorted())
    }

    public func covered(categories ids: [String], labels: [String]) -> Set<String> {
        var result = Set(labels).intersection(managed)
        for id in ids {
            if let category = category(id) { result.formUnion(category.labels) }
        }
        return result
    }

    func categories(containing label: String) -> [String] {
        categories.filter { $0.labels.contains(label) || $0.alwaysEnabled.contains { $0.label == label } }.map(\.id)
    }

    func exceptions(for platform: SimPlatform?) -> Set<String> {
        guard let platform else { return [] }
        return Set(platformExceptions.filter { $0.platform == platform.rawValue }.map(\.label))
    }

    func enabledNeighbours(disabling ids: [String], individually named: Set<String>, disabled: Set<String>) -> Set<String> {
        let shared = covered(categories: ids, labels: []).subtracting(named)
        var kept: Set<String> = []
        for category in categories where !ids.contains(category.id) && disabled.isDisjoint(with: category.labels) {
            kept.formUnion(shared.intersection(category.labels))
        }
        return kept
    }

    func persistsOverrides(_ runtime: RuntimeIdentity) -> Bool {
        guard let platform = runtime.platform, let minimum = persistenceMinimums[platform.rawValue] else { return false }
        let floor = minimum.split(separator: ".").compactMap { Int($0) }
        guard floor.count >= 2, runtime.version.count >= 2 else { return false }
        return runtime.version[0] > floor[0] || (runtime.version[0] == floor[0] && runtime.version[1] >= floor[1])
    }

    private struct Document: Decodable {
        let source: Attribution
        let categories: [Category]
        let features: [Feature]
        let serviceDescriptions: [String: String]
        let forbiddenLabels: [String]
        let platformExceptions: [PlatformException]
        let persistentOverridesMinimumVersion: [String: String]
    }
}
