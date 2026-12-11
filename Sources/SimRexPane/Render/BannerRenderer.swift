import Foundation
import SimRexCore

enum BannerRenderer {
    private static let indent = "  "
    private static let wrapRows = 6

    static func body(_ banner: Banner, width: Int, now: ContinuousClock.Instant = .now) -> [StyledLine] {
        var lines = [StyledLine.empty, StyledLine(indent + banner.title, .bold)]
        var progress = wrapped(banner.line, width: width, style: .plain)
        if let started = banner.started, !progress.isEmpty {
            progress[progress.count - 1].append(String(format: " · %.1f s", started.duration(to: now).seconds), .dim)
        }
        lines += progress
        if let notice = banner.notice {
            lines.append(.empty)
            lines += wrapped((notice.tone == .error ? "✗ " : "") + notice.message, width: width, style: notice.style)
            if let hint = notice.hint { lines += wrapped("→ " + hint, width: width, style: .dim) }
        }
        if !banner.keys.isEmpty {
            lines.append(.empty)
            lines.append(StyledLine(indent + banner.keys, .dim))
        }
        return lines
    }

    private static func wrapped(_ text: String, width: Int, style: TextStyle) -> [StyledLine] {
        TextColumns.wrapped(text, width: width - indent.count, limit: wrapRows).map { StyledLine(indent + $0, style) }
    }
}
