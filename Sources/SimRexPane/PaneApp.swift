import AppKit
import SimRexCore
import SimRexHost

public struct PaneOptions: Sendable {
    public var sim: String?
    public var up: JSONValue

    public init(sim: String?, up: JSONValue) {
        self.sim = sim
        self.up = up
    }
}

public enum PaneApp {
    @MainActor private static var session: PaneCoordinator?

    @MainActor
    public static func run(_ options: PaneOptions, home: Home, toolchain: Toolchain, dispatcher: ToolDispatcher) -> Never {
        let terminal = PaneTerminal()
        do {
            try terminal.open()
        } catch {
            let failure = ToolFailure(error)
            FileHandle.standardError.write(Data("simrex attach: \(failure.message)\n  → \(failure.hint ?? "run it in a terminal")\n".utf8))
            exit(1)
        }
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let coordinator = PaneCoordinator(options: options, home: home, toolchain: toolchain, dispatcher: dispatcher, terminal: terminal)
        session = coordinator
        coordinator.start()
        application.run()
        coordinator.leave(code: 0, clearingResume: false)
    }
}
