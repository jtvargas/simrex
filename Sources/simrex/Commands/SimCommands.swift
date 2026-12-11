import ArgumentParser
import Foundation
import SimRexCore

struct SimShape: ParsableArguments {
    @Option(help: "Device model, for example \"iPhone 18 Pro\" (the default).")
    var device: String?

    @Option(help: "Runtime, for example \"iOS 27.2\" (default: the newest installed iOS).")
    var os: String?

    @Option(help: "Service profile: slim (default), stock, or a profile saved in SimRex home.")
    var profile: String?

    @Option(help: "Features that must work, comma separated, for example push,storekit.")
    var requires: [String] = []

    @Flag(help: "Shut it down with its data when closed or idle, instead of deleting it.")
    var keep = false

    func arguments(name: String?) -> JSONValue {
        let features = requires.flatMap { $0.split(separator: ",") }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return .fields([
            "name": name.map(JSONValue.string), "device": device.map(JSONValue.string), "os": os.map(JSONValue.string),
            "profile": profile.map(JSONValue.string), "requires": features.isEmpty ? nil : JSONValue(features),
            "policy": keep ? .string(Policy.keep.rawValue) : nil,
        ])
    }
}

enum FreshName {
    static func make() -> String { "sim-" + UUID().uuidString.prefix(6).lowercased() }
}

struct UpCommand: AsyncParsableCommand {
    private enum Outcome {
        case started(JSONValue)
        case kept(running: Bool)
        case unwanted
    }

    static let configuration = CommandConfiguration(commandName: "up", abstract: "Start a slim simulator, or boot the one that already has this name.")

    @Argument(help: "Name to give it; an existing simulator of that name is reused.")
    var name: String?

    @OptionGroup var shape: SimShape

    @Option(help: "Minutes without any client or call before it is deleted or shut down (default 30).")
    var idleMinutes: Int?

    @OptionGroup var output: OutputOptions

    func run() async throws {
        let name = name ?? FreshName.make()
        let arguments = shape.arguments(name: name).merging(.fields(["idle_minutes": idleMinutes.map { JSONValue($0) }]))
        let outcome = try await Ticker.during(output.json ? nil : "starting \(name)") {
            try await Composition.withClient { client -> Outcome in
                let existed = (try? await client.fleet.resolve(name)) != nil
                Interrupt.arm(.finish(
                    notice: existed
                        ? "interrupted · \(name) existed before this command and is kept; letting it finish starting (Ctrl-C again stops now)"
                        : "interrupted · removing \(name), which this command started (Ctrl-C again stops now and leaves it)",
                    stopped: ["stopped · \(name) may be left half started", Next.line("simrex down \(name)")].joined(separator: "\n")))
                var running = true
                do {
                    let result = try await client.tools.call("sim_up", arguments: arguments, reason: nil)
                    guard Interrupt.received else { return .started(result) }
                } catch where Interrupt.received {
                    running = false
                }
                return existed ? .kept(running: running) : .unwanted
            }
        }
        switch outcome {
        case .started(let result):
            output.show(result, text: UpFormat.text)
        case .kept(let running):
            StandardError.line([running ? "\(name) is running" : "\(name) did not finish starting", Next.line("simrex status \(name)")].joined(separator: "\n"))
            throw ExitCode(Interrupt.exitCode)
        case .unwanted:
            let removed = try await Ticker.during(output.json ? nil : "removing \(name)") {
                try await Composition.withClient { try await $0.tools.call("sim_down", arguments: ["sim": .string(name), "policy": "delete"], reason: nil) }
            }
            StandardError.line(DownFormat.text(removed, sim: name))
            throw ExitCode(Interrupt.exitCode)
        }
    }
}

struct DownCommand: ToolCommand {
    enum Choice: String, EnumerableFlag {
        case delete
        case keep

        static func help(for value: Choice) -> ArgumentHelp? {
            value == .delete ? "Delete it and every trace of it." : "Shut it down and keep its data."
        }
    }

    static let configuration = CommandConfiguration(
        commandName: "down", abstract: "Shut a simulator down; by default its own policy decides whether it is deleted or kept.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @Flag var choice: Choice?

    @OptionGroup var output: OutputOptions

    var waiting: String? { "stopping \(sim)" }

    var interruption: Interrupt.Reaction? {
        .stop(["interrupted · \(sim) may be partly shut down or deleted", Next.line("simrex down \(sim)")].joined(separator: "\n"))
    }

    func request() -> ToolRequest {
        ToolRequest("sim_down", .fields(["sim": .string(sim), "policy": choice.map { .string($0.rawValue) }]))
    }

    func text(_ result: JSONValue) -> String { DownFormat.text(result, sim: sim) }
}

struct ListCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List simulators with their state, policy and size.")

    @Flag(help: "Include the warm spare.")
    var all = false

    @Flag(help: "Print the JSON array of items the Rex picker shows.")
    var rex = false

    @OptionGroup var output: OutputOptions

    func run() async throws {
        let (includeSpares, picker) = (all, rex)
        let listing = try await Composition.withClient { client -> JSONValue in
            guard !picker else { return ["sims": .array(RecordRows.running(try await client.fleet.list(includeSpares: false), hosts: client.hosts))] }
            return try await client.tools.call("sim_list", arguments: includeSpares ? ["spares": true] : .emptyObject, reason: nil)
        }
        if rex {
            print(RexPickFormat.items(listing, freshName: FreshName.make()).serialized)
        } else {
            output.show(listing) { ListFormat.text($0, now: Date()) }
        }
    }
}

struct StatusCommand: ToolCommand {
    static let configuration = CommandConfiguration(commandName: "status", abstract: "State of one simulator: engines, services, screen and clients.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @OptionGroup var output: OutputOptions

    func request() -> ToolRequest { ToolRequest("sim_status", ["sim": .string(sim)]) }

    func text(_ result: JSONValue) -> String { StatusFormat.text(result) }

    func run() async throws {
        let sim = sim
        let result = try await Ticker.during(output.json ? nil : Waiting.label(for: sim)) {
            try await Composition.withClient { client -> JSONValue in
                let record = try await client.resolve(sim)
                guard record.phase == .kept else { return try await client.tools.call("sim_status", arguments: ["sim": .string(record.udid)], reason: nil) }
                return ["sim": .string(record.udid), "name": .string(record.name), "state": .string(StatusFormat.shutDown),
                        "policy": .string(record.policy.rawValue), "idle_minutes": JSONValue(record.idleSeconds / 60)]
            }
        }
        output.show(result, text: text)
    }
}

struct OpenCommand: ToolCommand {
    static let configuration = CommandConfiguration(commandName: "open", abstract: "Open a URL in a simulator: a web page, a universal link or a custom scheme.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @Argument(help: "URL to open.")
    var url: String

    @OptionGroup var output: OutputOptions

    func request() -> ToolRequest { ToolRequest("device_open_url", ["sim": .string(sim), "url": .string(url)]) }

    func text(_ result: JSONValue) -> String { AppFormat.opened(url) }
}
