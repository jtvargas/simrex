import ArgumentParser
import SimRexCore

struct SimRexCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "simrex",
        abstract: "Run iOS simulators from the terminal.",
        discussion: "In a Rex pane, `simrex` opens this project's simulator. `simrex run` builds and launches your app beside the shell. Use `simrex stop` to keep data or `simrex delete` to remove it.",
        version: SimRex.version,
        subcommands: [
            RunCommand.self, InspectCommand.self, TapCommand.self, ScreenshotCommand.self, EnableCommand.self, StopCommand.self, DeleteCommand.self,
            UpCommand.self, DownCommand.self, ListCommand.self, StatusCommand.self, AttachCommand.self,
            ServicesCommand.self, LogsCommand.self, CrashesCommand.self, UICommand.self, AppCommand.self, OpenCommand.self,
            CallCommand.self, ToolsCommand.self, GCCommand.self, SnapshotCommand.self, RestoreCommand.self, DoctorCommand.self,
            MCPCommand.self, RexCommand.self, PaneCommand.self, LicensesCommand.self, HostCommand.self,
        ])
}
