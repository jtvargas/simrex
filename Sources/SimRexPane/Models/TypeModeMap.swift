struct PaneTyping {
    private enum Mode {
        case shortcuts
        case automatic
        case manual
    }

    private var mode = Mode.shortcuts
    private var generation = 0
    private(set) var tap: Int?
    private var deferred: [TerminalEvent] = []
    private var pastePending = false

    var hasInput: Bool { !deferred.isEmpty }

    mutating func deferWhileFocusing(_ event: TerminalEvent) -> Bool {
        guard tap != nil else { return false }
        switch event {
        case .key(let key) where key != TypeModeMap.leaveKey && key != .control("c"):
            break
        case .paste where !pastePending:
            pastePending = true
        default: return false
        }
        guard deferred.count < 64 else { return false }
        deferred.append(event)
        return true
    }

    var active: Bool { mode != .shortcuts }

    mutating func setManual(_ enabled: Bool) {
        cancelTap()
        mode = enabled ? .manual : .shortcuts
    }

    mutating func beginTap() {
        guard mode != .manual else { return }
        cancelTap()
        generation += 1
        tap = generation
    }

    mutating func cancelTap() {
        tap = nil
        deferred = []
        pastePending = false
    }

    @discardableResult
    mutating func confirm(_ focused: Bool?, after turn: Int) -> [TerminalEvent] {
        guard tap == turn else { return [] }
        defer { cancelTap() }
        mode = focused == true ? .automatic : .shortcuts
        return deferred
    }
}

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
