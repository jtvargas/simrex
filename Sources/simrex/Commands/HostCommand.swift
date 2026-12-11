import ArgumentParser
import SimRexCore

struct HostCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "host", abstract: "Serve one booted simulator to its clients. Started by SimRex itself.", shouldDisplay: false)

    @Argument(help: "UDID of the simulator.")
    var udid: String

    func run() async throws {
        do {
            try await Composition.host(udid: udid).run()
        } catch {
            let failure = ToolFailure(error)
            StandardError.line(failure.errorDescription ?? failure.message)
            throw ExitCode.failure
        }
    }
}
