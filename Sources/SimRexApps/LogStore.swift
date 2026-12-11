import Foundation
import Synchronization

final class LogStore: Sendable {
    struct Snapshot: Sendable {
        let cursor: String
        let firstSeq: Int
        let nextSeq: Int
        let bytes: Int
        let lastEventAge: Duration?
        let newestMilliseconds: Int64?
    }

    private struct State {
        var ring = LogRing()
        var lastEvent: ContinuousClock.Instant?
        var backfilled: [Set<LogEventKey>] = []
    }

    private let focus: FocusRegistry
    private let state = Mutex(State())

    init(focus: FocusRegistry) {
        self.focus = focus
    }

    func append(_ record: LogRecord) {
        let launched = focus.holds(record.process)
        state.withLock { state in
            guard !state.backfilled.contains(where: { $0.contains(record.key) }) else { return }
            state.ring.append(record, launched: launched)
            state.lastEvent = .now
        }
    }

    func merge(_ backfill: [LogRecord]) -> Int {
        let launched = Set(focus.executables)
        return state.withLock { state in
            let inserted = state.ring.merge(backfill) { launched.contains($0.process) }
            state.backfilled = Array((state.backfilled + [Set(inserted)]).suffix(2))
            if !inserted.isEmpty { state.lastEvent = .now }
            return inserted.count
        }
    }

    func page(_ query: LogQuery) throws -> LogPage {
        try state.withLock { try $0.ring.page(query) }
    }

    func records(after seq: Int, count: Int) -> [LogRecord] {
        state.withLock { $0.ring.records(after: seq, count: count) }
    }

    var snapshot: Snapshot {
        state.withLock { state in
            Snapshot(
                cursor: state.ring.headCursor, firstSeq: state.ring.firstSeq, nextSeq: state.ring.nextSeq, bytes: state.ring.bytes,
                lastEventAge: state.lastEvent.map { ContinuousClock.now - $0 }, newestMilliseconds: state.ring.newestMilliseconds)
        }
    }
}
