import Foundation
import SimRexCore

struct Simctl: Sendable {
    let context: SimContext

    var udid: String { context.udid }

    func run(_ verb: String, _ arguments: [String] = [], options: [String] = [], environment: [String: String]? = nil,
             deadline: Deadline) async throws -> CommandOutput {
        var command = context.simctl([verb] + options + [context.udid] + arguments)
        command.environment = environment
        return try await context.runner.run(command, deadline: deadline)
    }

    func checked(_ verb: String, _ arguments: [String] = [], deadline: Deadline, code: String, hint: String,
                 retryable: Bool = false) async throws -> CommandOutput {
        let output = try await run(verb, arguments, deadline: deadline)
        guard output.succeeded else {
            throw ToolFailure(code, "simctl \(verb) failed: \(output.failureDetail)", hint: hint, retryable: retryable)
        }
        return output
    }
}

extension CommandOutput {
    package var failureDetail: String {
        let errors = errorText
        let source = errors.isEmpty ? trimmed : errors
        var seen = Set<String>()
        let lines = source.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        let joined = lines.joined(separator: " ")
        return joined.isEmpty ? "exit status \(status)" : String(joined.prefix(400))
    }
}
