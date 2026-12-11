import ArgumentParser
import SimRexCore

struct ProjectOptions: ParsableArguments {
    @Option(help: "Simulator name or UDID. Defaults to this project's simulator.")
    var sim: String?

    func resolve() async throws -> String { try await ProjectTarget.resolve(sim) }
}

struct InspectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "inspect", abstract: "Show labels, identifiers and positions on the current screen.")

    @OptionGroup var target: ProjectOptions
    @OptionGroup var query: ScreenQuery
    @OptionGroup var output: OutputOptions

    func run() async throws {
        let sim = try await target.resolve()
        try await query.request(sim: sim).perform(output) { UIFormat.described($0, sim: sim) }
    }
}

struct TapCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "tap", abstract: "Tap by label, e.g. simrex tap Login, or by --id.")

    @Argument(help: "Visible text of the control.") var label: String?
    @Option(help: "Accessibility identifier instead of a label.") var id: String?
    @Option(help: "How long to wait for the control (default 3000 ms).") var timeoutMs: Int?
    @OptionGroup var target: ProjectOptions
    @OptionGroup var reason: ReasonOption
    @OptionGroup var output: OutputOptions

    func validate() throws {
        guard (label == nil) != (id == nil) else { throw ValidationError("Use simrex tap <label> or simrex tap --id <identifier>.") }
    }

    func run() async throws {
        let args = JSONValue.fields(["sim": .string(try await target.resolve()), "label": label.map(JSONValue.string),
                                     "id": id.map(JSONValue.string), "timeout_ms": timeoutMs.map { JSONValue($0) }])
        try await ToolRequest("ui_tap", args, reason: reason.reason).perform(output, text: UIFormat.tapped)
    }
}

struct ScreenshotCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "screenshot", abstract: "Save the current screen to a file.")

    @OptionGroup var target: ProjectOptions
    @OptionGroup var capture: CaptureOptions

    func run() async throws { try await capture.save(sim: target.resolve()) }
}

struct EnableCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "enable", abstract: "Enable and check features, e.g. simrex enable push storekit.")

    @Argument(help: "One or more features.") var features: [String]
    @Flag(help: "Keep the selection after a reboot.") var persist = false
    @OptionGroup var target: ProjectOptions
    @OptionGroup var reason: ReasonOption
    @OptionGroup var output: OutputOptions

    func run() async throws {
        let sim = try await target.resolve()
        let args: JSONValue = ["sim": .string(sim), "features": JSONValue(features), "persist": .bool(persist)]
        try await ToolRequest("services_require", args, reason: reason.reason).perform(output) { ServicesFormat.required($0, sim: sim) }
    }
}

struct StopOptions: ParsableArguments {
    @Argument(help: "Simulator name or UDID. Defaults to this project's simulator.") var sim: String?
    @OptionGroup var output: OutputOptions

    func stop(keepingData: Bool) async throws {
        let udid = try await ProjectTarget.resolve(sim)
        let args: JSONValue = ["sim": .string(udid), "policy": keepingData ? "keep" : "delete"]
        Interrupt.arm(.stop("interrupted · check simrex list before continuing"))
        try await ToolRequest("sim_down", args).perform(output, waiting: keepingData ? "stopping" : "deleting") {
            DownFormat.text($0, sim: sim ?? udid)
        }
    }
}

struct StopCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "stop", abstract: "Shut down the simulator and keep its apps and data.")
    @OptionGroup var options: StopOptions
    func run() async throws { try await options.stop(keepingData: true) }
}

struct DeleteCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "delete", abstract: "Permanently remove the simulator and its data.")
    @OptionGroup var options: StopOptions
    func run() async throws { try await options.stop(keepingData: false) }
}
