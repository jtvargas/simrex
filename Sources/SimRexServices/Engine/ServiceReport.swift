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
    static let memoryNote: String = "memory_mb estimates each enabled row’s cost. Rows share daemons, so the estimates do not add up."

    static func addCacheDiagnostics(
        to result: inout JSONValue, sample: SharedCacheSample?, runtime: String,
        macOS: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) {
        guard let sample else {
            result["shared_cache_unshared"] = .null
            return
        }
        result["shared_cache_unshared"] = .bool(sample.suspected)
        result["shared_cache_dirty_bytes"] = JSONValue(sample.dirtyBytes)
        let dirty = "sharingd: \(dirtySize(sample.dirtyBytes)) dirty"
        let measurement = "\(dirty) __DATA_CONST."
        result["shared_cache_detail"] = .string(sample.suspected ? measurement + " Cache sharing may be reduced." : measurement)
        guard sample.suspected else { return }

        let identity = RuntimeIdentity(runtime)
        let recommendUpdate = macOS.majorVersion == 27 && macOS.minorVersion == 2
            && identity.platform == .iOS && identity.version.first == 27
        let hint = recommendUpdate ? "Update to macOS 27.3 or later." : "Compare with another runtime."
        result["shared_cache_hint"] = .string(hint)
        result["cost_note"] = .string("\(dirty). Possible reduced sharing. \(hint)")
    }

    private static func dirtySize(_ bytes: Int64) -> String {
        let kib: Int64 = 1024
        let mib = kib * kib
        if bytes < kib { return "\(bytes) B" }
        let unit = bytes < mib ? kib : mib
        let suffix = unit == kib ? "KiB" : "MiB"
        let rounded = Int64((Double(bytes) / Double(unit)).rounded())
        if unit == mib && rounded == 16 {
            if bytes > 16 * mib { return ">16 MiB" }
            if bytes < 16 * mib { return "<16 MiB" }
        }
        let prefix = bytes.isMultiple(of: unit) ? "" : "~"
        return "\(prefix)\(rounded) \(suffix)"
    }

    let catalog: ServiceCatalog
    let exceptions: Set<String>

    let slimmable: Set<String>
    var restartRequired: Set<String> = []

    init(catalog: ServiceCatalog, exceptions: Set<String>) {
        self.catalog = catalog
        self.exceptions = exceptions
        slimmable = catalog.slimmable.subtracting(exceptions)
    }

    struct Counts {
        var total = 0
        var disabled = 0
        var loaded = 0
        var running = 0
        var dormant = 0
        var restart = 0

        var state: String {
            if disabled == 0 && dormant == 0 { return "on" }
            return disabled == total ? "off" : "partial"
        }

        var fields: JSONValue {
            let enabled = total - disabled
            return [
                "counts": [
                    "total": JSONValue(total), "disabled": JSONValue(disabled), "enabled": JSONValue(enabled),
                    "not_loaded": JSONValue(enabled - loaded), "loaded": JSONValue(loaded), "running": JSONValue(running),
                    "restart_required": JSONValue(restart),
                ],
                "needs_reboot": JSONValue(restart > 0),
            ]
        }
    }

    func counts(_ labels: some Collection<String>, _ snapshot: ServiceSnapshot) -> Counts {
        var counts = Counts(total: labels.count)
        for label in labels {
            if snapshot.isOff(label) {
                counts.disabled += 1
            } else if snapshot.isLoaded(label) {
                counts.loaded += 1
                if snapshot.isRunning(label) { counts.running += 1 }
            } else if snapshot.isDormant(label) {
                counts.dormant += 1
                if restartRequired.contains(label) { counts.restart += 1 }
            }
        }
        return counts
    }

    func header(profile: ProfileSpec, edited: Bool, rung: ServiceRung, missing: [String], snapshot: ServiceSnapshot) -> JSONValue {
        let totals = counts(slimmable, snapshot)
        var header: JSONValue = [
            "profile": JSONValue(profile.name ?? ProfileEditor.customName), "profile_edited": JSONValue(edited), "rung": JSONValue(rung.rawValue),
            "disabled": JSONValue(totals.disabled), "managed": JSONValue(totals.total),
        ]
        if !missing.isEmpty { header["missing"] = JSONValue(missing) }
        return header.merging(totals.fields)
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
            return row.merging(counts(check.feature.labels, snapshot).fields)
        }
        return (checks.allSatisfy(\.ok), .array(rows))
    }

    private func owners(of labels: [String]) -> [String] {
        let owning = Set(labels.flatMap(catalog.categories(containing:)))
        return catalog.categories.map(\.id).filter(owning.contains)
    }

    private func category(_ category: ServiceCatalog.Category, _ snapshot: ServiceSnapshot) -> JSONValue {
        let totals = counts(category.labels, snapshot)
        var row: JSONValue = [
            "id": JSONValue(category.id), "name": JSONValue(category.name), "state": JSONValue(totals.state),
            "disabled": JSONValue(totals.disabled), "total": JSONValue(totals.total),
            "memory_mb": JSONValue(category.approxMemoryMB), "downside": JSONValue(category.downside),
        ]
        if totals.dormant > 0 { row["not_loaded"] = JSONValue(totals.dormant) }
        return row.merging(totals.fields)
    }

    private func feature(_ feature: ServiceCatalog.Feature, _ snapshot: ServiceSnapshot) -> JSONValue {
        let totals = counts(feature.labels, snapshot)
        var row: JSONValue = [
            "id": JSONValue(feature.id), "name": JSONValue(feature.name), "state": JSONValue(totals.state),
            "disabled": JSONValue(feature.labels.filter(snapshot.isOff)), "total": JSONValue(totals.total),
            "categories": JSONValue(owners(of: feature.labels)),
            "downside": JSONValue(totals.state == "on" ? "\(feature.name) stops working when off" : "\(feature.name) is not ready; call services_require [\"\(feature.id)\"]"),
        ]
        if totals.dormant > 0 { row["not_loaded"] = JSONValue(feature.labels.filter(snapshot.isDormant)) }
        return row.merging(totals.fields)
    }

    private func daemons(_ snapshot: ServiceSnapshot) -> [JSONValue] {
        catalog.managed.sorted().map { label in
            let off = snapshot.isOff(label), loaded = snapshot.isLoaded(label), running = snapshot.isRunning(label)
            let phase = off ? "disabled" : running ? "running" : loaded ? "loaded" : "enabled_not_loaded"
            var row: JSONValue = [
                "label": JSONValue(label), "state": JSONValue(off ? "off" : "on"), "phase": JSONValue(phase),
                "loaded": JSONValue(loaded), "running": JSONValue(running), "categories": JSONValue(catalog.categories(containing: label)),
                "needs_reboot": JSONValue(snapshot.isDormant(label) && restartRequired.contains(label)),
            ]
            if let pid = snapshot.jobs.pids[label] { row["pid"] = JSONValue(Int(pid)) }
            if let description = catalog.descriptions[label] { row["description"] = JSONValue(description) }
            if let reason = catalog.alwaysEnabled[label] { row["always_on"] = JSONValue(reason) }
            else if exceptions.contains(label) { row["always_on"] = "kept on for this platform" }
            return row
        }
    }
}
