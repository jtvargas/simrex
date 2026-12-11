import ArgumentParser
import SimRexCore

struct SimRexCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "simrex",
        abstract: "Slim iOS simulators in a Rex pane, driven by people and agents.",
        discussion: "Start with `simrex up <name>`, watch it with `simrex attach <name>`, finish with `simrex down <name>`.",
        version: SimRex.version,
        subcommands: [
            UpCommand.self, DownCommand.self, ListCommand.self, StatusCommand.self, AttachCommand.self,
            ServicesCommand.self, LogsCommand.self, CrashesCommand.self, UICommand.self, AppCommand.self, OpenCommand.self,
            CallCommand.self, ToolsCommand.self, GCCommand.self, SnapshotCommand.self, RestoreCommand.self, DoctorCommand.self,
            MCPCommand.self, RexCommand.self, PaneCommand.self, LicensesCommand.self, HostCommand.self,
        ])
}
