import SimRexCore

struct KeyStroke: Equatable {
    let usage: UInt32
    let shifted: Bool
}

enum KeyUsage {
    static let returnKey: UInt32 = 40
    static let leftShift: UInt32 = 225
    static let leftCommand: UInt32 = 227
    static let v: UInt32 = 25
}

enum KeyboardLayout {
    private static let firstUsage: UInt32 = 4
    private static let unmapped: Unicode.Scalar = "\u{1}"
    private static let plain = Array("abcdefghijklmnopqrstuvwxyz1234567890\n\u{1B}\u{8}\t -=[]\\\u{1};'`,./".unicodeScalars)
    private static let shifted = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ!@#$%^&*()\u{1}\u{1}\u{1}\u{1}\u{1}_+{}|\u{1}:\"~<>?".unicodeScalars)

    private static let strokes: [Unicode.Scalar: KeyStroke] = {
        var table: [Unicode.Scalar: KeyStroke] = [:]
        for (rows, isShifted) in [(plain, false), (shifted, true)] {
            for (offset, scalar) in rows.enumerated() where scalar != unmapped {
                table[scalar] = KeyStroke(usage: firstUsage + UInt32(offset), shifted: isShifted)
            }
        }
        return table
    }()

    static func strokes(for text: String) -> [KeyStroke]? {
        var result: [KeyStroke] = []
        result.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            guard let stroke = strokes[scalar] else { return nil }
            result.append(stroke)
        }
        return result
    }
}

extension HardwareButton {
    var hidUsage: (page: UInt32, usage: UInt32) {
        switch self {
        case .home: (12, 64)
        case .lock: (12, 48)
        case .volumeUp: (12, 233)
        case .volumeDown: (12, 234)
        case .action: (11, 45)
        }
    }
}
