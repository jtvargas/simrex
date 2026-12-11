import Foundation
import SimRexCore

struct LogsEngine: HostEngine {
    let name = "logs"
    private let context: SimContext
    private let focus: FocusRegistry
    private let store: LogStore
    private let supervisor: LogStreamSupervisor
    private let crashes: CrashReportIndex

    init(context: SimContext, focus: FocusRegistry) {
        let store = LogStore(focus: focus)
        self.context = context
        self.focus = focus
        self.store = store
        self.supervisor = LogStreamSupervisor(context: context, focus: focus, store: store)
        self.crashes = CrashReportIndex(udid: context.udid, createdAt: context.record.createdAt)
    }

    private struct QueryParams: Decodable {
        let cursor: String?
        let sinceMilliseconds: Int?
        let level: String?
        let process: [String]?
        let subsystem: String?
        let contains: String?
        let limit: Int?
        let maxBytes: Int?

        enum CodingKeys: String, CodingKey {
            case cursor, level, process, subsystem, contains, limit
            case sinceMilliseconds = "since_ms"
            case maxBytes = "max_bytes"
        }
    }

    private struct CrashParams: Decodable {
        let since: String?
        let process: String?
        let name: String?
        let maxBytes: Int?

        enum CodingKeys: String, CodingKey {
            case since, process, name
            case maxBytes = "max_bytes"
        }
    }

    private struct ExportParams: Decodable {
        let sinceMilliseconds: Int?
        let level: String?

        enum CodingKeys: String, CodingKey {
            case level
            case sinceMilliseconds = "since_ms"
        }
    }

    func start() async throws {
        await supervisor.start()
    }

    func stop() async {
        await supervisor.stop()
    }

    func handlers() -> [String: ToolHandler] {
        [
            "logs_query": { try await query($0) },
            "logs_crashes": { try crashReports($0) },
            "logs_export": { try await export($0) },
        ]
    }

    func status() async -> JSONValue {
        let snapshot = store.snapshot
        return [
            "rung": .string(await supervisor.rung.rawValue), "cursor": .string(snapshot.cursor),
            "first_seq": JSONValue(snapshot.firstSeq), "next_seq": JSONValue(snapshot.nextSeq),
            "last_event_age_ms": snapshot.lastEventAge.map { JSONValue($0.milliseconds) } ?? .null,
            "bytes": JSONValue(snapshot.bytes),
        ]
    }

    private func query(_ call: ToolCall) async throws -> JSONValue {
        let params = try call.decode(QueryParams.self)
        var filter = LogFilter()
        filter.minimum = try level(params.level) ?? .standard
        let named = params.process.map(Set.init) ?? Set(focus.executables)
        filter.processes = named.isEmpty ? nil : named
        filter.subsystem = params.subsystem
        filter.contains = params.contains.flatMap { $0.isEmpty ? nil : $0 }
        filter.notBefore = params.sinceMilliseconds.map(notBefore)
        let envelope = 256 + named.reduce(0) { $0 + $1.utf8.count + 3 }
        let page = try store.page(LogQuery(
            cursor: params.cursor, filter: filter, limit: params.limit ?? 100, maxBytes: (params.maxBytes ?? 16_000) - envelope))
        return [
            "lines": .array(page.lines.map(\.json)), "next_cursor": .string(page.nextCursor), "more": .bool(page.more),
            "dropped": JSONValue(page.dropped), "reset": .bool(page.reset), "processes": JSONValue(named.sorted()),
            "stream": [
                "alive": .bool(await supervisor.rung == .stream),
                "lost_lines": JSONValue(await supervisor.lostLines),
                "last_event_age_ms": store.snapshot.lastEventAge.map { JSONValue($0.milliseconds) } ?? .null,
            ],
        ]
    }

    private func crashReports(_ call: ToolCall) throws -> JSONValue {
        let params = try call.decode(CrashParams.self)
        if let name = params.name {
            let report = try crashes.report(named: name, maxBytes: min(max(params.maxBytes ?? 16_000, 1), LogQuery.byteCeiling))
            return ["crashes": [report.summary.json], "report": .string(report.text), "cut": .bool(report.cut)]
        }
        let since = try params.since.map(date)
        let wanted = params.process.map { [$0] } ?? focus.executables
        var shown: [JSONValue] = []
        var others: [String: Int] = [:]
        for summary in crashes.summaries() where since.map({ summary.time >= $0 }) ?? true {
            if wanted.contains(summary.process) {
                shown.append(summary.json)
            } else {
                others[summary.process, default: 0] += 1
            }
        }
        var result: JSONValue = ["crashes": .array(shown)]
        if !others.isEmpty {
            let busiest = others.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(10)
            result["other_processes"] = .object(Dictionary(uniqueKeysWithValues: busiest.map { ($0.key, JSONValue($0.value)) }))
        }
        return result
    }

    private func export(_ call: ToolCall) async throws -> JSONValue {
        let params = try call.decode(ExportParams.self)
        var filter = LogFilter()
        filter.minimum = try level(params.level) ?? .debug
        filter.notBefore = params.sinceMilliseconds.map(notBefore)

        let folder = context.home.logFolder(context.udid)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted).dateSeparator(.omitted))
        let name = "logs-\(stamp)-\(store.snapshot.nextSeq)"
        var file = folder.appendingPathComponent("\(name).ndjson")
        var copy = 1
        while FileManager.default.fileExists(atPath: file.path) {
            copy += 1
            file = folder.appendingPathComponent("\(name)-\(copy).ndjson")
        }
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw ToolFailure("export_failed", "cannot create \(file.path)", hint: "check that SimRex home is writable, then call logs_export again", retryable: true)
        }
        await context.footprint.record(paths: [file.path], for: context.udid)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }

        var seq = 0
        var lines = 0
        var bytes = 0
        while true {
            let batch = store.records(after: seq, count: 4096)
            guard let last = batch.last else { break }
            seq = last.seq
            var chunk = Data()
            for record in batch where filter.matches(record) {
                chunk.append(Data(record.json.serialized.utf8))
                chunk.append(UInt8(ascii: "\n"))
                lines += 1
            }
            try handle.write(contentsOf: chunk)
            bytes += chunk.count
            try call.deadline.check("logs_export")
        }
        return ["path": .string(file.path), "lines": JSONValue(lines), "bytes": JSONValue(bytes)]
    }

    private func level(_ name: String?) throws -> LogLevel? {
        guard let name else { return nil }
        guard let level = LogLevel(name: name) else {
            throw ToolFailure("invalid", "unknown level '\(name)'", hint: "use one of \(LogLevel.allCases.map(\.name).joined(separator: ", "))")
        }
        return level
    }

    private func notBefore(_ sinceMilliseconds: Int) -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000) - Int64(max(0, sinceMilliseconds))
    }

    private func date(_ text: String) throws -> Date {
        let plain = Date.ISO8601FormatStyle()
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        guard let date = (try? plain.parse(text)) ?? (try? fractional.parse(text)) else {
            throw ToolFailure("invalid", "since '\(text)' is not an ISO 8601 time", hint: "pass for example 2026-12-10T18:44:05Z")
        }
        return date
    }
}
