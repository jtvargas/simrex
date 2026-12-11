import Foundation
import SimRexCore

public struct RexEnvironment: Sendable, Equatable {
    public let block: String
    public let binary: String

    public init(block: String, binary: String) {
        self.block = block
        self.binary = binary
    }

    public static func current(toolchain: Toolchain, environment: [String: String] = ProcessInfo.processInfo.environment) -> RexEnvironment? {
        guard let block = environment["REX_BLOCK"], !block.isEmpty, let binary = toolchain.rex else { return nil }
        return RexEnvironment(block: block, binary: binary)
    }
}

public struct RexBlock: Sendable, Equatable {
    public let id: String
    public let label: String
    public let placed: Bool
    public let window: String?
}

public enum SplitSide: String, Sendable {
    case right
    case down

    var flag: String { self == .right ? "right" : "below" }
}

public struct RexCLI: Sendable {
    public let environment: RexEnvironment
    private let runner: any CommandRunning
    private let streamer: any CommandStreaming

    public init(environment: RexEnvironment, runner: any CommandRunning = SystemCommandRunner(), streamer: any CommandStreaming = SystemCommandStreamer()) {
        self.environment = environment
        self.runner = runner
        self.streamer = streamer
    }

    public func sessionView(deadline: Deadline = .after(.seconds(5))) async throws -> JSONValue {
        try await json(["api", "call", "-s", environment.block, "session.view"], deadline)
    }

    public func blocks(deadline: Deadline = .after(.seconds(5))) async throws -> [RexBlock] {
        let listing = try await json(["block", "ls", "-s", environment.block, "--json"], deadline)
        return (listing["blocks"].arrayValue ?? []).compactMap { entry in
            guard let id = entry["block_id"].stringValue else { return nil }
            return RexBlock(id: id, label: entry["label"].stringValue ?? "", placed: entry["placement"].stringValue == "placed", window: entry["window_id"].stringValue)
        }
    }

    public func split(side: SplitSide, ratio: Int, focus: Bool, label: String, directory: String, command: [String],
                      variables: [String: String] = [:], deadline: Deadline = .after(.seconds(10))) async throws -> String {
        let passed = variables.sorted { $0.key < $1.key }.flatMap { ["--env", "\($0.key)=\($0.value)"] }
        let arguments = ["split", "-s", environment.block, "-b", environment.block, "--split=\(side.flag)", "--ratio", String(ratio),
                         "--focus=\(focus)", "--label", label, "-c", directory] + passed + ["--json", "--"] + command
        let result = try await json(arguments, deadline)
        guard let block = result["block_ids"].arrayValue?.first?.stringValue else {
            throw ToolFailure("rex_split_failed", "Rex did not return the new pane's id", hint: "check `rex block ls`")
        }
        return block
    }

    public func setLabel(_ label: String, block: String? = nil, deadline: Deadline = .after(.seconds(5))) async throws {
        let payload: JSONValue = ["block_id": .string(block ?? environment.block), "label": .string(label)]
        _ = try await run(["api", "call", "-s", environment.block, "session.set_block_label", payload.serialized], deadline)
    }

    public func close(block: String, deadline: Deadline = .after(.seconds(10))) async throws {
        _ = try await run(["block", "close", "-s", environment.block, block], deadline)
    }

    public func events() throws -> LineStream {
        try streamer.stream(Command(environment.binary, ["events", "-s", environment.block, "--json"]))
    }

    public func configCheck(deadline: Deadline = .after(.seconds(10))) async throws -> CommandOutput {
        try await runner.run(Command(environment.binary, ["config", "check"]), deadline: deadline)
    }

    public func configReload(deadline: Deadline = .after(.seconds(10))) async throws {
        _ = try await run(["config", "reload"], deadline)
    }

    private func json(_ arguments: [String], _ deadline: Deadline) async throws -> JSONValue {
        try JSONValue.parse(try await run(arguments, deadline).stdout)
    }

    private func run(_ arguments: [String], _ deadline: Deadline) async throws -> CommandOutput {
        do {
            return try await runner.checked(Command(environment.binary, arguments), deadline: deadline)
        } catch let error as SimRexError {
            throw ToolFailure("rex_failed", error.errorDescription ?? "rex failed", hint: "is Rex running and is this a Rex pane?", retryable: true)
        }
    }
}
