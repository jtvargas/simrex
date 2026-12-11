import ArgumentParser
import SimRexCore

struct GCCommand: AsyncParsableCommand {
    private static let patience = Duration.seconds(600)

    static let configuration = CommandConfiguration(
        commandName: "gc",
        abstract: "Collect what should not be left: idle simulators, interrupted deletes, abandoned spares.",
        discussion: "Leftovers of simulators SimRex did not create are only listed unless --foreign is given.")

    @Flag(help: "Also delete orphans left by simulators SimRex did not create.")
    var foreign = false

    @OptionGroup var output: OutputOptions

    func run() async throws {
        let includeForeign = foreign
        let result = try await Ticker.during(output.json ? nil : "collecting") {
            try await Composition.withClient { try await $0.fleet.gc(includeForeign: includeForeign, deadline: .after(Self.patience)).json }
        }
        output.show(result, text: GCFormat.text)
    }
}

struct SnapshotCommand: AsyncParsableCommand {
    static let patience = Duration.seconds(600)

    static let configuration = CommandConfiguration(commandName: "snapshot", abstract: "Save a simulator's data under a name; a running simulator is shut down first.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @Argument(help: "Name for the snapshot.")
    var name: String

    @OptionGroup var output: OutputOptions

    func run() async throws {
        let (sim, name) = (sim, name)
        let result = try await Ticker.during(output.json ? nil : "saving \(name)") {
            try await Composition.withClient { try await $0.fleet.snapshot(sim, name: name, deadline: .after(Self.patience)).json }
        }
        output.show(result) { SnapshotFormat.saved($0, sim: sim) }
    }
}

struct RestoreCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "restore", abstract: "Put a simulator's data back to a saved snapshot; a running simulator is shut down first.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @Argument(help: "Name of the snapshot.")
    var name: String

    @OptionGroup var output: OutputOptions

    func run() async throws {
        let (sim, name) = (sim, name)
        let result = try await Ticker.during(output.json ? nil : "restoring \(name)") {
            try await Composition.withClient { try await $0.fleet.restore(sim, name: name, deadline: .after(SnapshotCommand.patience)).json }
        }
        output.show(result) { SnapshotFormat.restored($0, sim: sim) }
    }
}
