import Foundation
import SimRexCore

struct LogCursor: Sendable, Equatable {
    let epoch: String
    let seq: Int

    var text: String { "\(epoch).\(seq)" }

    init(epoch: String, seq: Int) {
        self.epoch = epoch
        self.seq = seq
    }

    init(_ text: String) throws {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, let seq = Int(parts[1]), seq >= 0 else {
            throw ToolFailure(
                "invalid_cursor", "'\(text)' is not a log cursor",
                hint: "pass next_cursor from logs_query or log_cursor from sim_status, or omit cursor for the newest lines")
        }
        self.init(epoch: String(parts[0]), seq: seq)
    }
}

struct LogFilter: Sendable {
    var minimum: LogLevel = .standard
    var processes: Set<String>?
    var subsystem: String?
    var contains: String? {
        didSet { needle = contains.map { Array($0.utf8) } }
    }
    var notBefore: Int64?
    private var needle: [UInt8]?

    func matches(_ record: LogRecord) -> Bool {
        guard record.level >= minimum else { return false }
        if let notBefore, record.milliseconds < notBefore { return false }
        if let processes, !processes.contains(record.process) { return false }
        if let subsystem, record.subsystem != subsystem { return false }
        if let needle, !record.message.holds(needle) { return false }
        return true
    }
}

private extension String {
    func holds(_ needle: [UInt8]) -> Bool {
        utf8.withContiguousStorageIfAvailable { haystack in
            needle.withUnsafeBytes { memmem(haystack.baseAddress, haystack.count, $0.baseAddress, $0.count) != nil }
        } ?? contains(String(decoding: needle, as: UTF8.self))
    }
}

struct LogQuery: Sendable {
    static let limitCeiling = 500
    static let byteCeiling = 48_000

    var cursor: String?
    var filter = LogFilter()
    var limit = 100
    var maxBytes = 16_000
}

struct LogPage: Sendable {
    let lines: [LogRecord]
    let nextCursor: String
    let more: Bool
    let dropped: Int
    let reset: Bool
}

private struct LogLane: Sendable {
    private(set) var bytes = 0
    private var records: [LogRecord] = []
    private var head = 0

    var stored: ArraySlice<LogRecord> { records[head...] }

    mutating func append(_ record: LogRecord) {
        bytes += record.byteCount
        records.append(record)
    }

    mutating func evictOldest() {
        bytes -= records[head].byteCount
        head += 1
        if head >= 4096, head * 2 >= records.count {
            records.removeFirst(head)
            head = 0
        }
    }

    func stored(after seq: Int) -> ArraySlice<LogRecord> {
        var low = head, high = records.count
        while low < high {
            let middle = (low + high) / 2
            if records[middle].seq > seq { high = middle } else { low = middle + 1 }
        }
        return records[low...]
    }
}

private struct LogWalk {
    var first: ArraySlice<LogRecord>
    var second: ArraySlice<LogRecord>

    mutating func next() -> LogRecord? {
        guard let mine = first.first else { return second.popFirst() }
        guard let other = second.first, other.seq < mine.seq else { return first.popFirst() }
        return second.popFirst()
    }

    mutating func previous() -> LogRecord? {
        guard let mine = first.last else { return second.popLast() }
        guard let other = second.last, other.seq > mine.seq else { return first.popLast() }
        return second.popLast()
    }
}

struct LogRing: Sendable {
    static let defaultCapacity = 32 * 1024 * 1024

    let epoch: String
    let capacity: Int
    private(set) var nextSeq = 1
    private var launched = LogLane()
    private var ambient = LogLane()

    init(epoch: String = LogRing.makeEpoch(), capacity: Int = LogRing.defaultCapacity) {
        self.epoch = epoch
        self.capacity = capacity
    }

    static func makeEpoch() -> String {
        let value = String(UInt32.random(in: .min ... .max), radix: 16)
        return String(repeating: "0", count: 8 - value.count) + value
    }

    var bytes: Int { launched.bytes + ambient.bytes }
    var firstSeq: Int { min(launched.stored.first?.seq ?? nextSeq, ambient.stored.first?.seq ?? nextSeq) }
    var headCursor: String { LogCursor(epoch: epoch, seq: nextSeq - 1).text }

    var newestMilliseconds: Int64? {
        var walk = LogWalk(first: launched.stored, second: ambient.stored)
        return walk.previous()?.milliseconds
    }

    mutating func append(_ record: LogRecord, launched isLaunched: Bool = false) {
        var record = record
        record.seq = nextSeq
        nextSeq += 1
        if isLaunched { launched.append(record) } else { ambient.append(record) }
        while bytes > capacity, launched.stored.count + ambient.stored.count > 1 {
            if ambient.bytes >= launched.bytes { ambient.evictOldest() } else { launched.evictOldest() }
        }
    }

    mutating func merge(_ backfill: [LogRecord], launched isLaunched: (LogRecord) -> Bool = { _ in false }) -> [LogEventKey] {
        guard let earliest = backfill.lazy.map(\.milliseconds).min() else { return [] }
        var known = Set<LogEventKey>()
        for lane in [launched, ambient] {
            for record in lane.stored where record.milliseconds >= earliest { known.insert(record.key) }
        }
        var inserted: [LogEventKey] = []
        for record in backfill where known.insert(record.key).inserted {
            append(record, launched: isLaunched(record))
            inserted.append(record.key)
        }
        return inserted
    }

    func records(after seq: Int, count: Int) -> [LogRecord] {
        var found: [LogRecord] = []
        var walk = LogWalk(first: launched.stored(after: seq), second: ambient.stored(after: seq))
        while found.count < count, let record = walk.next() { found.append(record) }
        return found
    }

    func page(_ query: LogQuery) throws -> LogPage {
        let limit = min(max(query.limit, 1), LogQuery.limitCeiling)
        let maxBytes = min(max(query.maxBytes, 1), LogQuery.byteCeiling)
        guard let text = query.cursor else {
            return query.filter.notBefore == nil
                ? tail(query.filter, limit: limit, maxBytes: maxBytes)
                : scan(after: 0, query.filter, limit: limit, maxBytes: maxBytes, dropped: 0, reset: false)
        }
        let cursor = try LogCursor(text)
        guard cursor.epoch == epoch else {
            return scan(after: 0, query.filter, limit: limit, maxBytes: maxBytes, dropped: 0, reset: true)
        }
        let seen = min(cursor.seq, nextSeq - 1)
        let kept = launched.stored(after: seen).count + ambient.stored(after: seen).count
        return scan(after: seen, query.filter, limit: limit, maxBytes: maxBytes, dropped: nextSeq - 1 - seen - kept, reset: false)
    }

    private func scan(after seq: Int, _ filter: LogFilter, limit: Int, maxBytes: Int, dropped: Int, reset: Bool) -> LogPage {
        var lines: [LogRecord] = []
        var size = 0
        var walk = LogWalk(first: launched.stored(after: seq), second: ambient.stored(after: seq))
        while let record = walk.next() {
            guard filter.matches(record) else { continue }
            if let last = lines.last, lines.count == limit || size + record.byteCount > maxBytes {
                return LogPage(lines: lines, nextCursor: LogCursor(epoch: epoch, seq: last.seq).text, more: true, dropped: dropped, reset: reset)
            }
            lines.append(record)
            size += record.byteCount
        }
        return LogPage(lines: lines, nextCursor: headCursor, more: false, dropped: dropped, reset: reset)
    }

    private func tail(_ filter: LogFilter, limit: Int, maxBytes: Int) -> LogPage {
        var lines: [LogRecord] = []
        var size = 0
        var walk = LogWalk(first: launched.stored, second: ambient.stored)
        while lines.count < limit, let record = walk.previous() {
            guard filter.matches(record) else { continue }
            if !lines.isEmpty, size + record.byteCount > maxBytes { break }
            lines.append(record)
            size += record.byteCount
        }
        lines.reverse()
        return LogPage(lines: lines, nextCursor: headCursor, more: false, dropped: 0, reset: false)
    }
}
