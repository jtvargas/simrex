import Foundation

struct KeyStroke: Sendable, Equatable {
    let usage: UInt32
    let shifted: Bool
}

enum NamedKey: String, Decodable, Sendable {
    case `return`
    case delete
    case tab
    case escape

    var usage: UInt32 {
        switch self {
        case .return: 40
        case .escape: 41
        case .delete: 42
        case .tab: 43
        }
    }
}

enum KeyMap {
    static let shiftUsage: UInt32 = 225

    static func strokes(for text: String) -> [KeyStroke]? {
        var strokes: [KeyStroke] = []
        strokes.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            guard let stroke = stroke(for: scalar) else { return nil }
            strokes.append(stroke)
        }
        return strokes
    }

    static func stroke(for scalar: Unicode.Scalar) -> KeyStroke? {
        switch scalar {
        case "a"..."z": return KeyStroke(usage: 4 + scalar.value - 97, shifted: false)
        case "A"..."Z": return KeyStroke(usage: 4 + scalar.value - 65, shifted: true)
        case "1"..."9": return KeyStroke(usage: 30 + scalar.value - 49, shifted: false)
        case "0": return KeyStroke(usage: 39, shifted: false)
        case "\n": return KeyStroke(usage: 40, shifted: false)
        case "\t": return KeyStroke(usage: 43, shifted: false)
        case " ": return KeyStroke(usage: 44, shifted: false)
        default: break
        }
        if let usage = plain[scalar] { return KeyStroke(usage: usage, shifted: false) }
        if let usage = shifted[scalar] { return KeyStroke(usage: usage, shifted: true) }
        return nil
    }

    private static let plain: [Unicode.Scalar: UInt32] = [
        "-": 45, "=": 46, "[": 47, "]": 48, "\\": 49, ";": 51, "'": 52, "`": 53, ",": 54, ".": 55, "/": 56,
    ]

    private static let shifted: [Unicode.Scalar: UInt32] = [
        "!": 30, "@": 31, "#": 32, "$": 33, "%": 34, "^": 35, "&": 36, "*": 37, "(": 38, ")": 39,
        "_": 45, "+": 46, "{": 47, "}": 48, "|": 49, ":": 51, "\"": 52, "~": 53, "<": 54, ">": 55, "?": 56,
    ]
}
