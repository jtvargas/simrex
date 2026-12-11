import Foundation
import SimRexCore

struct LaunchctlClient: Sendable {
    static let domain = "system"
    static let chunkSize = 64
    static let poolSize = 8
    static let readTimeout: Duration = .seconds(10)
    static let stepTimeout: Duration = .seconds(15)
    static let batchTimeout: Duration = .seconds(30)
    static let readRetryDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8)]
    static let passDelays: [Duration] = [.zero, .seconds(1), .seconds(2)]
    static let silentReadRetries = 1
    static let timeoutCode = SimRexError.timedOut("").code

    let udid: String
    let runner: any CommandRunning
    let simctl: @Sendable ([String]) -> Command

    func disabled(deadline: Deadline) async throws -> Set<String> {
        LaunchctlOutput.disabled(try await read(["print-disabled", Self.domain], deadline: deadline))
    }

    func jobs(deadline: Deadline) async throws -> LaunchdJobs {
        LaunchctlOutput.jobs(try await read(["list"], deadline: deadline))
    }

    func disable(_ label: String, deadline: Deadline) async throws {
        try await expect([0], ["disable", "\(Self.domain)/\(label)"], deadline: deadline)
    }

    func enable(_ label: String, deadline: Deadline) async throws {
        try await expect([0], ["enable", "\(Self.domain)/\(label)"], deadline: deadline)
    }

    func bootout(_ label: String, deadline: Deadline) async throws {
        try await expect([0, 3], ["bootout", "\(Self.domain)/\(label)"], deadline: deadline)
    }

    func retire(_ labels: [String], deadline: Deadline) async {
        _ = await pooled(labels) { label in try? await bootout(label, deadline: deadline) }
    }

    func bootstrap(plists: [String], deadline: Deadline) async {
        _ = await pooled(plists) { plist in
            _ = try? await spawn(["bootstrap", Self.domain, plist], within: Self.stepTimeout, deadline: deadline)
        }
    }

    func load(plists: [String], deadline: Deadline) async {
        await batch("load", plists, deadline: deadline)
    }

    func unload(plists: [String], deadline: Deadline) async {
        await batch("unload", plists, deadline: deadline)
    }

    func transition(_ labels: [String], deadline: Deadline, _ step: @escaping @Sendable (String) async throws -> Void) async -> [String: String] {
        var failures: [String: String] = [:]
        var remaining = labels
        for delay in Self.passDelays where !remaining.isEmpty && !deadline.expired {
            if delay > .zero { try? await Task.sleep(for: delay) }
            var again: Set<String> = []
            for (label, problem) in await pooled(remaining, { label in await Self.attempt(label, step) }) {
                failures[label] = problem?.reason
                if problem?.worthRetrying == true { again.insert(label) }
            }
            remaining = remaining.filter(again.contains)
        }
        return failures
    }

    private struct Problem: Sendable {
        let reason: String
        let worthRetrying: Bool
    }

    private static func attempt(_ label: String, _ step: @Sendable (String) async throws -> Void) async -> Problem? {
        do {
            try await step(label)
            return nil
        } catch {
            let failure = ToolFailure(error)
            return Problem(reason: failure.message, worthRetrying: failure.code != timeoutCode)
        }
    }

    private func pooled<Value: Sendable>(_ items: [String], _ work: @escaping @Sendable (String) async -> Value) async -> [(String, Value)] {
        await withTaskGroup(of: (String, Value).self) { group in
            var results: [(String, Value)] = []
            var queue = items.makeIterator()
            func launch() {
                guard let item = queue.next() else { return }
                group.addTask { (item, await work(item)) }
            }
            for _ in 0..<Self.poolSize { launch() }
            for await result in group {
                results.append(result)
                launch()
            }
            return results
        }
    }

    private func batch(_ verb: String, _ plists: [String], deadline: Deadline) async {
        var start = 0
        while start < plists.count {
            let chunk = Array(plists[start..<min(plists.count, start + Self.chunkSize)])
            guard (try? await spawn([verb, "-w"] + chunk, within: Self.batchTimeout, deadline: deadline)) != nil else { return }
            start += Self.chunkSize
        }
    }

    private func expect(_ accepted: [Int32], _ arguments: [String], deadline: Deadline) async throws {
        let output = try await spawn(arguments, within: Self.stepTimeout, deadline: deadline)
        guard accepted.contains(output.status) else { throw failure(arguments, output) }
    }

    private func read(_ arguments: [String], deadline: Deadline) async throws -> String {
        var delays = Self.readRetryDelays.makeIterator()
        var silences = 0
        while true {
            let problem: any Error
            switch await attempt(arguments, deadline: deadline) {
            case .success(let text): return text
            case .transient(let error): problem = error
            case .silent(let error):
                silences += 1
                guard silences <= Self.silentReadRetries else { throw error }
                problem = error
            case .fatal(let error): throw error
            }
            guard let delay = delays.next(), deadline.remaining > delay else { throw problem }
            try await Task.sleep(for: delay)
        }
    }

    private enum ReadAttempt {
        case success(String)
        case transient(any Error)
        case silent(any Error)
        case fatal(any Error)
    }

    private func attempt(_ arguments: [String], deadline: Deadline) async -> ReadAttempt {
        do {
            let output = try await spawn(arguments, within: Self.readTimeout, deadline: deadline)
            let tearingDown = Self.isTearingDown(output)
            if output.succeeded && !tearingDown { return .success(output.text) }
            return tearingDown ? .transient(failure(arguments, output)) : .fatal(failure(arguments, output))
        } catch let silence as ToolFailure where silence.code == Self.timeoutCode {
            return .silent(silence)
        } catch {
            return .fatal(error)
        }
    }

    private func spawn(_ arguments: [String], within limit: Duration, deadline: Deadline) async throws -> CommandOutput {
        do {
            return try await runner.run(simctl(["spawn", udid, "launchctl"] + arguments), deadline: deadline.sooner(of: limit))
        } catch SimRexError.timedOut {
            throw ToolFailure(Self.timeoutCode, "the simulator did not answer launchctl \(arguments.prefix(2).joined(separator: " ")) in time",
                              hint: "call the tool again; if it keeps timing out, restart the simulator with sim_down and then sim_up", retryable: true)
        }
    }

    private func failure(_ arguments: [String], _ output: CommandOutput) -> any Error {
        let detail = [output.errorText, output.trimmed].filter { !$0.isEmpty }.joined(separator: " ")
        if detail.contains("not booted") || detail.contains("code=405") {
            return ToolFailure("not_booted", "the simulator is not booted, so its services cannot be read or changed", hint: "call sim_up first")
        }
        return SimRexError.commandFailed(command: "launchctl " + arguments.prefix(2).joined(separator: " "), status: output.status, detail: detail)
    }

    private static func isTearingDown(_ output: CommandOutput) -> Bool {
        let text = output.text + output.errorText
        return output.status == 124 || text.contains("code=124") || text.contains("Domain is tearing down")
    }
}
