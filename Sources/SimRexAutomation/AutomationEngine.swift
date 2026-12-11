import Foundation
import SimRexCore

public func makeAutomationEngine(_ context: SimContext, input: (any InputInjecting)?) -> any HostEngine & FrontmostReporting {
    AutomationEngine(context: context, input: input)
}

struct AutomationEngine: HostEngine {
    private static let startPatience = Duration.seconds(20)

    let name = RungReporter.engineName
    private let reporter: RungReporter
    private let supervisor: CompanionSupervisor
    private let ladder: BackendLadder
    private let locks: LockFileLedger
    private let stillness: Stillness
    private let tools: [any UITool]

    init(context: SimContext, input: (any InputInjecting)?) {
        let reporter = RungReporter(events: context.events)
        let supervisor = CompanionSupervisor(context: context, reporter: reporter)
        let ladder = BackendLadder(context: context, supervisor: supervisor, reporter: reporter)
        let driver = UIDriver(ladder: ladder, input: input, events: context.events, screens: ScreenCache())
        self.reporter = reporter
        self.supervisor = supervisor
        self.ladder = ladder
        self.locks = LockFileLedger(udid: context.udid, footprint: context.footprint)
        self.stillness = driver.stillness
        self.tools = [
            DescribeTool(driver: driver), WaitTool(driver: driver), TapTool(driver: driver), TypeTool(driver: driver),
            SwipeTool(driver: driver), ButtonTool(driver: driver), ScreenshotTool(driver: driver),
        ]
    }

    func start() async throws {
        await locks.open()
        try await supervisor.start()
        do { try await ladder.start(deadline: .after(Self.startPatience)) } catch {
            await ladder.stop()
            await supervisor.stop()
            await locks.sweep()
            throw error
        }
        await locks.sweep()
    }

    func stop() async {
        await ladder.stop()
        await supervisor.stop()
        reporter.report(.down, detail: "stopped")
        await locks.sweep()
    }

    func handlers() -> [String: ToolHandler] {
        let locks = locks
        var handlers: [String: ToolHandler] = [:]
        for tool in tools {
            handlers[tool.name] = { call in
                do {
                    let result = try await tool.handle(call)
                    await locks.sweep()
                    return result
                } catch {
                    await locks.sweep()
                    throw error
                }
            }
        }
        return handlers
    }

    func status() async -> JSONValue {
        let pid = await supervisor.pid, still = await stillness.quiet, quiescent = await ladder.quiet
        return [
            "rung": .string(reporter.rung.rawValue),
            "companion_pid": pid.map { JSONValue(Int($0)) } ?? .null,
            "quiet": (still ?? quiescent).map { JSONValue($0) } ?? .null,
            "settle": still != nil ? "frames" : "quiescence",
        ]
    }
}

extension AutomationEngine: FrontmostReporting {
    func frontmostApp(deadline: Deadline) async -> FrontmostApp {
        do {
            let tree = try await ladder.run(deadline, .read) { backend in try await backend.tree(TreeQuery(), deadline: deadline) }
            guard let pid = try AccessibilityDocument.parse(tree).application?.pid else { return .none }
            return .app(pid: pid)
        } catch let failure as ToolFailure {
            return AutomationFailure.isNotReady(failure) ? .none : .unknown
        } catch {
            return .unknown
        }
    }
}
