import Foundation
import SimRexCore

actor BackendLadder {
    private struct Attachment: Sendable {
        let backend: any AutomationBackend
        let epoch: Int
    }

    private static let readyPatience = Duration.seconds(12)
    private static let connectPatience = Duration.seconds(3)
    private static let promotionInterval = Duration.seconds(30)
    private static let faultLimit = 3

    enum Operation {
        case read
        case mutation

        func execute<T>(_ body: () async throws -> T, recover: (BackendFault) async throws -> Void) async throws -> T {
            switch self {
            case .mutation:
                do { return try await body() }
                catch let fault as BackendFault { throw AutomationFailure.outcomeUnknown(fault.detail) }
                catch SimRexError.timedOut(let detail) { throw AutomationFailure.outcomeUnknown("timed out: \(detail)") }
            case .read:
                var faults = 0
                while true {
                    do { return try await body() } catch let fault as BackendFault {
                        faults += 1
                        guard faults <= BackendLadder.faultLimit else { throw AutomationFailure.down("idb_companion is unreachable: \(fault.detail)") }
                        try Task.checkCancellation()
                        try await recover(fault)
                    }
                }
            }
        }
    }

    private let context: SimContext
    private let supervisor: CompanionSupervisor
    private let reporter: RungReporter
    private var grpc: GRPCBackend?
    private var active: Attachment?
    private var session: CompanionSupervisor.Session?
    private var epoch = 0
    private var pending: Task<Attachment, any Error>?
    private var watcher: Task<Void, Never>?
    private var lastPromotion = ContinuousClock.now

    init(context: SimContext, supervisor: CompanionSupervisor, reporter: RungReporter) {
        self.context = context
        self.supervisor = supervisor
        self.reporter = reporter
    }

    var quiet: Bool? { active?.backend.quiet }

    func start(deadline: Deadline) async throws {
        _ = try await attachment(deadline)
        guard watcher == nil else { return }
        let sessions = await supervisor.watch()
        watcher = Task { [weak self] in
            for await session in sessions { await self?.follow(session) }
        }
    }

    func stop() async {
        watcher?.cancel()
        watcher = nil
        pending?.cancel()
        _ = await pending?.result
        await grpc?.close()
        grpc = nil
        active = nil
        session = nil
    }

    nonisolated func run<T: Sendable>(_ deadline: Deadline, _ operation: Operation, _ body: @Sendable (any AutomationBackend) async throws -> T) async throws -> T {
        var attachment = try await attachment(deadline)
        return try await operation.execute {
            try Task.checkCancellation()
            return try await body(attachment.backend)
        } recover: { fault in
            attachment = try await recover(from: fault, on: attachment, deadline: deadline)
        }
    }

    private func attachment(_ deadline: Deadline) async throws -> Attachment {
        let current = try await supervisor.session(deadline: deadline.sooner(of: Self.readyPatience))
        if current == session, let active {
            guard active.backend.rung == .cli, lastPromotion.duration(to: .now) >= Self.promotionInterval else { return active }
        }
        return try await exclusive { try await self.attach(current) }
    }

    private func follow(_ current: CompanionSupervisor.Session) async {
        guard current != session else { return }
        _ = try? await exclusive { try await self.attach(current) }
    }

    private func recover(from fault: BackendFault, on failed: Attachment, deadline: Deadline) async throws -> Attachment {
        if case .unimplemented(let detail) = fault {
            guard failed.backend.rung == .grpc, let cli = commandLine() else {
                throw ToolFailure("automation_failed", "idb_companion does not implement this call: \(detail)",
                                  hint: "upgrade idb-companion with `brew upgrade idb-companion`, then sim_up again")
            }
            return Attachment(backend: cli, epoch: failed.epoch)
        }
        if let active, active.epoch != failed.epoch { return active }
        let patience = deadline.sooner(of: Self.readyPatience)
        return try await exclusive { try await self.repair(failed, deadline: patience) }
    }

    private func repair(_ failed: Attachment, deadline: Deadline) async throws -> Attachment {
        var current = try await supervisor.session(deadline: deadline)
        guard current == session else { return try await attach(current) }
        if let active, active.backend.rung != failed.backend.rung { return active }
        if failed.backend.rung == .grpc {
            await grpc?.close()
            grpc = nil
            if let fresh = try? await GRPCBackend.connect(socket: supervisor.socketPath, deadline: .after(Self.connectPatience)) {
                grpc = fresh
                return adopt(fresh, detail: "gRPC channel to idb_companion reopened")
            }
            current = try await supervisor.session(deadline: deadline)
            guard current == session else { return try await attach(current) }
            if let cli = commandLine() {
                return adopt(cli, detail: "gRPC to idb_companion failed; using `idb --companion`")
            }
        }
        await supervisor.recycle(current)
        return try await attach(try await supervisor.session(deadline: deadline))
    }

    private func attach(_ current: CompanionSupervisor.Session) async throws -> Attachment {
        await grpc?.close()
        grpc = nil
        active = nil
        session = current
        lastPromotion = .now
        do {
            let backend = try await GRPCBackend.connect(socket: supervisor.socketPath, deadline: .after(Self.connectPatience))
            grpc = backend
            return adopt(backend, detail: "gRPC to idb_companion (pid \(current.pid))")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let detail = (error as? BackendFault)?.detail ?? ToolFailure(error).message
            guard let cli = commandLine() else {
                reporter.report(.down, detail: "gRPC to idb_companion failed and the idb CLI is not installed: \(detail)")
                throw AutomationFailure.unavailable("gRPC to idb_companion failed (\(detail)) and the idb CLI is not installed",
                                                    hint: "install the fallback with `pip install fb-idb`, or reinstall idb-companion, then retry")
            }
            return adopt(cli, detail: "gRPC to idb_companion failed (\(detail)); using `idb --companion`")
        }
    }

    private func adopt(_ backend: any AutomationBackend, detail: String) -> Attachment {
        epoch += 1
        let attachment = Attachment(backend: backend, epoch: epoch)
        active = attachment
        reporter.report(backend.rung, detail: detail)
        return attachment
    }

    private func exclusive(_ work: @escaping @Sendable () async throws -> Attachment) async throws -> Attachment {
        if let pending { return try await pending.value }
        let task = Task { try await work() }
        pending = task
        defer { pending = nil }
        return try await task.value
    }

    private func commandLine() -> CLIBackend? {
        guard let idb = context.toolchain.idb else { return nil }
        return CLIBackend(idb: idb, socket: supervisor.socketPath, runner: context.runner, scratch: context.home.runFolder(context.udid))
    }
}
