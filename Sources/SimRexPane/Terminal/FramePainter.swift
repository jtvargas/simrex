struct FramePainter {
    private static let beginUpdate = "\u{1B}[?2026h"
    private static let endUpdate = "\u{1B}[?2026l"
    private static let eraseLine = "\u{1B}[2K"

    private var shown: [String] = []
    private var width = 0

    mutating func invalidate() {
        shown = []
    }

    mutating func paint(_ lines: [StyledLine], size: TerminalSize) -> String {
        if size.columns != width {
            width = size.columns
            shown = []
        }
        var output = ""
        for row in 0..<size.rows {
            let text = row < lines.count ? lines[row].rendered(width: size.columns) : ""
            if row < shown.count, shown[row] == text { continue }
            output += "\u{1B}[\(row + 1);1H" + Self.eraseLine + text
            if row < shown.count { shown[row] = text } else { shown.append(text) }
        }
        if shown.count > size.rows { shown.removeLast(shown.count - size.rows) }
        return output.isEmpty ? "" : Self.beginUpdate + output + Self.endUpdate
    }
}
