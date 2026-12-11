import Foundation
import Synchronization
import SimRexCore

struct CrashSummary: Sendable {
    let name: String
    let process: String
    let pid: Int?
    let time: Date
    let exception: String?

    var json: JSONValue {
        var object: JSONValue = ["name": .string(name), "process": .string(process), "time": .string(time.formatted(.iso8601))]
        if let pid { object["pid"] = JSONValue(pid) }
        if let exception { object["exception"] = .string(exception) }
        return object
    }
}

final class CrashReportIndex: Sendable {
    private let folder: URL
    private let coalition: String
    private let notBefore: Date
    private let known = Mutex<[String: CrashSummary?]>([:])

    init(udid: String, createdAt: Date,
         folder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")) {
        self.folder = folder
        self.coalition = "com.apple.CoreSimulator.SimDevice.\(udid)"
        self.notBefore = createdAt.addingTimeInterval(-60)
    }

    func summaries() -> [CrashSummary] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        var found: [CrashSummary] = []
        for file in files where file.pathExtension == "ips" {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            guard modified >= notBefore else { continue }
            let name = file.lastPathComponent
            let cached = known.withLock { $0[name] }
            let summary = cached ?? read(file, name: name, modified: modified)
            if cached == nil { known.withLock { $0[name] = .some(summary) } }
            if let summary { found.append(summary) }
        }
        return found.sorted { $0.time < $1.time }
    }

    func report(named name: String, maxBytes: Int) throws -> (summary: CrashSummary, text: String, cut: Bool) {
        guard !name.contains("/"), let summary = summaries().first(where: { $0.name == name }),
              let data = try? Data(contentsOf: folder.appendingPathComponent(name))
        else {
            throw ToolFailure(
                "not_found", "no crash report named \(name) belongs to this simulator",
                hint: "call logs_crashes without name to list the reports")
        }
        guard data.count > maxBytes else { return (summary, String(decoding: data, as: UTF8.self), false) }
        var end = maxBytes
        while end > 0, data[data.startIndex + end] & 0xC0 == 0x80 { end -= 1 }
        return (summary, String(decoding: data.prefix(end), as: UTF8.self), true)
    }

    private func read(_ file: URL, name: String, modified: Date) -> CrashSummary? {
        guard let data = try? Data(contentsOf: file), data.range(of: Data(coalition.utf8)) != nil,
              let newline = data.firstIndex(of: UInt8(ascii: "\n")),
              let body = try? JSONSerialization.jsonObject(with: data[data.index(after: newline)...]) as? [String: Any],
              body["coalitionName"] as? String == coalition
        else { return nil }
        let header = (try? JSONSerialization.jsonObject(with: data[..<newline])) as? [String: Any]
        let exception = (body["exception"] as? [String: Any]).map { details in
            [details["type"] as? String, (details["signal"] as? String).map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        }
        return CrashSummary(
            name: name,
            process: body["procName"] as? String ?? header?["app_name"] as? String ?? name,
            pid: body["pid"] as? Int,
            time: (header?["timestamp"] as? String).flatMap(Self.date) ?? modified,
            exception: exception.flatMap { $0.isEmpty ? nil : $0 })
    }

    private static func date(_ text: String) -> Date? {
        LogTimestamp(text).map { Date(timeIntervalSince1970: Double($0.milliseconds) / 1000) }
    }
}
