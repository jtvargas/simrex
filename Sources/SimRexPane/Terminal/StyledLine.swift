struct TextStyle: Equatable, Sendable {
    enum Color: Equatable, Sendable {
        case accent
        case red
        case yellow
        case green

        var code: String {
            switch self {
            case .accent: "38;2;255;102;20"
            case .red: "31"
            case .yellow: "33"
            case .green: "32"
            }
        }
    }

    var color: Color?
    var bold = false
    var dim = false
    var reverse = false

    static let plain = TextStyle()
    static let bold = TextStyle(bold: true)
    static let dim = TextStyle(dim: true)
    static let accent = TextStyle(color: .accent)
    static let error = TextStyle(color: .red)
    static let success = TextStyle(color: .green)
    static let warning = TextStyle(color: .yellow)

    var reversed: TextStyle {
        var copy = self
        copy.reverse = true
        return copy
    }

    var codes: String {
        var parts: [String] = []
        if bold { parts.append("1") }
        if dim { parts.append("2") }
        if reverse { parts.append("7") }
        if let color { parts.append(color.code) }
        return parts.joined(separator: ";")
    }
}

struct StyledLine: Equatable, Sendable {
    struct Span: Equatable, Sendable {
        var text: String
        var style: TextStyle
    }

    private static let reset = "\u{1B}[0m"
    private static let ellipsis: Character = "…"

    private(set) var spans: [Span] = []
    var fill: TextStyle?

    static let empty = StyledLine()

    init() {}

    init(_ text: String, _ style: TextStyle = .plain) {
        spans = [Span(text: text, style: style)]
    }

    mutating func append(_ text: String, _ style: TextStyle = .plain) {
        guard !text.isEmpty else { return }
        spans.append(Span(text: text, style: style))
    }

    func adding(_ text: String, _ style: TextStyle = .plain) -> StyledLine {
        var copy = self
        copy.append(text, style)
        return copy
    }

    func filled(_ style: TextStyle) -> StyledLine {
        var copy = self
        copy.fill = style
        copy.spans = spans.map { Span(text: $0.text, style: style) }
        return copy
    }

    var columns: Int {
        spans.reduce(0) { $0 + TextColumns.count($1.text) }
    }

    func rendered(width: Int) -> String {
        guard width > 0 else { return "" }
        let overflows = columns > width
        var room = overflows ? width - 1 : width
        var output = ""
        for span in spans where room > 0 {
            var kept = ""
            for scalar in span.text.unicodeScalars {
                guard let needed = TextColumns.width(of: scalar) else { continue }
                guard needed <= room else {
                    room = 0
                    break
                }
                kept.unicodeScalars.append(scalar == TextColumns.tab ? " " : scalar)
                room -= needed
            }
            guard !kept.isEmpty else { continue }
            output += Self.open(span.style) + kept + Self.reset
        }
        var used = min(width, columns)
        if overflows {
            output += Self.open(fill ?? spans.last?.style ?? .plain) + String(Self.ellipsis) + Self.reset
            used = width
        }
        if let fill, used < width {
            output += Self.open(fill) + String(repeating: " ", count: width - used) + Self.reset
        }
        return output
    }

    private static func open(_ style: TextStyle) -> String {
        let codes = style.codes
        return codes.isEmpty ? "" : "\u{1B}[\(codes)m"
    }
}

enum TextColumns {
    static let tab: Unicode.Scalar = "\t"

    private static let wide: [ClosedRange<UInt32>] = [
        0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
        0x1F300...0x1FAFF, 0x20000...0x3FFFD,
    ]

    static func count(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + (width(of: $1) ?? 0) }
    }

    static func width(of scalar: Unicode.Scalar) -> Int? {
        let value = scalar.value
        if scalar == tab { return 1 }
        if value < 0x20 || (0x7F..<0xA0).contains(value) { return nil }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: return 0
        default: break
        }
        return wide.contains { $0.contains(value) } ? 2 : 1
    }

    static func wrapped(_ text: String, width: Int, limit: Int) -> [String] {
        var lines: [String] = []
        var current = ""
        for word in text.split(separator: " ") {
            let candidate = current.isEmpty ? String(word) : current + " " + word
            if count(candidate) <= width || current.isEmpty {
                current = candidate
            } else {
                lines.append(current)
                current = String(word)
            }
        }
        if !current.isEmpty { lines.append(current) }
        guard lines.count > limit, limit > 0 else { return lines }
        return Array(lines[..<(limit - 1)]) + [lines[(limit - 1)...].joined(separator: " ")]
    }

    static func fitted(_ text: String, to width: Int, separator: String = " · ") -> String {
        var kept = ""
        for part in text.split(separator: separator) {
            let longer = kept.isEmpty ? String(part) : kept + separator + part
            guard kept.isEmpty || count(longer) <= width else { break }
            kept = longer
        }
        return kept
    }

    static func padded(_ text: String, to width: Int) -> String {
        let used = count(text)
        if used <= width { return text + String(repeating: " ", count: width - used) }
        var kept = ""
        var room = max(0, width - 1)
        for scalar in text.unicodeScalars {
            guard let needed = Self.width(of: scalar) else { continue }
            guard needed <= room else { break }
            kept.unicodeScalars.append(scalar)
            room -= needed
        }
        return kept + "…" + String(repeating: " ", count: room)
    }
}
