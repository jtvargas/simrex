import Foundation
import SimRexCore

enum UpFormat {
    static func text(_ result: JSONValue) -> String {
        let name = result["name"].stringValue ?? "simulator"
        var rows = [["sim", result["sim"].stringValue ?? ""], ["device", ScreenFormat.device(result)], ["policy", policy(result)]]
        if !result["services"].isNull { rows.append(["services", ServicesFormat.summary(result["services"])]) }
        if let starting = result["starting"].arrayValue?.compactMap(\.stringValue), !starting.isEmpty {
            rows.append(["starting", "\(starting.joined(separator: ", ")) · simrex status \(name) shows when ready"])
        }
        if let warning = result["warning"].stringValue { rows.append(["warning", warning]) }
        let head = "\(name)  booted in \(Units.span(milliseconds: result["boot_ms"].doubleValue ?? 0)) · source \(result["source"].stringValue ?? "unknown")"
        return [head, Table.render(rows, indent: "  "), Next.line("simrex attach \(name)")].joined(separator: "\n")
    }

    static func policy(_ result: JSONValue) -> String {
        let idle = result["idle_minutes"].intValue.map { " after \($0) min idle" } ?? " when idle"
        return result["policy"].stringValue == Policy.keep.rawValue ? "keep · shut down\(idle), data kept" : "ephemeral · deleted\(idle)"
    }
}

enum ScreenFormat {
    static func device(_ result: JSONValue) -> String {
        [result["device"].stringValue, result["os"].stringValue, size(result["screen"])].compactMap { $0 }.joined(separator: " · ")
    }

    static func size(_ screen: JSONValue) -> String? {
        guard let width = screen["width"].doubleValue, let height = screen["height"].doubleValue else { return nil }
        let scale = screen["scale"].doubleValue.map { " @\(Int($0))x" } ?? ""
        return "\(Int(width))×\(Int(height))\(scale)"
    }
}

enum DownFormat {
    static func text(_ result: JSONValue, sim: String) -> String {
        let leftovers = result["leftovers"].arrayValue?.compactMap(\.stringValue) ?? []
        let already = result["already"].boolValue == true
        guard result["policy"].stringValue == "delete" else {
            return [already ? "\(sim) is already shut down · data kept" : "shut down \(sim) · data kept", Next.line("simrex up \(sim)")].joined(separator: "\n")
        }
        let audit = Units.count(leftovers.count, "leftover")
        let head = already
            ? "\(sim) is already gone · \(audit)"
            : "deleted \(sim) · freed \(Units.bytes(result["freed_bytes"].doubleValue ?? 0)) · \(audit)"
        guard !leftovers.isEmpty else { return head }
        return ([head] + leftovers.map { "  \($0)" } + [Next.line("simrex gc")]).joined(separator: "\n")
    }
}

enum ListFormat {
    private static let header = ["NAME", "STATE", "DEVICE", "OS", "POLICY", "SIZE", "USED", "SIM"]

    static func text(_ result: JSONValue, now: Date) -> String {
        let sims = result["sims"].arrayValue ?? []
        guard !sims.isEmpty else { return ["no simulators", Next.line("simrex up <name>")].joined(separator: "\n") }
        let rows = sims.map { sim in
            [sim["name"].stringValue ?? "", "\(Mark.state(sim["state"].stringValue)) \(sim["state"].stringValue ?? "")", sim["device"].stringValue ?? "",
             sim["os"].stringValue ?? "", sim["policy"].stringValue ?? "", sim["size_bytes"].doubleValue.map { Units.bytes($0) } ?? "—",
             used(sim["last_used"].stringValue, now: now), sim["sim"].stringValue ?? ""]
        }
        let first = sims.first { $0["phase"].stringValue != SimPhase.spare.rawValue }?["name"].stringValue
        return ([Table.render([header] + rows, rightAligned: [5])] + (first.map { [Next.line("simrex attach \($0)")] } ?? [])).joined(separator: "\n")
    }

    private static func used(_ stamp: String?, now: Date) -> String {
        guard let stamp, let date = ISO8601DateFormatter().date(from: stamp) else { return "" }
        return "\(Units.age(seconds: now.timeIntervalSince(date))) ago"
    }
}

enum RecordRows {
    static func running(_ records: [SimRecord], hosts: any HostControlling) -> [JSONValue] {
        let stamp = ISO8601DateFormatter()
        return records.filter { $0.phase != .spare }.map { record in
            ["sim": .string(record.udid), "name": .string(record.name), "device": .string(record.deviceName), "os": .string(record.osVersion),
             "state": hosts.isRunning(udid: record.udid) ? "booted" : "shutdown", "phase": .string(record.phase.rawValue),
             "last_used": .string(stamp.string(from: record.lastUsedAt))]
        }
    }
}

enum RexPickFormat {
    static func items(_ listing: JSONValue, freshName: String) -> JSONValue {
        let sims = (listing["sims"].arrayValue ?? []).filter { $0["phase"].stringValue != SimPhase.spare.rawValue && $0["name"].stringValue != nil }
        let ordered = sims.sorted { first, second in
            let booted = (first["state"].stringValue == "booted", second["state"].stringValue == "booted")
            return booted.0 != booted.1 ? booted.0 : (first["last_used"].stringValue ?? "") > (second["last_used"].stringValue ?? "")
        }
        let existing = ordered.map { sim -> JSONValue in
            let booted = sim["state"].stringValue == "booted"
            return ["id": sim["name"], "title": sim["name"], "subtitle": .string(ScreenFormat.device(sim)),
                    "detail": booted ? "running" : "shut down", "icon": booted ? "server" : "package"]
        }
        let fresh: JSONValue = ["id": .string(freshName), "title": "New simulator", "subtitle": "slim services · deleted with no leftovers when closed",
                                "detail": .string(freshName), "icon": "plus"]
        return .array(existing + [fresh])
    }
}

enum StatusFormat {
    static let shutDown = "shutdown"

    static func text(_ result: JSONValue) -> String {
        let name = result["name"].stringValue ?? "simulator"
        guard result["state"].stringValue != shutDown else {
            return ["\(name)  shut down · data kept", Next.line("simrex up \(name)")].joined(separator: "\n")
        }
        var facts = [result["state"].stringValue ?? "unknown"]
        if let uptime = result["uptime_s"].doubleValue { facts.append("up \(Units.age(seconds: uptime))") }
        if let clients = result["clients"].intValue { facts.append(Units.count(clients, "client")) }
        var rows = [["sim", result["sim"].stringValue ?? ""]]
        if let size = ScreenFormat.size(result["screen"]) {
            rows.append(["screen", [size, result["engines"]["display"]["orientation"].stringValue].compactMap { $0 }.joined(separator: " · ")])
        }
        rows.append(["policy", UpFormat.policy(result)])
        if let deadline = result["idle_deadline"].stringValue { rows.append(["idle", "policy applies at \(deadline) unless a client connects"]) }
        if !result["services"].isNull { rows.append(["services", ServicesFormat.summary(result["services"])]) }
        if let cursor = result["log_cursor"].stringValue { rows.append(["logs", "cursor \(cursor)"]) }
        let engines = (result["engines"].objectValue ?? [:]).sorted { $0.key < $1.key }.map { name, engine in
            [Mark.state(engine["state"].stringValue), name, engine["rung"].stringValue ?? engine["state"].stringValue ?? "",
             [engine["detail"].stringValue, engine["hint"].stringValue.map { "hint: \($0)" }].compactMap { $0 }.joined(separator: " · ")]
        }
        return ["\(name)  \(facts.joined(separator: " · "))", Table.render(rows, indent: "  "), "engines", Table.render(engines, indent: "  "),
                Next.line("simrex ui \(name) describe")].joined(separator: "\n")
    }
}
