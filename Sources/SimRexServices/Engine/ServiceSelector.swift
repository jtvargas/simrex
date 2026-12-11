import Foundation
import SimRexCore

struct ServiceSelection: Sendable, Equatable {
    var categories: [String] = []
    var featureLabels: [String] = []
    var namedLabels: [String] = []

    var labels: [String] { featureLabels + namedLabels }
    var isEmpty: Bool { categories.isEmpty && featureLabels.isEmpty && namedLabels.isEmpty }
}

struct ServiceSelector: Sendable {
    static let categoryPrefix = "category:"
    static let featurePrefix = "feature:"

    let catalog: ServiceCatalog

    func toggles(ids: [String], labels: [String]) throws -> ServiceSelection {
        var selection = ServiceSelection()
        for id in clean(ids) {
            switch try target(id, preferFeature: false) {
            case .category(let category): selection.categories.append(category.id)
            case .feature(let feature): selection.featureLabels += feature.labels
            case .label(let label): selection.namedLabels.append(label)
            }
        }
        for label in clean(labels) {
            guard catalog.managed.contains(label) else { throw unknown(label) }
            selection.namedLabels.append(label)
        }
        return selection
    }

    func features(ids: [String]) throws -> (features: [ServiceCatalog.Feature], categories: [String]) {
        var features: [ServiceCatalog.Feature] = []
        var categories: [String] = []
        for id in clean(ids) {
            switch try target(id, preferFeature: true) {
            case .feature(let feature): features.append(feature)
            case .category(let category):
                categories.append(category.id)
                let scoped = catalog.feature(category.id) == nil ? category.id : Self.categoryPrefix + category.id
                features.append(ServiceCatalog.Feature(id: scoped, name: category.name, labels: category.labels))
            case .label(let label): features.append(ServiceCatalog.Feature(id: label, name: catalog.descriptions[label] ?? label, labels: [label]))
            }
        }
        return (features, categories)
    }

    private enum Target {
        case category(ServiceCatalog.Category)
        case feature(ServiceCatalog.Feature)
        case label(String)
    }

    private func target(_ id: String, preferFeature: Bool) throws -> Target {
        if id.hasPrefix(Self.categoryPrefix) {
            guard let category = catalog.category(String(id.dropFirst(Self.categoryPrefix.count))) else { throw unknown(id) }
            return .category(category)
        }
        if id.hasPrefix(Self.featurePrefix) {
            guard let feature = catalog.feature(String(id.dropFirst(Self.featurePrefix.count))) else { throw unknown(id) }
            return .feature(feature)
        }
        let category = catalog.category(id), feature = catalog.feature(id)
        if let feature {
            if !preferFeature, let category {
                throw ToolFailure("ambiguous_service", "'\(id)' names both a feature and a category",
                                  hint: "use feature:\(id) for \(feature.name) (\(feature.labels.count) services) or category:\(id) for \(category.name) (\(category.labels.count) services)")
            }
            return .feature(feature)
        }
        if let category { return .category(category) }
        if catalog.managed.contains(id) { return .label(id) }
        throw unknown(id)
    }

    private func clean(_ ids: [String]) -> [String] {
        var seen: Set<String> = []
        return ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func unknown(_ id: String) -> ToolFailure {
        ToolFailure("unknown_service", "'\(id)' is not a feature, a category or a managed launchd label",
                    hint: "features: \(catalog.features.map(\.id).joined(separator: ", ")); categories: \(catalog.categories.map(\.id).joined(separator: ", ")); "
                        + "prefix with category: or feature: when an id is both; call services_status with detail daemons for labels")
    }
}
