import Foundation
import SimRexCore

struct ProfileEditor: Sendable {
    let catalog: ServiceCatalog

    static let customName = "custom"

    func enabling(_ profile: ProfileSpec, categories: [String], labels: [String]) -> ProfileSpec {
        guard !profile.isStock else { return profile }
        var edited = profile
        for id in categories where !edited.except.contains(id) { edited.except.append(id) }
        let covered = catalog.covered(categories: edited.except, labels: [])
        for label in labels where catalog.slimmable.contains(label) && !covered.contains(label) && !edited.keep.contains(label) {
            edited.keep.append(label)
        }
        return edited
    }

    func disabling(_ profile: ProfileSpec, categories: [String], named: [String], stopped: Set<String>) throws -> ProfileSpec {
        var edited = profile.isStock
            ? ProfileSpec(name: Self.customName, description: profile.description, except: [], keep: catalog.slimmable.sorted())
            : profile
        edited.except.removeAll(where: categories.contains)
        for label in named {
            if let holder = edited.except.first(where: { catalog.category($0)?.labels.contains(label) == true }) {
                throw ToolFailure("conflict", "the saved profile keeps category '\(holder)' on, and it covers \(label)",
                                  hint: "call services_disable with \"category:\(holder)\" instead, or repeat without persist")
            }
        }
        edited.keep.removeAll { stopped.contains($0) || named.contains($0) }
        return edited
    }
}
