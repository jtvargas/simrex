import Darwin
import Foundation
import SimRexCore

final class PaneTerminal {
    private static let enter = ["?1049h", "?25l", "?1003h", "?1006h", "?1016h", "?1004h", "?2004h", "?2048h", "2J"]
    private static let leave = ["?2048l", "?2004l", "?1004l", "?1016l", "?1006l", "?1003l", "?25h", "?1049l"]
    private static let escape = "\u{1B}["
    private static var active: PaneTerminal?

    let input = STDIN_FILENO
    private let output = STDOUT_FILENO
    private var saved: termios?

    func open() throws {
        guard isatty(input) == 1, isatty(output) == 1 else {
            throw ToolFailure("not_a_terminal", "simrex attach draws in a terminal, and this is not one",
                              hint: "run it in a Rex pane or a terminal window; use the other simrex commands in scripts")
        }
        var original = termios()
        guard tcgetattr(input, &original) == 0 else {
            throw ToolFailure("terminal_unavailable", "the terminal settings cannot be read: \(String(cString: strerror(errno)))",
                              hint: "run simrex attach in a fresh pane")
        }
        var raw = original
        cfmakeraw(&raw)
        guard tcsetattr(input, TCSAFLUSH, &raw) == 0 else {
            throw ToolFailure("terminal_unavailable", "raw mode was refused: \(String(cString: strerror(errno)))", hint: "run simrex attach in a fresh pane")
        }
        saved = original
        PaneTerminal.active = self
        atexit { PaneTerminal.restoreActive() }
        write(Self.sequence(Self.enter))
    }

    func restore() {
        guard var original = saved else { return }
        saved = nil
        write(Self.sequence(Self.leave))
        tcsetattr(input, TCSAFLUSH, &original)
    }

    func write(_ text: String) {
        var text = text
        text.withUTF8 { bytes in
            var sent = 0
            while sent < bytes.count {
                let written = Darwin.write(output, bytes.baseAddress.map { $0 + sent }, bytes.count - sent)
                if written > 0 {
                    sent += written
                } else if errno == EAGAIN {
                    var waiting = pollfd(fd: output, events: Int16(POLLOUT), revents: 0)
                    poll(&waiting, 1, 100)
                } else if errno != EINTR {
                    return
                }
            }
        }
    }

    func measure() -> TerminalSize? {
        TerminalSize.measured(output)
    }

    private static func restoreActive() {
        active?.restore()
    }

    private static func sequence(_ codes: [String]) -> String {
        codes.map { escape + $0 }.joined()
    }
}
