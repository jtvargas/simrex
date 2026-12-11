import ArgumentParser
import Foundation
import SimRexCore

enum Launch {
    private static let usageExit: Int32 = 2

    static func start() -> Never {
        let command = parsed()
        let sim = (command as? any SimScoped)?.hintSim
        guard let asynchronous = command as? any AsyncParsableCommand else {
            do {
                var command = command
                try command.run()
                exit(EXIT_SUCCESS)
            } catch {
                fail(error, sim: sim)
            }
        }
        Interrupt.cancels(Task.detached {
            do {
                var command = asynchronous
                try await command.run()
                exit(EXIT_SUCCESS)
            } catch {
                Interrupt.settle()
                fail(error, sim: sim)
            }
        })
        while true { CFRunLoopRun() }
    }

    private static func parsed() -> any ParsableCommand {
        do {
            return try SimRexCommand.parseAsRoot(ArgumentOrder.normalised(Array(CommandLine.arguments.dropFirst())))
        } catch {
            leave(error)
        }
    }

    private static func fail(_ error: any Error, sim: String?) -> Never {
        guard error is ToolFailure || error is SimRexError || error is CancellationError else { leave(error) }
        StandardError.line(FailureFormat.text(ToolFailure(error), sim: sim))
        exit(EXIT_FAILURE)
    }

    private static func leave(_ error: any Error) -> Never {
        let code = SimRexCommand.exitCode(for: error)
        let message = ArgumentOrder.presented(SimRexCommand.fullMessage(for: error))
        if code == .success {
            if !message.isEmpty { print(message) }
            exit(EXIT_SUCCESS)
        }
        if !message.isEmpty { StandardError.line(message) }
        exit(code == .validationFailure ? usageExit : code.rawValue)
    }
}
