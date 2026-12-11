import SimRexCore

enum GCFormat {
    private static let listedPaths = 10

    static func text(_ result: JSONValue) -> String {
        let collected = result["collected"].arrayValue ?? []
        let leftovers = result["leftovers"].arrayValue?.compactMap(\.stringValue) ?? []
        var lines: [String] = []
        if collected.isEmpty {
            lines.append("nothing to collect")
        } else {
            lines.append("collected \(Units.count(collected.count, "simulator")) · freed \(Units.bytes(result["freed_bytes"].doubleValue ?? 0)) · \(Units.count(leftovers.count, "leftover"))")
            lines.append(Table.render(collected.map { item in
                [item["name"].stringValue ?? "-", item["sim"].stringValue ?? "", item["reason"].stringValue ?? "",
                 item["policy"].stringValue == "delete" ? "deleted" : "shut down", Units.bytes(item["freed_bytes"].doubleValue ?? 0)]
            }, indent: "  ", rightAligned: [4]))
            lines += leftovers.map { "  left over: \($0)" }
        }
        lines += foreign(result["foreign"])
        lines += (result["problems"].arrayValue?.compactMap(\.stringValue) ?? []).map { "problem: \($0)" }
        return lines.joined(separator: "\n")
    }

    private static func foreign(_ foreign: JSONValue) -> [String] {
        guard let count = foreign["count"].intValue, count > 0 else { return [] }
        let size = Units.bytes(foreign["bytes"].doubleValue ?? 0)
        guard foreign["deleted"].boolValue != true else { return ["deleted \(Units.count(count, "orphan")) left by other tools · freed \(size)"] }
        let kinds = (foreign["by_kind"].objectValue ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.intValue ?? 0)" }
        let paths = foreign["paths"].arrayValue?.compactMap(\.stringValue) ?? []
        var lines = ["\(Units.count(count, "orphan")) left by simulators SimRex did not create (\(size)), not deleted: \(kinds.joined(separator: " · "))"]
        lines += paths.prefix(listedPaths).map { "  \($0)" }
        if paths.count > listedPaths { lines.append("  … and \(paths.count - listedPaths) more (--json lists all)") }
        return lines + [Next.line("simrex gc --foreign")]
    }
}

enum SnapshotFormat {
    static func saved(_ result: JSONValue, sim: String) -> String {
        text(result, verb: "saved", next: "simrex restore \(sim) \(result["snapshot"].stringValue ?? "<name>")")
    }

    static func restored(_ result: JSONValue, sim: String) -> String {
        text(result, verb: "restored", next: "simrex up \(sim)")
    }

    private static func text(_ result: JSONValue, verb: String, next: String) -> String {
        let head = "\(verb) snapshot \(result["snapshot"].stringValue ?? "") · \(Units.bytes(result["size_bytes"].doubleValue ?? 0))"
        let notes = result["notes"].arrayValue?.compactMap(\.stringValue) ?? []
        return ([head, "  \(result["path"].stringValue ?? "")"] + notes.map { "  \($0)" } + [Next.line(next)]).joined(separator: "\n")
    }
}

enum ToolsFormat {
    static func json(_ tools: [ToolSpec]) -> JSONValue {
        .array(tools.map { tool in
            ["name": .string(tool.name), "title": .string(tool.title), "description": .string(tool.description), "scope": .string(tool.scope.rawValue),
             "read_only": .bool(tool.readOnly), "destructive": .bool(tool.destructive), "timeout_s": JSONValue(Int(tool.timeout.seconds)),
             "input_schema": tool.inputSchema]
        })
    }

    static func text(_ result: JSONValue) -> String {
        let rows = (result.arrayValue ?? []).map { tool in
            let required = tool["input_schema"]["required"].arrayValue?.compactMap(\.stringValue) ?? []
            let optional = (tool["input_schema"]["properties"].objectValue ?? [:]).keys.filter { !required.contains($0) }.sorted()
            return [tool["name"].stringValue ?? "", tool["title"].stringValue ?? "", (required + optional.map { "[\($0)]" }).joined(separator: " ")]
        }
        return [Table.render(rows), Next.line("simrex call <tool> key=value …")].joined(separator: "\n")
    }
}

enum RexFormat {
    static func installed(_ result: JSONValue) -> String {
        let line = result["line"].stringValue ?? ""
        let config = result["config"].stringValue ?? "init.lua"
        let keys = result["keys"]
        return [
            "wrote \(result["lua"].stringValue ?? "simrex.lua")",
            result["added"].boolValue == true ? "added to \(config):" : "already in \(config):",
            "  \(line)",
            Table.render([
                [keys["open"].stringValue ?? "", "pick a simulator and open it beside this pane"],
                [keys["beside"].stringValue ?? "", "open this project's simulator beside this pane"],
                [keys["services"].stringValue ?? "", "show or hide the services view"],
            ], indent: "  "),
            result["reloaded"].boolValue == true ? "Rex reloaded its configuration" : Next.line("rex config reload"),
        ].joined(separator: "\n")
    }

    static func uninstalled(_ result: JSONValue) -> String {
        guard result["already"].boolValue != true else { return "the Rex integration was not installed" }
        return [result["removed_line"].boolValue == true ? "removed the loader line from init.lua" : nil,
                result["removed_file"].boolValue == true ? "deleted simrex.lua" : nil,
                result["reloaded"].boolValue == true ? "Rex reloaded its configuration" : nil].compactMap { $0 }.joined(separator: "\n")
    }

    static func status(_ result: JSONValue) -> String {
        let rows = [["rex", result["rex"].stringValue ?? "not found"], ["lua", result["lua"].stringValue ?? ""], ["config", result["config"].stringValue ?? ""]]
        guard result["installed"].boolValue == true else {
            return ["not installed", Table.render(rows, indent: "  "), Next.line("simrex rex install")].joined(separator: "\n")
        }
        return ["installed", Table.render(rows, indent: "  ")].joined(separator: "\n")
    }
}

enum LicensesFormat {
    static func json(_ documents: [LicenseTexts.Document]) -> JSONValue {
        .array(documents.map { ["path": .string($0.path), "text": .string($0.text)] })
    }

    static func text(_ result: JSONValue) -> String {
        (result.arrayValue ?? []).map { document in
            let path = document["path"].stringValue ?? ""
            return "\(String(repeating: "=", count: path.count))\n\(path)\n\(String(repeating: "=", count: path.count))\n\n\(document["text"].stringValue ?? "")"
        }.joined(separator: "\n\n")
    }
}
