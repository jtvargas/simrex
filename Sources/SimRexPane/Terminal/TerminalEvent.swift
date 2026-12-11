enum TerminalKey: Hashable, Sendable {
    case character(Character)
    case control(Character)
    case enter
    case tab
    case backspace
    case escape
    case up
    case down
    case left
    case right
    case home
    case end
    case pageUp
    case pageDown
    case forwardDelete
}

struct PointerReport: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case press
        case drag
        case release
        case hover
        case wheel(lines: Int)
    }

    var kind: Kind
    var x: Int
    var y: Int
    var option: Bool
}

enum TerminalEvent: Equatable, Sendable {
    case key(TerminalKey)
    case paste(String)
    case pointer(PointerReport)
    case focus(Bool)
    case kittySupported(Bool)
    case resize(TerminalSize)
}
