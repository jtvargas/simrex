enum SimKeystroke: Equatable, Sendable {
    case text(String)
    case usage(UInt32)
    case chord(modifier: UInt32, usage: UInt32)
}

enum TypeModeMap {
    static let leaveKey = TerminalKey.control("g")

    private static let leftControl: UInt32 = 224
    private static let firstLetter: UInt32 = 4

    static func keystroke(for key: TerminalKey) -> SimKeystroke? {
        switch key {
        case .character(let character): .text(String(character))
        case .enter: .usage(40)
        case .escape: .usage(41)
        case .backspace: .usage(42)
        case .tab: .usage(43)
        case .home: .usage(74)
        case .pageUp: .usage(75)
        case .forwardDelete: .usage(76)
        case .end: .usage(77)
        case .pageDown: .usage(78)
        case .right: .usage(79)
        case .left: .usage(80)
        case .down: .usage(81)
        case .up: .usage(82)
        case .control(let letter):
            letter.asciiValue.flatMap { value in
                (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(value)
                    ? .chord(modifier: leftControl, usage: firstLetter + UInt32(value - UInt8(ascii: "a"))) : nil
            }
        }
    }

    static func keystrokes(for keys: [TerminalKey]) -> [SimKeystroke] {
        var strokes: [SimKeystroke] = []
        for key in keys {
            guard let stroke = keystroke(for: key) else { continue }
            if case .text(let more) = stroke, case .text(let typed)? = strokes.last {
                strokes[strokes.count - 1] = .text(typed + more)
            } else {
                strokes.append(stroke)
            }
        }
        return strokes
    }
}
