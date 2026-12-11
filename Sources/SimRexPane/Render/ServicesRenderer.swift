enum ServicesRenderer {
    static let hints = "↑↓ move · enter daemons · space on/off · s save · S all on · d doctor · esc back"

    private static let narrowestName = 20
    private static let widestName = 46
    private static let daemonIndent = 2
    private static let columnGap = 2
    private static let stateColumn = 13
    private static let detailColumn = 11
    private static let roomiestCompact = 7
    private static let shownLabels = 3
    private static let detailRows = 2
    private static let detailShare = 3
    private static let wrapSlack = 10
    private static let detailIndent = "  "

    static func body(_ board: ServicesBoard, height: Int, width: Int) -> [StyledLine] {
        let compact = height <= roomiestCompact
        let note = board.header.costNote.map { TextColumns.wrapped($0, width: width - detailIndent.count, limit: detailRows) } ?? []
        var lines = [title(board)] + (compact ? [] : note.isEmpty ? [StyledLine.empty] : note.map { StyledLine(detailIndent + $0, .warning) })
        guard board.isLoaded else { return lines + [StyledLine("  Reading the services from the simulator…", .dim)] }
        if let findings = board.findings { return lines + doctor(findings, height: height - lines.count) }
        let rows = board.rows
        let longest = rows.map { TextColumns.count($0.name) + ($0.isDaemon ? daemonIndent : 0) }.max() ?? 0
        let nameColumn = min(widestName, max(narrowestName, longest)) + columnGap
        if !compact {
            lines.append(StyledLine("      " + TextColumns.padded("SERVICES", to: nameColumn) + TextColumns.padded("STATE", to: stateColumn)
                                    + TextColumns.padded("COST", to: detailColumn) + "WHEN OFF", .dim))
        }
        let footnote = compact ? [] : sentence(for: rows, height: height, width: width)
        let room = max(1, height - lines.count - footnote.count)
        let selected = rows.firstIndex { $0.isSelected } ?? 0
        let first = min(max(0, selected - room / 2), max(0, rows.count - room))
        let shown = rows[first..<min(rows.count, first + room)]
        for row in shown { lines.append(line(for: row, nameColumn: nameColumn)) }
        lines += Array(repeating: StyledLine.empty, count: room - shown.count)
        return lines + footnote
    }

    private static func sentence(for rows: [ServicesBoard.Row], height: Int, width: Int) -> [StyledLine] {
        let lineWidth = max(1, width - detailIndent.count)
        let limit = max(detailRows, height / detailShare)
        let wrapped = TextColumns.wrapped(rows.first(where: \.isSelected).map(sentence(of:)) ?? "", width: lineWidth, limit: limit)
        let widest = rows.filter { !$0.isDaemon }.map { TextColumns.count(sentence(of: $0)) }.max() ?? 0
        let wrapWidth = max(1, lineWidth - wrapSlack)
        let reserved = max(detailRows, wrapped.count, min(limit, (widest + wrapWidth - 1) / wrapWidth))
        return [StyledLine.empty] + wrapped.map { StyledLine(detailIndent + $0) } + Array(repeating: StyledLine.empty, count: reserved - wrapped.count)
    }

    private static func sentence(of row: ServicesBoard.Row) -> String {
        if row.isDaemon { return row.note.isEmpty ? row.name : "\(row.name): \(row.note)" }
        let cost = row.memoryMB.map { "costs about \($0) MB while on; " } ?? ""
        return "\(row.name): \(cost)when off: \(row.note)"
    }

    private static func title(_ board: ServicesBoard) -> StyledLine {
        var line = StyledLine("  Services", .bold)
        guard board.isLoaded else { return line }
        let header = board.header
        let profile = header.isEdited ? "\(header.profile), edited" : header.profile
        line.append(" · \(profile) · \(header.disabled)/\(header.managed) off · applied through \(header.rung)", .dim)
        let waiting = board.queued.count + (board.inFlight == nil ? 0 : 1)
        if waiting > 0 { line.append(" · \(waiting) \(waiting == 1 ? "change" : "changes") in flight", .warning) }
        return line
    }

    private static func line(for row: ServicesBoard.Row, nameColumn: Int) -> StyledLine {
        let cursor = row.isSelected ? "› " : "  "
        let indent = row.isDaemon ? "    " : (row.isExpanded ? "▾ " : "▸ ")
        var line = StyledLine(cursor + indent, row.isSelected ? .accent : .dim)
        line.append(mark(row) + " ", markStyle(row))
        line.append(TextColumns.padded(row.name, to: nameColumn - (row.isDaemon ? daemonIndent : 0) - 1) + " ", row.isSelected ? .bold : .plain)
        line.append(TextColumns.padded(stateText(row), to: stateColumn), row.isPending ? .warning : markStyle(row))
        line.append(TextColumns.padded(detail(row), to: detailColumn - 1) + " ", .dim)
        line.append(row.note, .dim)
        return row.isFlashing ? line.filled(TextStyle.plain.reversed) : line
    }

    private static func mark(_ row: ServicesBoard.Row) -> String {
        if row.isPending { return "…" }
        switch row.state {
        case .on: return "●"
        case .off: return "○"
        case .partial: return "◐"
        }
    }

    private static func markStyle(_ row: ServicesBoard.Row) -> TextStyle {
        if row.isPending { return .warning }
        switch row.state {
        case .on: return .success
        case .off: return .dim
        case .partial: return .warning
        }
    }

    private static func stateText(_ row: ServicesBoard.Row) -> String {
        if row.isPending { return row.state == .on ? "turning on" : "turning off" }
        switch row.state {
        case .on: return "on"
        case .off: return "off"
        case .partial: return row.disabled.flatMap { off in row.total.map { "\(off)/\($0) off" } } ?? "partly on"
        }
    }

    private static func detail(_ row: ServicesBoard.Row) -> String {
        if let memory = row.memoryMB { return "~\(memory) MB" }
        return row.pid.map { "pid \($0)" } ?? ""
    }

    private static func doctor(_ findings: [ServicesBoard.Finding], height: Int) -> [StyledLine] {
        let room = max(1, height - 1)
        var lines = findings.prefix(room).map { finding in
            let labels = finding.disabled.prefix(shownLabels).joined(separator: ", ")
            let more = finding.disabled.count > shownLabels ? " +\(finding.disabled.count - shownLabels) more" : ""
            return StyledLine("  ✗ ", .error).adding(TextColumns.padded(finding.name, to: widestName), .bold).adding("off: \(labels)\(more)", .dim)
        }
        if findings.count > room { lines.append(StyledLine("  … and \(findings.count - room) more", .dim)) }
        return lines
    }
}
