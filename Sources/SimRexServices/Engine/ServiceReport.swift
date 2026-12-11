import Foundation
import SimRexCore

enum ServiceDetail: String, Sendable, CaseIterable {
    case categories
    case features
    case daemons
}

enum ServiceRung: String, Sendable {
    case store
    case live
    case stock
    case degraded
}

struct ServiceReport: Sendable {
    static func memoryNote(cacheUnshared: Bool) -> String {
        let note = "memory_mb is roughly what a row costs while it is on; rows share daemons, so the numbers do not add up"
        return cacheUnshared ? note + "; the dyld shared cache is not shared with this simulator, so here a row costs two to six times its number" : note
    }

    static let costNote = "This Mac does not share the system cache with simulators, so a row costs 2 to 6 times its number here."

    let catalog: ServiceCatalog
    let exceptions: Set<String>

    var slimmable: Set<String> { catalog.slimmable.subtracting(exceptions) }

    func disabledCount(_ snapshot: ServiceSnapshot) -> Int {
        snapshot.disabled.intersection(catalog.managed).count
    }

    func header(profile: ProfileSpec, edited: Bool, rung: ServiceRung, missing: [String], snapshot: ServiceSnapshot) -> JSONValue {
        var header: JSONValue = [
            "profile": JSONValue(profile.name ?? ProfileEditor.customName), "profile_edited": JSONValue(edited), "rung": JSONValue(rung.rawValue),
            "disabled": JSONValue(disabledCount(snapshot)), "managed": JSONValue(slimmable.count),
        ]
        if !missing.isEmpty { header["missing"] = JSONValue(missing) }
        return header
    }

    func rows(_ detail: ServiceDetail, _ snapshot: ServiceSnapshot) -> JSONValue {
        switch detail {
        case .categories: .array(catalog.categories.map { category($0, snapshot) })
        case .features: .array(catalog.features.map { feature($0, snapshot) })
        case .daemons: .array(daemons(snapshot))
        }
    }

    func checks(_ features: [ServiceCatalog.Feature], _ snapshot: ServiceSnapshot) -> (ok: Bool, rows: JSONValue) {
        let checks = catalog.doctor(features, disabled: snapshot.disabled, dormant: snapshot.dormant)
        let rows = checks.map { check -> JSONValue in
            var row: JSONValue = [
                "id": JSONValue(check.feature.id), "name": JSONValue(check.feature.name), "ok": JSONValue(check.ok), "disabled": JSONValue(check.disabled),
            ]
            if !check.dormant.isEmpty { row["not_loaded"] = JSONValue(check.dormant) }
            if !check.ok { row["categories"] = JSONValue(owners(of: check.disabled + check.dormant)) }
            return row
        }
        return (checks.allSatisfy(\.ok), .array(rows))
    }

    private func owners(of labels: [String]) -> [String] {
        let owning = Set(labels.flatMap(catalog.categories(containing:)))
        return catalog.categories.map(\.id).filter(owning.contains)
    }

    private func state(of labels: [String], _ snapshot: ServiceSnapshot) -> (state: String, off: [String], dormant: [String]) {
        let relevant = labels.filter { !exceptions.contains($0) }
        let off = relevant.filter(snapshot.isOff)
        let dormant = relevant.filter(snapshot.isDormant)
        let state = off.isEmpty ? (dormant.isEmpty ? "on" : "partial") : (off.count == relevant.count ? "off" : "partial")
        return (state, off, dormant)
    }

    private func category(_ category: ServiceCatalog.Category, _ snapshot: ServiceSnapshot) -> JSONValue {
        let (state, off, dormant) = state(of: category.labels, snapshot)
        var row: JSONValue = [
            "id": JSONValue(category.id), "name": JSONValue(category.name), "state": JSONValue(state),
            "disabled": JSONValue(off.count), "total": JSONValue(category.labels.count),
            "memory_mb": JSONValue(category.approxMemoryMB), "downside": JSONValue(category.downside),
        ]
        if !dormant.isEmpty { row["not_loaded"] = JSONValue(dormant.count) }
        return row
    }

    private func feature(_ feature: ServiceCatalog.Feature, _ snapshot: ServiceSnapshot) -> JSONValue {
        let (state, off, dormant) = state(of: feature.labels, snapshot)
        let owners = catalog.categories.filter { !Set($0.labels).isDisjoint(with: feature.labels) }
        var row: JSONValue = [
            "id": JSONValue(feature.id), "name": JSONValue(feature.name), "state": JSONValue(state),
            "disabled": JSONValue(off), "total": JSONValue(feature.labels.count),
            "categories": JSONValue(owners.map(\.id)),
            "downside": JSONValue(state == "on" ? "\(feature.name) stops working when off" : "\(feature.name) does not work; call services_require [\"\(feature.id)\"]"),
        ]
        if !dormant.isEmpty { row["not_loaded"] = JSONValue(dormant) }
        return row
    }

    private func daemons(_ snapshot: ServiceSnapshot) -> [JSONValue] {
        catalog.managed.sorted().map { label in
            var row: JSONValue = [
                "label": JSONValue(label), "state": JSONValue(snapshot.isOff(label) ? "off" : "on"),
                "loaded": JSONValue(snapshot.isLoaded(label)), "categories": JSONValue(catalog.categories(containing: label)),
            ]
            if let pid = snapshot.jobs.pids[label] { row["pid"] = JSONValue(Int(pid)) }
            if let description = catalog.descriptions[label] { row["description"] = JSONValue(description) }
            if let reason = catalog.alwaysEnabled[label] { row["always_on"] = JSONValue(reason) }
            else if exceptions.contains(label) { row["always_on"] = "kept on for this platform" }
            return row
        }
    }
}
