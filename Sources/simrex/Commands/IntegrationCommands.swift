import ArgumentParser
import Foundation
import SimRexCore
import SimRexMCP
import SimRexRex

struct MCPCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Serve the tools to an agent over stdio (Model Context Protocol); --print-config shows how to register it.")

    @Flag(help: "Print the commands and files that register this server with Claude Code and Codex.")
    var printConfig = false

    func run() async throws {
        let client = try await Composition.client(.mcp)
        guard !printConfig else { return print(MCPRegistration.guide(binaryPath: client.toolchain.selfPath)) }
        let server = MCPServer(dispatcher: client.tools, tools: ToolCatalog.all)
        let signals = SignalTrap([SIGTERM, SIGINT, SIGHUP]) { number in
            Task {
                await server.stop()
                await client.dispatcher.close()
                Foundation.exit(128 + number)
            }
        }
        await server.run()
        await client.dispatcher.close()
        withExtendedLifetime(signals) {}
    }
}

struct RexCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rex",
        abstract: "Add SimRex actions and keys to Rex, remove them, or see whether they are there.",
        subcommands: [RexInstall.self, RexUninstall.self, RexStatus.self])
}

struct RexInstall: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "install", abstract: "Write simrex.lua, load it from Rex's init.lua, and reload Rex.")

    @OptionGroup var output: OutputOptions

    func run() async throws {
        let result = try await Composition.withClient { try await $0.rexInstaller.install() }
        output.show(result, text: RexFormat.installed)
    }
}

struct RexUninstall: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "uninstall", abstract: "Remove the loader line and simrex.lua, and reload Rex.")

    @OptionGroup var output: OutputOptions

    func run() async throws {
        let result = try await Composition.withClient { try await $0.rexInstaller.uninstall() }
        output.show(result, text: RexFormat.uninstalled)
    }
}

struct RexStatus: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "status", abstract: "Say whether Rex loads simrex.lua.")

    @OptionGroup var output: OutputOptions

    func run() async throws {
        let result = try await Composition.withClient { client -> JSONValue in
            let installer = client.rexInstaller
            return ["installed": .bool(installer.isInstalled), "rex": JSONValue(client.toolchain.rex), "lua": .string(installer.luaFile.path),
                    "config": .string(installer.configFile.path), "line": .string(installer.loaderLine)]
        }
        output.show(result, text: RexFormat.status)
    }
}

struct PaneCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "pane", abstract: "Control an open SimRex pane from outside it.", subcommands: [PaneServices.self])
}

struct PaneServices: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "services", abstract: "Show or hide the services view of a SimRex pane.")

    @Flag(help: "Switch between the screen and the services view.")
    var toggle = false

    @Option(help: "Rex block id of the pane.")
    var block: String

    @OptionGroup var output: OutputOptions

    func validate() throws {
        guard toggle else { throw ValidationError("pass --toggle; it is the only thing this command does") }
    }

    func run() throws {
        try PaneRegistry(home: Home.resolve()).toggleServices(block: block)
        output.show(["block": .string(block), "toggled": true]) { _ in "toggled the services view of \(block)" }
    }
}

struct LicensesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "licenses", abstract: "Print the SimRex licence and third-party notices and licences.")

    @OptionGroup var output: OutputOptions

    func run() {
        output.show(LicensesFormat.json(LicenseTexts.documents), text: LicensesFormat.text)
    }
}
