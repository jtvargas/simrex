import ArgumentParser
import Foundation
import SimRexCore
import SimRexPane

struct AttachCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "attach",
        abstract: "Show a simulator in this Rex pane, starting it when needed.",
        discussion: "With no name the simulator is named after the current folder.")

    @Argument(help: "Simulator name or UDID; a new name starts a new simulator.")
    var sim: String?

    @OptionGroup var shape: SimShape

    func run() throws {
        let plan = AttachPlan(sim: sim, shape: shape.arguments(name: nil), directory: FileManager.default.currentDirectoryPath)
        let (client, options) = try MainThread.wait {
            let client = try await Composition.client(.pane)
            return (client, try await plan.options { try await client.fleet.resolve($0) })
        }
        MainActor.assumeIsolated {
            PaneApp.run(options, home: client.home, toolchain: client.toolchain, dispatcher: client.dispatcher)
        }
    }
}

struct AttachPlan: Sendable {
    private static let missingCode = "sim_not_found"

    let sim: String?
    let shape: JSONValue
    let directory: String

    func options(resolve: (String) async throws -> SimRecord) async throws -> PaneOptions {
        var up = shape
        up["project"] = .string(directory)
        guard let sim else {
            if let name = Self.folderName(directory) { up["name"] = .string(name) }
            return PaneOptions(sim: nil, up: up)
        }
        do {
            up["name"] = .string(try await resolve(sim).name)
        } catch let failure as ToolFailure where failure.code == Self.missingCode {
            guard UUID(uuidString: sim) == nil else {
                throw CleanExit.message("simulator \(sim) no longer exists, so there is nothing to attach to")
            }
            up["name"] = .string(sim)
        }
        return PaneOptions(sim: sim, up: up)
    }

    static func folderName(_ directory: String) -> String? {
        let folder = URL(fileURLWithPath: directory).lastPathComponent.lowercased()
        let name = String(folder.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        return name.contains { $0 != "-" } ? name : nil
    }
}
