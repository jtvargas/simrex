import SimRexCore

enum LogsFormat {
    private static let clockWidth = 12

    static func lines(_ page: JSONValue) -> [String] {
        (page["lines"].arrayValue ?? []).map { line in
            let process = "\(line["proc"].stringValue ?? "?")[\(line["pid"].intValue ?? 0)]"
            return "\(clock(line["t"].stringValue ?? ""))  \(level(line["lvl"].stringValue ?? ""))  \(process)  \(line["msg"].stringValue ?? "")"
        }
    }

    static func text(_ page: JSONValue, sim: String) -> String {
        let lines = lines(page)
        guard !lines.isEmpty else {
            return ["no log lines match", Next.line("simrex logs \(sim) --level debug --since-ms 60000")].joined(separator: "\n")
        }
        var text = lines
        if let dropped = page["dropped"].intValue, dropped > 0 { text.append("\(dropped) older lines were dropped from the buffer") }
        if page["stream"]["alive"].boolValue == false { text.append("the log stream is down; these lines come from the backfill") }
        text.append(Next.line("simrex logs \(sim) --follow"))
        return text.joined(separator: "\n")
    }

    static func crashes(_ result: JSONValue, sim: String) -> String {
        if let report = result["report"].stringValue {
            return result["cut"].boolValue == true ? report + "\n… cut; the full report is \(result["crashes"].arrayValue?.first?["name"].stringValue ?? "in the simulator's crash folder")" : report
        }
        let crashes = result["crashes"].arrayValue ?? []
        var lines: [String] = []
        if crashes.isEmpty {
            lines.append("no crash reports from apps launched through SimRex")
        } else {
            lines.append(Table.render(crashes.map { crash in
                [crash["time"].stringValue ?? "", crash["process"].stringValue ?? "", crash["pid"].intValue.map { "pid \($0)" } ?? "",
                 crash["exception"].stringValue ?? "", crash["name"].stringValue ?? ""]
            }))
        }
        if let others = result["other_processes"].objectValue, !others.isEmpty {
            let listed = others.sorted { $0.key < $1.key }.map { "\($0.key) (\($0.value.intValue ?? 0))" }
            lines.append("other processes with crash reports: \(listed.joined(separator: ", "))")
        }
        if let first = crashes.first?["name"].stringValue { lines.append(Next.line("simrex crashes \(sim) --name \(first)")) }
        return lines.joined(separator: "\n")
    }

    private static func clock(_ stamp: String) -> String {
        stamp.split(separator: "T").last.map { String($0.prefix(clockWidth)) } ?? stamp
    }

    private static func level(_ name: String) -> String {
        name.padding(toLength: 7, withPad: " ", startingAt: 0)
    }
}
