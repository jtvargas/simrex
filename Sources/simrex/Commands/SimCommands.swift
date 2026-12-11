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
    static func make() -> String { "sim-" + String(UInt64.random(in: .min ... .max), radix: 36) }
}

struct UpCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "up", abstract: "Start a slim simulator, or boot the one that already has this name.")

    @Argument(help: "Name to give it; an existing simulator of that name is reused.")
    var name: String?

    @OptionGroup var shape: SimShape

    @Option(help: "Minutes without any client or call before it is deleted or shut down (default 30).")
    var idleMinutes: Int?

    @OptionGroup var output: OutputOptions

    func run() async throws {
        let project = try ProjectTarget.discover().root.path
        let arguments = shape.arguments(name: name ?? FreshName.make()).merging(.fields(["idle_minutes": idleMinutes.map { JSONValue($0) }, "project": .string(project)]))
        Interrupt.arm(.finish(notice: "interrupted · waiting to remove only a newly acquired simulator",
                              stopped: "stopped · check simrex list for unfinished starts"))
        let result = try await Ticker.during(output.json ? nil : "starting \(name ?? "simulator")") {
            try await Composition.withClient { try await $0.tools.call("sim_up", arguments: arguments, reason: nil) }
        }
        if Interrupt.received {
            if !shape.keep, let removed = try await Self.cleanup(result) {
                StandardError.line(DownFormat.text(removed, sim: result["name"].stringValue ?? "simulator"))
            } else {
                StandardError.line("kept \(result["name"].stringValue ?? "the simulator")")
            }
            throw ExitCode(Interrupt.exitCode)
        }
        try output.finish(result, tool: "sim_up", text: UpFormat.text)
    }

    static func cleanup(_ result: JSONValue) async throws -> JSONValue? {
        guard result["acquired"] == true, let udid = result["sim"].stringValue, let generation = result["generation"].stringValue else { return nil }
        return try await Task.detached {
            let args: JSONValue = ["sim": .string(udid), "generation": .string(generation), "policy": "delete"]
            let removed = try await Composition.withClient { try await $0.tools.call("sim_down", arguments: args, reason: nil) }
            if let failure = ToolOutcome.failure("sim_down", in: removed) { throw failure }
            return removed
        }.value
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

    @Option(help: "Require the generation from up --json; use the exact simulator UDID.")
    var generation: String?

    @OptionGroup var output: OutputOptions

    var waiting: String? { "stopping \(sim)" }

    var interruption: Interrupt.Reaction? {
        .stop(["interrupted · \(sim) may be partly shut down or deleted", Next.line("simrex down \(sim)")].joined(separator: "\n"))
    }

    func request() -> ToolRequest {
        ToolRequest("sim_down", .fields(["sim": .string(sim), "policy": choice.map { .string($0.rawValue) }, "generation": generation.map(JSONValue.string)]))
    }

    func text(_ result: JSONValue) -> String { DownFormat.text(result, sim: sim) }
}

struct ListCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List simulators with their state, policy and size.")

    @Flag(help: "Include the warm spare.")
    var all = false

    @Flag(help: "Measure disk use instead of showing cached sizes.")
    var sizes = false

    @Flag(help: "Print the JSON array of items the Rex picker shows.")
    var rex = false

    @OptionGroup var output: OutputOptions

    func run() async throws {
        let (includeSpares, picker) = (all, rex)
        let listing = try await Composition.withClient { client -> JSONValue in
            guard !picker else { return ["sims": .array(RecordRows.running(try await client.fleet.list(includeSpares: false), hosts: client.hosts))] }
            return try await client.tools.call("sim_list", arguments: ["spares": .bool(includeSpares), "sizes": .bool(sizes)], reason: nil)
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
