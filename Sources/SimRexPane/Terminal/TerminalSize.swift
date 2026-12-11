import Darwin

struct TerminalSize: Equatable, Sendable {
    var rows: Int
    var columns: Int
    var pixelWidth: Int
    var pixelHeight: Int

    static let fallback = TerminalSize(rows: 24, columns: 80, pixelWidth: 0, pixelHeight: 0)

    static func measured(_ descriptor: Int32) -> TerminalSize? {
        var window = winsize()
        guard ioctl(descriptor, TIOCGWINSZ, &window) == 0, window.ws_row > 0, window.ws_col > 0 else { return nil }
        return TerminalSize(rows: Int(window.ws_row), columns: Int(window.ws_col), pixelWidth: Int(window.ws_xpixel), pixelHeight: Int(window.ws_ypixel))
    }

    func pixelHeight(ofRows count: Int) -> Double {
        rows > 0 ? Double(pixelHeight) * Double(count) / Double(rows) : 0
    }
}
