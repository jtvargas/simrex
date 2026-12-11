struct Footer: Equatable, Sendable {
    static let rows = 2

    private static let choices: [(QuitPrompt.Choice, [String])] = [
        (.delete, ["d delete", "d delete", "d"]), (.keep, ["k keep, shut down", "k keep", "k"]), (.background, ["b leave running", "b leave", "b"]),
    ]
    private static let promptEndings = ["· enter · esc cancel", "· esc", "· esc"]
    private static let typeHints = [" keys go to the simulator · ctrl+g leaves type mode", " ctrl+g leaves type mode", " ctrl+g leaves"]

    var summary: String
    var hints: String
    var notice: PaneNotice?
    var prompt: QuitPrompt?
    var typeMode = false

    func lines(width: Int) -> [StyledLine] {
        if let prompt { return [StyledLine(summary, .dim), Self.line(for: prompt, width: width)] }
        if typeMode {
            let badge = StyledLine(" TYPE ", TextStyle.accent.reversed)
            if let notice, let hint = notice.hint {
                let message = badge.adding(" ctrl+g exits · ", .dim).adding(notice.message, notice.style)
                return [message, StyledLine("→ " + hint, .dim)]
            }
            let firstLine = notice.map { StyledLine($0.message, $0.style) } ?? StyledLine(summary, .dim)
            return [firstLine, Self.first(of: Self.typeHints.map { badge.adding($0) }, fitting: width)]
        }
        if let notice {
            let marked = notice.tone == .error ? "✗ " + notice.message : notice.message
            if let hint = notice.hint { return [StyledLine(marked, notice.style), StyledLine("→ " + hint, .dim)] }
            return [StyledLine(summary, .dim), StyledLine(marked, notice.style)]
        }
        return [StyledLine(summary, .dim), StyledLine(TextColumns.fitted(hints, to: width), .dim)]
    }

    private static func line(for prompt: QuitPrompt, width: Int) -> StyledLine {
        let shapes = promptEndings.indices.map { level in
            var line = StyledLine("Quit? ", .bold)
            for (choice, labels) in choices {
                let label = level == 0 ? " \(labels[level]) " : labels[level]
                line.append(label, choice == prompt.preferred ? TextStyle.bold.reversed : .plain)
                line.append(" ")
            }
            line.append(promptEndings[level], .dim)
            return line
        }
        return first(of: shapes, fitting: width)
    }

    private static func first(of shapes: [StyledLine], fitting width: Int) -> StyledLine {
        shapes.first { $0.columns <= width } ?? shapes.last ?? .empty
    }
}

enum PaneFrame {
    static func compose(body: [StyledLine], footer: Footer, size: TerminalSize) -> [StyledLine] {
        let room = max(0, size.rows - Footer.rows)
        var lines = Array(body.prefix(room))
        if lines.count < room { lines += Array(repeating: StyledLine.empty, count: room - lines.count) }
        return lines + footer.lines(width: size.columns).suffix(min(Footer.rows, size.rows))
    }
}
