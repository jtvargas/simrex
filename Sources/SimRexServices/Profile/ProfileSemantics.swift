import Foundation
import SimRexCore

extension ProfileSpec {
    func desired(_ catalog: ServiceCatalog) -> Set<String> {
        guard !isStock else { return [] }
        return catalog.slimmable.subtracting(catalog.covered(categories: except, labels: [])).subtracting(keep)
    }

    func desired(for platform: SimPlatform?, _ catalog: ServiceCatalog) -> Set<String> {
        desired(catalog).subtracting(catalog.exceptions(for: platform))
    }
}

struct ProfileDelta: Sendable, Equatable {
    let toDisable: [String]
    let toEnable: [String]

    init(current: Set<String>, desired: Set<String>, managed: Set<String>) {
        toDisable = desired.filter { managed.contains($0) && !current.contains($0) }.sorted()
        toEnable = current.filter { managed.contains($0) && !desired.contains($0) }.sorted()
    }

    var isEmpty: Bool { toDisable.isEmpty && toEnable.isEmpty }
}

struct ProfileVerification: Sendable, Equatable {
    let missing: [String]
    let extra: [String]

    var ok: Bool { missing.isEmpty && extra.isEmpty }
}

struct FeatureCheck: Sendable, Equatable {
    let feature: ServiceCatalog.Feature
    let disabled: [String]
    let dormant: [String]

    var ok: Bool { disabled.isEmpty && dormant.isEmpty }
}

extension ServiceCatalog {
    func verify(desired: Set<String>, disabled: Set<String>) -> ProfileVerification {
        ProfileVerification(missing: desired.subtracting(disabled).sorted(),
                            extra: disabled.intersection(managed).subtracting(desired).sorted())
    }

    func doctor(_ features: [Feature], disabled: Set<String>, dormant: Set<String>) -> [FeatureCheck] {
        features.map { feature in
            FeatureCheck(feature: feature, disabled: feature.labels.filter(disabled.contains), dormant: feature.labels.filter(dormant.contains))
        }
    }
}
