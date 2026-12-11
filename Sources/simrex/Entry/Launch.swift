import ArgumentParser
import Foundation
import SimRexCore

enum Launch {
    private static let usageExit: Int32 = 2
    private static var json: Bool { CommandLine.arguments.prefix { $0 != "--" }.contains("--json") }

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
            let args = Array(CommandLine.arguments.dropFirst())
            let interactive = isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1
            return try SimRexCommand.parseAsRoot(args.isEmpty ? [interactive ? "attach" : "--help"] : ArgumentOrder.normalised(args))
        } catch {
            leave(error)
        }
    }

    private static func fail(_ error: any Error, sim: String?) -> Never {
        if error is ExitCode || error is ValidationError || SimRexCommand.exitCode(for: error) == .success { leave(error) }
        let failure = ToolFailure(error)
        if json {
            print(JSONValue.object(["error": failure.json]).serialized)
        } else {
            StandardError.line(FailureFormat.text(failure, sim: sim))
        }
        exit(EXIT_FAILURE)
    }

    private static func leave(_ error: any Error) -> Never {
        let code = SimRexCommand.exitCode(for: error)
        let message = ArgumentOrder.presented(SimRexCommand.fullMessage(for: error))
        if code == .success {
            if !message.isEmpty { print(message) }
            exit(EXIT_SUCCESS)
        }
        if !message.isEmpty {
            if json {
                print(JSONValue.object(["error": ToolFailure("invalid", message).json]).serialized)
            } else {
                StandardError.line(message)
            }
        }
        exit(code == .validationFailure ? usageExit : code.rawValue)
    }
}
