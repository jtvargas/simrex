import SimRexCore

enum ServicesFormat {
    static func summary(_ services: JSONValue) -> String {
        var parts = [(services["profile"].stringValue ?? "custom") + (services["profile_edited"].boolValue == true ? ", edited" : "")]
        if let disabled = services["disabled"].intValue, let managed = services["managed"].intValue { parts.append("\(disabled) of \(managed) off") }
        if let processes = services["processes"].intValue { parts.append("\(processes) processes") }
        if let bytes = services["bytes"].doubleValue { parts.append(Units.bytes(bytes)) }
        if let rung = services["rung"].stringValue, rung != "store" { parts.append("rung \(rung)") }
        return parts.joined(separator: " · ")
    }

    static func status(_ result: JSONValue, sim: String) -> String {
        let rows = result["rows"].arrayValue ?? []
        let table: String
        var next = Next.line("simrex services \(sim) require <feature>")
        switch result["detail"].stringValue {
        case "features":
            table = Table.render(rows.map { feature($0, sim: sim) }, rightAligned: [2, 3])
        case "daemons":
            table = Table.render(rows.map(daemon))
            next = Next.line("simrex services \(sim) on|off <label>")
        default:
            table = Table.render(rows.map(category), rightAligned: [2, 3, 4])
            next = Next.line("simrex services \(sim) on|off <id>, or --detail features")
        }
        var lines = [summary(result), table]
        if let missing = result["missing"].arrayValue, !missing.isEmpty { lines.append("not applied: \(missing.compactMap(\.stringValue).joined(separator: ", "))") }
        if let note = result["cost_note"].stringValue ?? result["memory_note"].stringValue { lines.append(note) }
        return (lines + [next]).joined(separator: "\n")
    }

    static func toggled(_ result: JSONValue, sim: String, turnedOn: Bool) -> String {
        let changed = result["changed"].arrayValue?.count ?? 0
        let state = turnedOn ? "on" : "off"
        var lines = [changed == 0 ? "nothing to change · already \(state)" : "turned \(Units.count(changed, "service")) \(state)"]
        if let waiting = result["not_started"].arrayValue?.compactMap(\.stringValue), !waiting.isEmpty {
            lines.append("enabled but not loaded until the next boot: \(waiting.joined(separator: ", "))")
        }
        if let shared = result["still_enabled"].arrayValue?.compactMap(\.stringValue), !shared.isEmpty {
            lines.append("left on because another enabled category uses them: \(shared.joined(separator: ", "))")
        }
        if result["persisted"].boolValue == true { lines.append("saved to the simulator's profile") }
        return (lines + [Next.line("simrex services \(sim) status")]).joined(separator: "\n")
    }

    static func required(_ result: JSONValue, sim: String) -> String {
        let features = result["features"].arrayValue ?? []
        guard !features.isEmpty else { return "nothing required" }
        var lines = [Table.render(features.map { feature in
            let started = feature["started"].arrayValue?.count ?? 0
            let failed = (feature["failed"].arrayValue ?? []).map { "\($0["label"].stringValue ?? "") (\($0["reason"].stringValue ?? ""))" }
            let outcome = feature["ok"].boolValue == true ? (started == 0 ? "already on" : "started \(Units.count(started, "service"))") : failed.joined(separator: ", ")
            return [feature["ok"].boolValue == true ? "ok" : "fail", feature["id"].stringValue ?? "", outcome]
        })]
        if result["persisted"].boolValue == true { lines.append("saved to the simulator's profile") }
        lines.append(result["hint"].stringValue.map { CommandHints.line($0, sim: sim) } ?? Next.line("simrex services \(sim) doctor"))
        return lines.joined(separator: "\n")
    }

    static func doctor(_ result: JSONValue, sim: String) -> String {
        let features = result["features"].arrayValue ?? []
        let broken = features.filter { $0["ok"].boolValue != true }
        var lines = [Table.render(features.map { feature in
            let disabled = feature["disabled"].arrayValue?.compactMap(\.stringValue) ?? []
            let idle = feature["not_loaded"].arrayValue?.compactMap(\.stringValue) ?? []
            let problems = (disabled.isEmpty ? [] : ["off: \(disabled.joined(separator: ", "))"])
                + (idle.isEmpty ? [] : ["enabled but not loaded: \(idle.joined(separator: ", "))"])
            return [feature["ok"].boolValue == true ? "ok" : "fail", feature["id"].stringValue ?? "",
                    problems.isEmpty ? (feature["name"].stringValue ?? "") : problems.joined(separator: "; ")]
        })]
        if result["shared_cache_unshared"].boolValue == true { lines.append("the dyld shared cache is not shared with this simulator, so every process costs more memory") }
        if !broken.isEmpty { lines.append(Next.line("simrex services \(sim) require \(broken.compactMap { $0["id"].stringValue }.joined(separator: " "))")) }
        return lines.joined(separator: "\n")
    }

    private static func counts(disabled: Int, total: Int) -> [String] {
        ["\(total - disabled) on", "\(disabled) off"]
    }

    private static func category(_ row: JSONValue) -> [String] {
        [Mark.state(row["state"].stringValue), row["id"].stringValue ?? ""]
            + counts(disabled: row["disabled"].intValue ?? 0, total: row["total"].intValue ?? 0)
            + [row["memory_mb"].doubleValue.map { "~\(Int($0)) MB" } ?? "", row["downside"].stringValue ?? ""]
    }

    private static func feature(_ row: JSONValue, sim: String) -> [String] {
        [Mark.state(row["state"].stringValue), row["id"].stringValue ?? ""]
            + counts(disabled: row["disabled"].arrayValue?.count ?? 0, total: row["total"].intValue ?? 0)
            + [row["categories"].arrayValue?.compactMap(\.stringValue).joined(separator: ",") ?? "",
               CommandHints.translated(row["downside"].stringValue ?? "", sim: sim)]
    }

    private static func daemon(_ row: JSONValue) -> [String] {
        [Mark.state(row["state"].stringValue), row["label"].stringValue ?? "", row["pid"].intValue.map { "pid \($0)" } ?? (row["loaded"].boolValue == true ? "loaded" : "-"),
         row["categories"].arrayValue?.compactMap(\.stringValue).joined(separator: ",") ?? "",
         row["always_on"].stringValue.map { "always on: \($0)" } ?? row["description"].stringValue ?? ""]
    }
}
