import SimRexCore

enum ServicesFormat {
    static func summary(_ services: JSONValue) -> String {
        var parts = [(services["profile"].stringValue ?? "custom") + (services["profile_edited"].boolValue == true ? ", edited" : "")]
        if let states = counts(services) {
            parts.append(states)
        } else if let disabled = services["disabled"].intValue, let managed = services["managed"].intValue {
            parts.append("\(disabled) of \(managed) disabled")
        }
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
            table = Table.render(rows.map { feature($0, sim: sim) })
        case "daemons":
            table = Table.render(rows.map(daemon))
            next = Next.line("simrex services \(sim) on|off <label>")
        default:
            table = Table.render(rows.map(category), rightAligned: [3])
            next = Next.line("simrex services \(sim) on|off category:<id>, or simrex services \(sim) status --detail features")
        }
        var lines = [summary(result), table]
        if let missing = result["missing"].arrayValue, !missing.isEmpty { lines.append("not applied: \(missing.compactMap(\.stringValue).joined(separator: ", "))") }
        if let note = result["cost_note"].stringValue ?? result["memory_note"].stringValue { lines.append(note) }
        return (lines + [next]).joined(separator: "\n")
    }

    static func toggled(_ result: JSONValue, sim: String, turnedOn: Bool) -> String {
        let changed = result["changed"].arrayValue?.count ?? 0
        let state = turnedOn ? "on" : "off"
        let waiting = result["not_started"].arrayValue?.compactMap(\.stringValue) ?? []
        var lines: [String] = []
        if changed > 0 { lines.append("turned \(Units.count(changed, "service")) \(state)") }
        else if waiting.isEmpty { lines.append(result["already"] == true ? "already \(state)" : "no services switched \(state)") }
        if let states = counts(result) { lines.append(states) }
        if !waiting.isEmpty { lines.append("enabled but not loaded: \(waiting.joined(separator: ", "))") }
        if let shared = result["still_enabled"].arrayValue?.compactMap(\.stringValue), !shared.isEmpty {
            lines.append("shared or required by the platform; left enabled: \(shared.joined(separator: ", "))")
        }
        if result["persisted"].boolValue == true { lines.append("saved to the simulator's profile") }
        lines.append(waiting.isEmpty ? Next.line("simrex services \(sim) status") : restart(sim: sim, ids: waiting))
        return lines.joined(separator: "\n")
    }

    static func required(_ result: JSONValue, sim: String) -> String {
        let features = result["features"].arrayValue ?? []
        guard !features.isEmpty else { return "nothing required" }
        var lines = [Table.render(features.map { feature in
            let failed = (feature["failed"].arrayValue ?? []).map { "\($0["label"].stringValue ?? "") (\($0["reason"].stringValue ?? ""))" }
            return [feature["ok"].boolValue == true ? "ok" : "fail", feature["id"].stringValue ?? "",
                    counts(feature) ?? "", failed.joined(separator: ", ")]
        })]
        if result["persisted"].boolValue == true { lines.append("saved to the simulator's profile") }
        let ids = features.compactMap { $0["id"].stringValue }
        if result["needs_reboot"].boolValue == true {
            lines.append(restart(sim: sim, ids: ids))
        } else {
            lines.append(result["hint"].stringValue.map { CommandHints.line($0, sim: sim) } ?? Next.line("simrex services \(sim) doctor \(ids.joined(separator: " "))"))
        }
        return lines.joined(separator: "\n")
    }

    static func doctor(_ result: JSONValue, sim: String) -> String {
        let features = result["features"].arrayValue ?? []
        let broken = features.filter { $0["ok"].boolValue != true }
        var lines = [Table.render(features.map { feature in
            let disabled = feature["disabled"].arrayValue?.compactMap(\.stringValue) ?? []
            let idle = feature["not_loaded"].arrayValue?.compactMap(\.stringValue) ?? []
            let problems = (disabled.isEmpty ? [] : ["disabled: \(disabled.joined(separator: ", "))"])
                + (idle.isEmpty ? [] : ["enabled but not loaded: \(idle.joined(separator: ", "))"])
            return [feature["ok"].boolValue == true ? "ok" : "fail", feature["id"].stringValue ?? "", counts(feature) ?? "",
                    problems.isEmpty ? (feature["name"].stringValue ?? "") : problems.joined(separator: "; ")]
        })]
        if result["shared_cache_unshared"].boolValue == true { lines.append("the dyld shared cache is not shared with this simulator, so every process costs more memory") }
        if !broken.isEmpty {
            let waiting = broken.compactMap { $0["needs_reboot"] == true ? $0["id"].stringValue : nil }
            if !waiting.isEmpty {
                lines.append(restart(sim: sim, ids: waiting))
            } else if let hint = result["hint"].stringValue {
                lines.append(CommandHints.line(hint, sim: sim))
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func restart(sim: String, ids: [String]) -> String {
        Next.line("simrex down \(sim) --keep && simrex up \(sim) --requires \(ids.joined(separator: ","))")
    }

    private static func counts(_ row: JSONValue) -> String? {
        let counts = row["counts"]
        guard let enabled = counts["enabled"].intValue, let disabled = counts["disabled"].intValue,
              let loaded = counts["loaded"].intValue, let running = counts["running"].intValue else { return nil }
        var states = ["\(disabled) disabled", "\(enabled) enabled", "\(loaded) loaded", "\(running) running"]
        if let idle = counts["not_loaded"].intValue, idle > 0 { states.append("\(idle) not loaded") }
        if let restart = counts["restart_required"].intValue, restart > 0 { states.append("\(restart) restart required") }
        return states.joined(separator: " · ")
    }

    private static func category(_ row: JSONValue) -> [String] {
        [Mark.state(row["state"].stringValue), row["id"].stringValue ?? "", counts(row) ?? "",
         row["memory_mb"].doubleValue.map { "~\(Int($0)) MB" } ?? "", row["downside"].stringValue ?? ""]
    }

    private static func feature(_ row: JSONValue, sim: String) -> [String] {
        [Mark.state(row["state"].stringValue), row["id"].stringValue ?? "", counts(row) ?? "",
         row["categories"].arrayValue?.compactMap(\.stringValue).joined(separator: ",") ?? "",
         CommandHints.translated(row["downside"].stringValue ?? "", sim: sim)]
    }

    private static func daemon(_ row: JSONValue) -> [String] {
        var status = row["state"].stringValue == "off" ? "disabled" : "enabled"
        if let pid = row["pid"].intValue { status += ", running (pid \(pid))" }
        else if row["loaded"].boolValue == true { status += ", loaded" }
        else if row["state"].stringValue != "off" { status += ", not loaded" }
        if row["needs_reboot"].boolValue == true { status += ", restart required" }
        return [Mark.state(row["state"].stringValue), row["label"].stringValue ?? "", status,
                row["categories"].arrayValue?.compactMap(\.stringValue).joined(separator: ",") ?? "",
                row["always_on"].stringValue.map { "always on: \($0)" } ?? row["description"].stringValue ?? ""]
    }
}
