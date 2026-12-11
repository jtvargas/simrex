import SimRexCore

enum UIFormat {
    private static let cellWidth = 40

    static func described(_ result: JSONValue, sim: String) -> String {
        let elements = result["elements"].arrayValue ?? []
        var head = [result["app"]["label"].stringValue, ScreenFormat.size(result["screen"]), Units.count(elements.count, "element")]
            .compactMap { $0 }.filter { $0.contains { !$0.isWhitespace } }
        if !result["modal"].isNull { head.append("a modal is showing") }
        var lines = [head.joined(separator: " · ")]
        if !elements.isEmpty {
            lines.append(Table.render(elements.map { element in
                [element["type"].stringValue ?? "", quoted(element["label"].stringValue.map(shortened)), element["id"].stringValue.map { "id=\($0)" } ?? "",
                 element["value"].stringValue.map { "value=\(quoted(shortened($0)))" } ?? "", frame(element["frame"]),
                 [element["enabled"].boolValue == false ? "disabled" : nil, element["selected"].boolValue == true ? "selected" : nil,
                  element["overlay"].boolValue == true ? "system banner" : nil].compactMap { $0 }.joined(separator: ", ")]
            }))
        }
        if result["truncated"].boolValue == true { lines.append("more elements exist; narrow with --match or raise --max-elements") }
        let tappable = elements.filter { $0["type"].stringValue == "Button" }.compactMap { $0["label"].stringValue }
        let example = tappable.first { $0.count <= cellWidth } ?? tappable.first
        lines.append(Next.line("simrex ui \(sim) tap --label \(quoted(example ?? "<label>"))"))
        return lines.joined(separator: "\n")
    }

    static func waited(_ result: JSONValue) -> String {
        let waited = Units.span(milliseconds: result["waited_ms"].doubleValue ?? 0)
        if let quiet = result["quiet"].boolValue { return quiet ? "the screen is quiet after \(waited)" : "the screen is still changing after \(waited)" }
        guard result["found"].boolValue != true else { return "found after \(waited)" }
        let seen = result["seen"].arrayValue?.compactMap(\.stringValue) ?? []
        return ["not found after \(waited)"] .appending(seen.isEmpty ? nil : "on screen: \(seen.joined(separator: ", "))").joined(separator: "\n")
    }

    static func tapped(_ result: JSONValue) -> String {
        let tapped = result["tapped"]
        return ["tapped by \(tapped["by"].stringValue ?? "point")", tapped["frame"].isNull ? nil : "at \(frame(tapped["frame"]))",
                settled(result)].compactMap { $0 }.joined(separator: " · ")
    }

    static func typed(_ result: JSONValue) -> String {
        let typed = "typed \(Units.count(result["typed"].intValue ?? 0, "character")) · \(result["method"].stringValue ?? "keys")"
        guard result["altered"].boolValue == true, let held = result["field"]["value"].stringValue else { return typed }
        return "\(typed) · iOS changed it, the field now holds \(quoted(shortened(held)))"
    }

    static func swiped(_ result: JSONValue) -> String {
        let ended = result["ended_at"].arrayValue?.compactMap(\.doubleValue).map { String(Int($0.rounded())) }
        return ["swiped", ended.map { "stopped at the screen edge \($0.joined(separator: ","))" }, settled(result)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    static func pressed(_ result: JSONValue) -> String {
        "pressed \(result["pressed"].stringValue ?? "the button")"
    }

    static func screenshot(_ result: JSONValue) -> String {
        [result["path"].stringValue ?? "", "\(result["width"].intValue ?? 0)×\(result["height"].intValue ?? 0)", Units.bytes(result["bytes"].doubleValue ?? 0)]
            .joined(separator: " · ")
    }

    private static func settled(_ result: JSONValue) -> String? {
        switch result["settled"].stringValue {
        case "quiet": "screen settled"
        case "timeout": "screen still changing"
        default: nil
        }
    }

    private static func quoted(_ text: String?) -> String {
        text.map { "\"\($0)\"" } ?? ""
    }

    private static func shortened(_ text: String) -> String {
        text.count > cellWidth ? text.prefix(cellWidth - 1) + "…" : text
    }

    private static func frame(_ frame: JSONValue) -> String {
        guard let numbers = frame.arrayValue?.compactMap(\.intValue), numbers.count == 4 else { return "" }
        return "\(numbers[0]),\(numbers[1]) \(numbers[2])×\(numbers[3])"
    }
}

extension Array {
    func appending(_ element: Element?) -> [Element] {
        element.map { self + [$0] } ?? self
    }
}
