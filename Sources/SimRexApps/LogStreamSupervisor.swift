import Foundation
import SimRexCore

enum LogRung: String, Sendable {
    case stream
    case show
    case down
}

actor LogStreamSupervisor {
    private static let restartDelays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4)]
    private static let silenceLimit: Duration = .seconds(10)
    private static let healthyLifetime: Duration = .seconds(30)
    private static let streamRetryInterval: Duration = .seconds(60)

    private let context: SimContext
    private let focus: FocusRegistry
    private let store: LogStore

    private(set) var rung = LogRung.down
    private var running = false
    private var stream: LineStream?
    private var lostBefore = 0
    private var generation = 0
    private var failures = 0
    private var openedAt = ContinuousClock.now
    private var startedMilliseconds = LogStreamSupervisor.wallClock()
    private var lastBackfillAt = ContinuousClock.now
    private var lastBackfillMilliseconds = LogStreamSupervisor.wallClock()
    private var emptyBackfills = 0
    private var backfilling = false
    private var tasks: [Task<Void, Never>] = []
    private var restart: Task<Void, Never>?

    init(context: SimContext, focus: FocusRegistry, store: LogStore) {
        self.context = context
        self.focus = focus
        self.store = store
    }

    func start() {
        guard !running else { return }
        running = true
        startedMilliseconds = Self.wallClock()
        lastBackfillMilliseconds = startedMilliseconds
        lastBackfillAt = .now
        open()
        let changes = focus.changes
        tasks = [
            Task { [weak self] in
                for await _ in changes { await self?.focusChanged() }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    await self?.watch()
                }
            },
        ]
    }

    func stop() {
        guard running else { return }
        running = false
        tasks.forEach { $0.cancel() }
        tasks = []
        restart?.cancel()
        restart = nil
        retire()
        move(to: .down, detail: "stopped")
    }

    private func open() {
        generation += 1
        let current = generation
        retire()
        restart?.cancel()
        restart = nil
        openedAt = .now
        let predicate = LogPredicate.make(focus: focus.executables)
        let command = context.simctl([
            "spawn", context.udid, "log", "stream", "--style", "ndjson", "--level", "debug", "--predicate", predicate,
        ])
        do {
            let opened = try context.streamer.stream(command)
            stream = opened
            move(to: .stream, detail: "log stream running")
            let store = store
            Task { [weak self] in
                let parser = LogLineParser()
                for await line in opened.lines {
                    if let record = parser.parse(line) { store.append(record) }
                }
                await self?.streamEnded(current)
            }
        } catch {
            scheduleRestart(after: "log stream did not start: \(ToolFailure(error).message)")
        }
    }

    var lostLines: Int { lostBefore + (stream?.droppedLines ?? 0) }

    private func retire() {
        guard let stream else { return }
        stream.stop()
        lostBefore += stream.droppedLines
        self.stream = nil
    }

    private func streamEnded(_ ended: Int) {
        guard running, ended == generation else { return }
        lostBefore += stream?.droppedLines ?? 0
        stream = nil
        if ContinuousClock.now - openedAt >= Self.healthyLifetime { failures = 0 }
        scheduleRestart(after: "log stream exited")
    }

    private func scheduleRestart(after detail: String) {
        guard failures < Self.restartDelays.count else {
            move(to: .show, detail: "\(detail) \(failures) times; reading with log show every \(Self.silenceLimit.milliseconds / 1000) s")
            return
        }
        let delay = Self.restartDelays[failures]
        failures += 1
        let expected = generation
        restart = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.reopen(expected)
        }
    }

    private func reopen(_ expected: Int) {
        guard running, expected == generation else { return }
        open()
    }

    private func focusChanged() async {
        guard running else { return }
        failures = 0
        open()
        try? await Task.sleep(for: .seconds(1))
        _ = await backfill()
    }

    private func watch() async {
        guard running else { return }
        let now = ContinuousClock.now
        if stream == nil, restart == nil, now - openedAt >= Self.streamRetryInterval {
            failures = Self.restartDelays.count - 1
            open()
            return
        }
        let silence = store.snapshot.lastEventAge ?? (now - openedAt)
        let patience = Self.silenceLimit * (1 << min(emptyBackfills, 2))
        guard silence >= Self.silenceLimit, now - lastBackfillAt >= patience else { return }
        guard let found = await backfill() else { return }
        guard running else { return }
        if found == 0 {
            emptyBackfills += 1
        } else {
            emptyBackfills = 0
            if stream != nil {
                failures = 0
                open()
            }
        }
    }

    private func backfill() async -> Int? {
        guard running, !backfilling else { return nil }
        backfilling = true
        defer { backfilling = false }
        let from = max(store.snapshot.newestMilliseconds ?? startedMilliseconds, lastBackfillMilliseconds - 2000)
        let ranAt = Self.wallClock()
        lastBackfillAt = .now
        let command = context.simctl([
            "spawn", context.udid, "log", "show", "--style", "ndjson", "--info", "--debug", "--start", Self.showStart(from),
            "--predicate", LogPredicate.make(focus: focus.executables),
        ])
        guard let output = try? await context.runner.run(command, deadline: .after(.seconds(30))), output.succeeded else {
            if running, stream == nil, restart == nil { move(to: .down, detail: "log stream and log show both fail") }
            return nil
        }
        lastBackfillMilliseconds = ranAt
        if running, stream == nil, restart == nil { move(to: .show, detail: "log stream is not running; reading with log show") }
        let parser = LogLineParser()
        let records = output.stdout.split(separator: UInt8(ascii: "\n")).compactMap { parser.parse(Data($0)) }
        return store.merge(records)
    }

    private func move(to next: LogRung, detail: String) {
        guard next != rung else { return }
        rung = next
        let state = switch next {
        case .stream: "up"
        case .show: "degraded"
        case .down: "down"
        }
        context.events.publish(HostEvent(EventName.engine, [
            "engine": "logs", "state": .string(state), "rung": .string(next.rawValue), "detail": .string(detail),
        ]))
    }

    private static func wallClock() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    private static func showStart(_ milliseconds: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: Double(milliseconds) / 1000))
    }
}
