enum LogsRenderer {
    static let hints = "e errors only · f launched app only · esc back"

    private static let processColumn = 18
    private static let headerRows = 2

    static func body(_ tail: LogTail, height: Int) -> [StyledLine] {
        var lines = [title(tail), StyledLine.empty]
        let room = max(1, height - Self.headerRows)
        if tail.lines.isEmpty {
            lines.append(StyledLine("  No lines yet. New ones appear here as the simulator logs them.", .dim))
            return lines
        }
        if tail.lines.count < room { lines += Array(repeating: StyledLine.empty, count: room - tail.lines.count) }
        for entry in tail.lines.suffix(room) { lines.append(line(for: entry)) }
        return lines
    }

    private static func title(_ tail: LogTail) -> StyledLine {
        var parts = [tail.errorsOnly ? "errors only" : "default level and up"]
        parts.append(tail.appOnly ? "app: \(tail.focus.joined(separator: ", "))" : "all processes")
        parts.append("\(tail.lines.count) lines")
        if tail.dropped > 0 { parts.append("\(tail.dropped) older lines fell out of the buffer") }
        switch tail.streamAlive {
        case true?: parts.append("live")
        case false?: parts.append("stream restarting, showing backfill")
        case nil: break
        }
        return StyledLine("  Logs", .bold).adding(" · " + parts.joined(separator: " · "), .dim)
    }

    private static func line(for entry: LogTail.Line) -> StyledLine {
        let style = style(for: entry.level)
        return StyledLine(entry.time + " ", .dim)
            .adding(badge(for: entry.level) + " ", style)
            .adding(TextColumns.padded(entry.process, to: processColumn) + " ", entry.level >= .error ? style : .accent)
            .adding(entry.message, style)
    }

    private static func badge(for level: LogTail.Level) -> String {
        switch level {
        case .debug: "D"
        case .info: "I"
        case .standard: "·"
        case .error: "E"
        case .fault: "F"
        }
    }

    private static func style(for level: LogTail.Level) -> TextStyle {
        switch level {
        case .debug, .info: .dim
        case .standard: .plain
        case .error: .error
        case .fault: TextStyle(color: .red, bold: true)
        }
    }
}

extension LogTail.Level: Comparable {
    private var rank: Int {
        switch self {
        case .debug: 0
        case .info: 1
        case .standard: 2
        case .error: 3
        case .fault: 4
        }
    }

    static func < (left: LogTail.Level, right: LogTail.Level) -> Bool {
        left.rank < right.rank
    }
}
