import ArgumentParser
import Foundation
import SimRexCore

struct AppCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "app",
        abstract: "Install, launch, terminate, list, or build and run apps.",
        usage: "simrex app <sim> <action> [options]",
        subcommands: [AppInstall.self, AppLaunch.self, AppTerminate.self, AppList.self, AppRun.self])
}

struct AppInstall: ToolCommand {
    static let configuration = CommandConfiguration(commandName: "install", abstract: "Install a built .app bundle.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @Argument(help: "Path to the .app bundle.")
    var path: String

    @OptionGroup var output: OutputOptions

    var waiting: String? { "installing \(URL(fileURLWithPath: path).lastPathComponent)" }

    func request() -> ToolRequest {
        ToolRequest("app_install", ["sim": .string(sim), "path": .string(URL(fileURLWithPath: path).standardizedFileURL.path)])
    }

    func text(_ result: JSONValue) -> String { AppFormat.installed(result, sim: sim) }
}

struct AppLaunch: ToolCommand {
    static let configuration = CommandConfiguration(commandName: "launch", abstract: "Launch an installed app; its log lines become what `simrex logs` shows.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @Argument(help: "Bundle identifier.")
    var bundleID: String

    @Argument(help: "Launch arguments for the app.")
    var arguments: [String] = []

    @Option(help: "Environment variable for the app, as KEY=VALUE; repeat for more.")
    var env: [String] = []

    @Flag(help: "Terminate a running instance first.")
    var relaunch = false

    @OptionGroup var reason: ReasonOption

    @OptionGroup var output: OutputOptions

    func validate() throws {
        _ = try request()
    }

    func request() throws -> ToolRequest {
        var environment: [String: JSONValue] = [:]
        for pair in env {
            guard let equals = pair.firstIndex(of: "="), equals != pair.startIndex else {
                throw ValidationError("--env takes KEY=VALUE, not '\(pair)'")
            }
            environment[String(pair[..<equals])] = .string(String(pair[pair.index(after: equals)...]))
        }
        return ToolRequest("app_launch", .fields([
            "sim": .string(sim), "bundle_id": .string(bundleID), "args": arguments.isEmpty ? nil : JSONValue(arguments),
            "env": environment.isEmpty ? nil : .object(environment), "relaunch": relaunch ? true : nil,
        ]), reason: reason.reason)
    }

    func text(_ result: JSONValue) -> String { AppFormat.launched(result, sim: sim) }
}

struct AppTerminate: ToolCommand {
    static let configuration = CommandConfiguration(commandName: "terminate", abstract: "Terminate a running app; succeeds when it is not running.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @Argument(help: "Bundle identifier.")
    var bundleID: String

    @OptionGroup var output: OutputOptions

    func request() -> ToolRequest { ToolRequest("app_terminate", ["sim": .string(sim), "bundle_id": .string(bundleID)]) }

    func text(_ result: JSONValue) -> String { AppFormat.terminated(result, bundle: bundleID) }
}

struct AppList: ToolCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List installed apps and whether each is running.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @Flag(help: "Include Apple's built-in apps.")
    var system = false

    @OptionGroup var output: OutputOptions

    func request() -> ToolRequest { ToolRequest("app_list", .fields(["sim": .string(sim), "include_system": system ? true : nil])) }

    func text(_ result: JSONValue) -> String { AppFormat.listed(result, sim: sim) }
}

struct AppRun: ToolCommand {
    static let configuration = CommandConfiguration(
        commandName: "run", abstract: "Build an Xcode scheme for the simulator, install it and launch it. Looks in the current folder unless told where.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @Argument(help: "Scheme to build.")
    var scheme: String

    @Option(help: "Path to the .xcodeproj.")
    var project: String?

    @Option(help: "Path to the .xcworkspace.")
    var workspace: String?

    @Option(help: "Folder to look in (default: the current folder).")
    var directory: String?

    @Option(help: "Build configuration (default Debug).")
    var configuration: String?

    @OptionGroup var reason: ReasonOption

    @OptionGroup var output: OutputOptions

    var waiting: String? { "building \(scheme)" }

    var interruption: Interrupt.Reaction? {
        .cancel(aftermath: ["interrupted · the build of \(scheme) was cancelled", Next.line("simrex app \(sim) run \(scheme)")].joined(separator: "\n"))
    }

    func request() -> ToolRequest {
        ToolRequest("app_build_run", .fields([
            "sim": .string(sim), "scheme": .string(scheme), "project": project.map(Self.absolute), "workspace": workspace.map(Self.absolute),
            "directory": directory.map(Self.absolute), "configuration": configuration.map(JSONValue.string),
        ]), reason: reason.reason)
    }

    func text(_ result: JSONValue) -> String { AppFormat.built(result, sim: sim) }

    private static func absolute(_ path: String) -> JSONValue {
        .string(URL(fileURLWithPath: path).standardizedFileURL.path)
    }
}
