struct ScreenBackdrop: Equatable, Sendable {
    var name: String
    var unavailable: String?
    var reportsPixels: Bool
    var docked = false
}

enum ScreenRenderer {
    static let hints = "? help · q quit · i type · s save · S copy · v services · l logs · h home · k lock · r rotate · d dark/light · +/- text size"

    private static let indent = "  "
    private static let reasonRows = 4

    static func body(_ backdrop: ScreenBackdrop, width: Int) -> [StyledLine] {
        var lines = [StyledLine.empty, StyledLine(indent + backdrop.name, .bold)]
        if let reason = backdrop.unavailable {
            lines += wrapped("✗ The live screen is unavailable: " + reason, width: width, style: .error)
            lines += wrapped("→ Run `simrex doctor` to check display support. Services (v) and logs (l) still work.", width: width, style: .dim)
        } else if !backdrop.reportsPixels {
            lines += wrapped("This terminal reports no pixel size, so the screen cannot fit this pane.", width: width, style: .warning)
            lines += wrapped("→ Resize the pane or attach in Rex. Services (v) and logs (l) still work.", width: width, style: .dim)
        } else if !backdrop.docked {
            lines += wrapped("The live screen docks over this pane.", width: width, style: .dim)
            lines += wrapped("→ Not showing? Rest the pointer on this pane for a moment.", width: width, style: .dim)
        }
        return lines
    }

    private static func wrapped(_ text: String, width: Int, style: TextStyle) -> [StyledLine] {
        TextColumns.wrapped(text, width: width - indent.count, limit: reasonRows).map { StyledLine(indent + $0, style) }
    }
}

enum HelpRenderer {
    private static let sections: [(String, [(String, String)])] = [
        ("Screen", [
            ("click, drag", "touch; a drag that leaves the screen keeps its finger down"),
            ("wheel, ⌥drag", "scroll; pinch, mirrored through the centre"),
            ("s", "save screenshot to Desktop"),
            ("Shift+S", "copy screenshot to clipboard"),
            ("h  k  r", "Home button, lock button, rotate"),
            ("d  +  -", "dark or light appearance, larger or smaller text"),
            ("click field", "type when text focus is confirmed; ctrl+g returns to shortcuts"),
            ("i", "force type mode; ctrl+g leaves"),
        ]),
        ("Services (v)", [
            ("↑ ↓  enter", "move; show a category's daemons"),
            ("space", "enable or disable; check for restart required"),
            ("s  S", "save the row's state to the profile; turn every category on"),
            ("d", "doctor: which features cannot work"),
        ]),
        ("Logs (l)", [("e  f", "errors only; only the app launched through SimRex")]),
        ("Leaving", [("q  esc", "quit: delete, keep or leave running; back to the screen")]),
    ]
    private static let keyColumn = 14

    static func hints(height: Int) -> String {
        lastOffset(height: height) > 0 ? "↑↓ scroll · any other key returns to the screen" : "any key returns to the screen"
    }

    static func lastOffset(height: Int) -> Int {
        max(0, lines(fitting: height).count - height)
    }

    static func body(height: Int, from offset: Int) -> [StyledLine] {
        let all = lines(fitting: height)
        return Array(all.dropFirst(min(max(0, offset), max(0, all.count - height))).prefix(max(0, height)))
    }

    private static func lines(fitting height: Int) -> [StyledLine] {
        var lines: [StyledLine] = []
        for (title, keys) in sections {
            lines.append(.empty)
            lines.append(StyledLine("  " + title, .bold))
            for (key, meaning) in keys {
                lines.append(StyledLine("    " + TextColumns.padded(key, to: keyColumn), .accent).adding(meaning))
            }
        }
        return lines.count > height ? lines.filter { $0 != .empty } : lines
    }
}
