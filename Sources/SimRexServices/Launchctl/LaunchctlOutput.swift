import Foundation

struct LaunchdJobs: Sendable, Equatable {
    var loaded: Set<String> = []
    var pids: [String: Int32] = [:]
}

enum LaunchctlOutput {
    static func disabled(_ text: String) -> Set<String> {
        var result: Set<String> = []
        for line in text.split(whereSeparator: \.isNewline) {
            guard let open = line.firstIndex(of: "\"") else { continue }
            let afterOpen = line.index(after: open)
            guard let close = line[afterOpen...].firstIndex(of: "\"") else { continue }
            let rest = line[line.index(after: close)...]
            guard let arrow = rest.range(of: "=>") else { continue }
            let value = rest[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("disabled") || value.hasPrefix("true") { result.insert(String(line[afterOpen..<close])) }
        }
        return result
    }

    static func jobs(_ text: String) -> LaunchdJobs {
        var jobs = LaunchdJobs()
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 3, fields[2] != "Label" else { continue }
            let label = String(fields[2])
            jobs.loaded.insert(label)
            if let pid = Int32(fields[0]), pid > 0 { jobs.pids[label] = pid }
        }
        return jobs
    }
}
