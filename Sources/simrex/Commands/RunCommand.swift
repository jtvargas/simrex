import ArgumentParser
import Foundation
import SimRexCore

struct RunCommand: AsyncParsableCommand, SimScoped {
    static let configuration = CommandConfiguration(
        commandName: "run", abstract: "Build and launch this project's iOS app on a simulator.",
        discussion: "Reuses the project's simulator and opens a neighboring Rex pane without taking focus. If several app schemes are available, choose one interactively or pass --scheme.")

    @Option(help: "Existing simulator name or UDID instead of the project default.")
    var sim: String?

    @Option(help: "Xcode scheme to build instead of the remembered or detected scheme.")
    var scheme: String?

    @Option(help: "Folder containing the Xcode project or workspace.")
    var directory: String?

    @Option(help: "Path to the .xcodeproj, relative to --directory or absolute.")
    var project: String?

    @Option(help: "Path to the .xcworkspace, relative to --directory or absolute.")
    var workspace: String?

    @Option(name: .customLong("configuration"), help: "Build configuration.")
    var buildConfiguration = "Debug"

    @Flag(help: "Start a new simulator without reusing any existing one.")
    var fresh = false

    @Flag(help: "Do not open a simulator pane.")
    var headless = false

    @OptionGroup var shape: SimShape
    @OptionGroup var reason: ReasonOption
    @OptionGroup var output: OutputOptions

    var hintSim: String? { sim }

    func run() async throws {
        guard !fresh || sim == nil else {
            throw ToolFailure("invalid", "--fresh cannot reuse --sim", hint: "choose --fresh for a new simulator or --sim <UDID> for an existing one")
        }
        let target = try ProjectTarget.discover(directory: directory, project: project, workspace: workspace)
        let result = try await Composition.withClient(subscribe: output.json ? [] : [EventName.note]) { client in
            let preferences = RunSelection.preferences(in: client.home, root: target.root)
            let previous = try? AtomicFile.read(json: RunSelection.self, from: preferences)
            let selection = try await RunSelection.resolve(target: target, requested: scheme, configuration: buildConfiguration,
                                                           previous: previous, client: client, json: output.json)
            let up = try await start(target: target, client: client)
            do {
                var result = try await launch(selection, up: up, client: client)
                guard !Interrupt.received else { throw CancellationError() }
                if previous != selection {
                    do { try AtomicFile.write(json: selection, to: preferences) }
                    catch { result["selection_warning"] = .string("could not remember \(selection.scheme): \(error.localizedDescription)") }
                }
                return result
            } catch where Interrupt.received {
                try await interrupted(up)
            } catch var failure as ToolFailure {
                if let udid = up["sim"].stringValue {
                    let next = "simrex status \(udid)"
                    failure.hint = [failure.hint, "check the simulator with \(next)"].compactMap { $0 }.joined(separator: "; ")
                }
                throw failure
            }
        }
        try output.finish(result, tool: "app_build_run", text: Self.text)
    }

    private func start(target: ProjectTarget, client: Client) async throws -> JSONValue {
        let handle: String?
        if let sim { handle = try await client.resolve(sim).udid }
        else { handle = fresh ? FreshName.make() : nil }
        var arguments = shape.arguments(name: handle)
        arguments["project"] = .string(target.root.path)
        Interrupt.arm(.finish(notice: "interrupted · finishing simulator startup to check ownership before cleanup",
                              stopped: "stopped · run simrex list to check what remains"))
        do {
            return try await Ticker.during(output.json ? nil : "starting simulator for \(target.root.lastPathComponent)") {
                try await client.tools.call("sim_up", arguments: arguments, reason: nil)
            }
        } catch where Interrupt.received {
            throw ExitCode(Interrupt.exitCode)
        } catch var failure as ToolFailure where failure.code == "ambiguous_sim" {
            failure.hint = "run simrex list and choose simrex run --sim <UDID> or use simrex run --fresh"
            throw failure
        }
    }

    private func launch(_ selection: RunSelection, up: JSONValue, client: Client) async throws -> JSONValue {
        Interrupt.arm(.cancel(aftermath: "interrupted · cancelled \(selection.scheme)"))
        guard !Interrupt.received else { throw CancellationError() }
        guard let udid = up["sim"].stringValue else {
            throw ToolFailure("protocol", "sim_up returned no simulator handle", hint: "run simrex list to check the simulator")
        }
        let arguments: JSONValue = ["sim": .string(udid), "scheme": .string(selection.scheme), "configuration": .string(buildConfiguration),
                                    selection.kind: .string(selection.container.path)]
        var details = arguments
        if !headless, ProcessInfo.processInfo.environment["REX_BLOCK"]?.isEmpty == false {
            do {
                details["pane"] = try await Ticker.during(output.json ? nil : "opening simulator pane") {
                    try await client.tools.call("pane_open", arguments: ["sim": .string(udid), "split": "right", "focus": false], reason: nil)
                }
            } catch where !Interrupt.received {
                details["pane_warning"] = .string("could not open the pane: \(ToolFailure(error).message); use simrex attach \(udid) to watch")
            }
        }
        try Task.checkCancellation()
        let built = try await Ticker.during(output.json ? nil : selection.scheme) {
            try await client.tools.call("app_build_run", arguments: arguments, reason: reason.reason)
        }
        for key in ["name", "acquired", "generation", "device", "os", "policy", "log_cursor", "warning"] where !up[key].isNull {
            details[key] = up[key]
        }
        return details.merging(built)
    }

    private func interrupted(_ up: JSONValue) async throws -> Never {
        Interrupt.arm(.finish(notice: "interrupted", stopped: "stopped · run simrex list to check what remains"))
        if !shape.keep, up["acquired"].boolValue == true, let removed = try await UpCommand.cleanup(up) {
            StandardError.line(DownFormat.text(removed, sim: up["name"].stringValue ?? "simulator"))
        } else if let udid = up["sim"].stringValue {
            StandardError.line("interrupted · simulator retained · simrex status \(udid)")
        }
        throw ExitCode(Interrupt.exitCode)
    }

    private static func text(_ result: JSONValue) -> String {
        let sim = result["name"].stringValue ?? result["sim"].stringValue ?? "simulator"
        let scheme = result["scheme"].stringValue ?? "app"
        var lines = ["\(scheme) · \(sim)"]
        for key in ["warning", "pane_warning", "selection_warning"] {
            if let warning = result[key].stringValue { lines.append(warning) }
        }
        if result["pane"]["hidden"].boolValue == true { lines.append("the simulator pane is open but hidden in Rex") }
        lines.append(AppFormat.built(result, sim: sim, showPath: false))
        return lines.joined(separator: "\n")
    }
}
