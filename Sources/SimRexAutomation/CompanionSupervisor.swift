import Darwin
import Foundation
import SimRexCore

actor CompanionSupervisor {
    struct Session: Sendable, Equatable {
        let pid: Int32
        let generation: Int
    }

    private enum Phase {
        case idle
        case launching
        case ready(Session)
        case restarting
        case failed(String)
    }

    private struct Run {
        let detail: String
        let ready: Duration
    }

    private static let readyTimeout = Duration.seconds(10)
    private static let stopGrace = Duration.seconds(2)
    private static let socketPathLimit = 103

    nonisolated let socketPath: String
    private let context: SimContext
    private let reporter: RungReporter
    private var phase = Phase.idle
    private var stopping = false
    private var generation = 0
    private var live: LineStream?
    private var loop: Task<Void, Never>?
    private var pause: Task<Void, Never>?
    private var waiters: [UUID: CheckedContinuation<Session, any Error>] = [:]
    private var watcher: AsyncStream<Session>.Continuation?

    init(context: SimContext, reporter: RungReporter) {
        self.context = context
        self.reporter = reporter
        self.socketPath = context.home.companionSocket(context.udid).path
    }

    var pid: Int32? {
        if case .ready(let session) = phase { session.pid } else { nil }
    }

    func start() throws {
        guard loop == nil else { return }
        let executable = try executable()
        try prepareFolders()
        stopping = false
        launchLoop(executable, backoff: RestartBackoff())
    }

    func session(deadline: Deadline) async throws -> Session {
        switch phase {
        case .ready(let session): return session
        case .idle:
            _ = try executable()
            throw AutomationFailure.down("idb_companion is not running")
        case .failed(let detail):
            guard !stopping, let executable = context.toolchain.idbCompanion else { throw AutomationFailure.down(detail) }
            launchLoop(executable, backoff: .exhausted)
        case .launching, .restarting: break
        }
        let id = UUID()
        let expiry = Task { [weak self] in
            guard (try? await Task.sleep(for: deadline.remaining)) != nil else { return }
            await self?.expire(id)
        }
        defer { expiry.cancel() }
        return try await withCheckedThrowingContinuation { waiters[id] = $0 }
    }

    func watch() -> AsyncStream<Session> {
        watcher?.finish()
        let (sessions, continuation) = AsyncStream.makeStream(of: Session.self, bufferingPolicy: .bufferingNewest(1))
        watcher = continuation
        if case .ready(let session) = phase { continuation.yield(session) }
        return sessions
    }

    func recycle(_ session: Session) {
        guard case .ready(let current) = phase, current == session, let live, live.isRunning else { return }
        phase = .launching
        kill(live.processIdentifier, SIGTERM)
    }

    func stop() async {
        guard !stopping, let loop else { return }
        stopping = true
        pause?.cancel()
        var killer: Task<Void, Never>?
        if let live, live.isRunning {
            let pid = live.processIdentifier
            kill(pid, SIGTERM)
            killer = Task {
                guard (try? await Task.sleep(for: Self.stopGrace)) != nil else { return }
                if live.isRunning { kill(pid, SIGKILL) }
            }
        }
        await loop.value
        killer?.cancel()
        self.loop = nil
        phase = .idle
        resumeWaiters(throwing: AutomationFailure.down("idb_companion was stopped"))
        try? FileManager.default.removeIfPresent(socketPath)
        try? FileManager.default.removeItem(at: pidFile)
        watcher?.finish()
        watcher = nil
    }

    private func launchLoop(_ executable: String, backoff: RestartBackoff) {
        phase = .launching
        loop = Task { await self.supervise(executable, backoff: backoff) }
    }

    private func supervise(_ executable: String, backoff initial: RestartBackoff) async {
        var backoff = initial
        await stopStale()
        while !stopping {
            let run = await runOnce(executable)
            if stopping { return }
            guard let delay = backoff.next(afterRunning: run.ready) else {
                phase = .failed(run.detail)
                reporter.report(.down, detail: "\(run.detail); restarts exhausted")
                resumeWaiters(throwing: AutomationFailure.down(run.detail))
                return
            }
            phase = .restarting
            reporter.report(.down, detail: "\(run.detail); restarting in \(delay.seconds) s", recovering: true)
            let pause = Task { _ = try? await Task.sleep(for: delay) }
            self.pause = pause
            await pause.value
        }
    }

    private func runOnce(_ executable: String) async -> Run {
        let stream: LineStream
        do { stream = try context.streamer.stream(command(executable)) } catch {
            return Run(detail: ToolFailure(error).message, ready: .zero)
        }
        live = stream
        try? String(stream.processIdentifier).write(to: pidFile, atomically: true, encoding: .utf8)
        phase = .launching
        let pid = stream.processIdentifier
        let watchdog = Task {
            guard (try? await Task.sleep(for: Self.readyTimeout)) != nil else { return }
            if stream.isRunning { kill(pid, SIGTERM) }
        }
        var readyAt: ContinuousClock.Instant?
        for await line in stream.lines where readyAt == nil && Self.announcesSocket(line) {
            watchdog.cancel()
            readyAt = .now
            generation += 1
            let session = Session(pid: pid, generation: generation)
            phase = .ready(session)
            for waiter in waiters.values { waiter.resume(returning: session) }
            waiters.removeAll()
            watcher?.yield(session)
        }
        watchdog.cancel()
        live = nil
        guard let readyAt else {
            return Run(detail: "idb_companion exited before it was ready (log: \(logPath))", ready: .zero)
        }
        return Run(detail: "idb_companion (pid \(pid)) exited", ready: readyAt.duration(to: .now))
    }

    private func expire(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume(throwing: AutomationFailure.down("idb_companion did not become ready in time (log: \(logPath))"))
    }

    private func resumeWaiters(throwing failure: ToolFailure) {
        for waiter in waiters.values { waiter.resume(throwing: failure) }
        waiters.removeAll()
    }

    private var pidFile: URL {
        context.home.runFolder(context.udid).appendingPathComponent("companion.pid")
    }

    private func stopStale() async {
        guard let recorded = try? String(contentsOf: pidFile, encoding: .utf8), let pid = Int32(recorded.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1,
              let listing = try? await context.runner.run(Command("/bin/ps", ["-p", String(pid), "-o", "command="]), deadline: .after(Self.stopGrace)),
              listing.text.contains("idb_companion"), listing.text.contains(context.udid) else { return }
        kill(pid, SIGTERM)
        let limit = Deadline.after(Self.stopGrace)
        while kill(pid, 0) == 0, !limit.expired { try? await Task.sleep(for: .milliseconds(50)) }
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }

    private var logPath: String {
        context.home.logFolder(context.udid).appendingPathComponent("companion.log").path
    }

    private func executable() throws -> String {
        guard let executable = context.toolchain.idbCompanion else {
            throw AutomationFailure.unavailable("idb_companion is not installed", hint: "run `brew install facebook/fb/idb-companion`, then sim_up again")
        }
        guard socketPath.utf8.count <= Self.socketPathLimit, !socketPath.contains(":") else {
            throw AutomationFailure.unavailable(
                "the companion socket path \(socketPath) is longer than \(Self.socketPathLimit) bytes or contains a colon",
                hint: "set SIMREX_HOME to a shorter path without colons, then sim_up again")
        }
        return executable
    }

    private func prepareFolders() throws {
        let home = context.home, udid = context.udid
        for folder in [home.runFolder(udid), home.companionTemp(udid), home.logFolder(udid)] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    private func command(_ executable: String) -> Command {
        var environment = ProcessInfo.processInfo.environment
        environment["IDB_COMPANION_TMPDIR"] = context.home.companionTemp(context.udid).path
        return Command(executable, [
            "--udid", context.udid, "--device-set-path", context.record.setPath, "--only", "simulator",
            "--grpc-domain-sock", socketPath, "--log-file-path", logPath, "--log-level", "info", "--terminate-offline", "1",
        ], environment: environment)
    }

    private static func announcesSocket(_ line: String) -> Bool {
        (try? JSONValue.parse(line))?["grpc_path"].stringValue != nil
    }
}
