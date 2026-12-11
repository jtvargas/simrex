import SimRexCore

enum AppFormat {
    static func installed(_ result: JSONValue, sim: String) -> String {
        let bundle = result["bundle_id"].stringValue ?? "the app"
        var lines = ["installed \(bundle)"]
        if let features = result["suggested_features"].arrayValue?.compactMap(\.stringValue), !features.isEmpty {
            lines.append("its entitlements suggest: simrex services \(sim) require \(features.joined(separator: " "))")
        }
        return (lines + [Next.line("simrex app \(sim) launch \(bundle)")]).joined(separator: "\n")
    }

    static func launched(_ result: JSONValue, sim: String) -> String {
        let bundle = result["bundle_id"].stringValue ?? "the app"
        let head = result["already"].boolValue == true ? "\(bundle) was already running" : "launched \(bundle)"
        return ["\(head) · pid \(result["pid"].intValue ?? 0)", result["note"].stringValue, Next.line("simrex logs \(sim) --follow")]
            .compactMap { $0 }.joined(separator: "\n")
    }

    static func terminated(_ result: JSONValue, bundle: String) -> String {
        result["already"].boolValue == true ? "\(bundle) was not running" : "terminated \(bundle)"
    }

    static func listed(_ result: JSONValue, sim: String) -> String {
        let apps = result["apps"].arrayValue ?? []
        var lines: [String] = []
        if apps.isEmpty {
            lines.append("no user apps are installed")
        } else {
            lines.append(Table.render(apps.map { app in
                [Mark.state(app["running"].boolValue == true ? "running" : nil), app["bundle_id"].stringValue ?? "", app["name"].stringValue ?? "",
                 app["pid"].intValue.map { "pid \($0)" } ?? "", app["type"].stringValue == "system" ? "system" : ""]
            }))
        }
        if let hidden = result["system_apps_hidden"].intValue, hidden > 0 { lines.append("\(Units.count(hidden, "system app")) hidden; add --system to list them") }
        lines.append(Next.line("simrex app \(sim) launch <bundle-id>"))
        return lines.joined(separator: "\n")
    }

    static func built(_ result: JSONValue, sim: String) -> String {
        var lines = ["built in \(Units.span(milliseconds: result["build_ms"].doubleValue ?? 0)) · launched \(result["bundle_id"].stringValue ?? "the app") · pid \(result["pid"].intValue ?? 0)"]
        if let path = result["app_path"].stringValue { lines.append("  \(path)") }
        if let features = result["suggested_features"].arrayValue?.compactMap(\.stringValue), !features.isEmpty {
            lines.append("its entitlements suggest: simrex services \(sim) require \(features.joined(separator: " "))")
        }
        return (lines + [Next.line("simrex logs \(sim) --follow")]).joined(separator: "\n")
    }

    static func opened(_ url: String) -> String {
        "opened \(url)"
    }
}
