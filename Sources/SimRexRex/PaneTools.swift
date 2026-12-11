import Foundation
import SimRexCore

public struct PaneTools: Sendable {
    public static func label(for name: String) -> String { "simrex:\(name)" }

    private static let homeVariable = "SIMREX_HOME"

    private let home: Home
    private let toolchain: Toolchain
    private let runner: any CommandRunning
    private let resolve: @Sendable (String) async throws -> SimRecord

    public init(home: Home, toolchain: Toolchain, runner: any CommandRunning = SystemCommandRunner(),
                resolve: @escaping @Sendable (String) async throws -> SimRecord) {
        self.home = home
        self.toolchain = toolchain
        self.runner = runner
        self.resolve = resolve
    }

    public func handlers() -> [String: ToolHandler] {
        ["pane_open": open, "pane_close": close]
    }

    private struct OpenArguments: Decodable {
        var sim: String
        var split: String?
        var focus: Bool?
    }

    private struct CloseArguments: Decodable {
        var sim: String
    }

    private func rex() throws -> RexCLI {
        guard let environment = RexEnvironment.current(toolchain: toolchain) else {
            throw ToolFailure("not_in_rex", "this process is not running inside a Rex pane, so it has no pane to split",
                              hint: "continue without a pane, every other tool works; the person can run `simrex attach <sim>` in a Rex pane to watch")
        }
        return RexCLI(environment: environment, runner: runner)
    }

    @Sendable private func open(_ call: ToolCall) async throws -> JSONValue {
        let arguments: OpenArguments = try call.decode()
        let record = try await resolve(arguments.sim)
        let rex = try rex()
        let label = PaneTools.label(for: record.udid)
        let registered = Set(PaneRegistry(home: home).entries(udid: record.udid).map(\.block))
        let blocks = try await rex.blocks(deadline: call.deadline)
        if let existing = blocks.first(where: { $0.placed && ($0.label == label || registered.contains($0.id)) }) {
            return ["block_id": .string(existing.id), "reused": true, "hidden": .bool(try await isHidden(existing.id, rex, call.deadline))]
        }
        let side = SplitSide(rawValue: arguments.split ?? "right") ?? .right
        var variables = [Self.homeVariable: home.root.path, "DEVELOPER_DIR": toolchain.developerDir]
        for key in ["SIMREX_RENDERER", "SIMREX_SPARE_LIMIT", "SIMREX_IDB_COMPANION"] {
            variables[key] = ProcessInfo.processInfo.environment[key]
        }
        let block = try await rex.split(side: side, ratio: side == .right ? 38 : 50, focus: arguments.focus ?? false, label: label,
                                        directory: FileManager.default.currentDirectoryPath,
                                        command: [toolchain.selfPath, "attach", record.udid],
                                        variables: variables, deadline: call.deadline)
        let current = try await rex.blocks(deadline: call.deadline)
        let attached = Set(PaneRegistry(home: home).entries(udid: record.udid).map(\.block))
        let rivals = current.filter { $0.placed && ($0.label == label || attached.contains($0.id)) }.map(\.id)
        if let first = rivals.min(), first != block, rivals.contains(block) {
            try await rex.close(block: block, deadline: call.deadline)
            return ["block_id": .string(first), "reused": true, "hidden": .bool(try await isHidden(first, rex, call.deadline))]
        }
        return ["block_id": .string(block), "reused": false, "hidden": .bool(try await isHidden(block, rex, call.deadline))]
    }

    @Sendable private func close(_ call: ToolCall) async throws -> JSONValue {
        let arguments: CloseArguments = try call.decode()
        let record = try await resolve(arguments.sim)
        let rex = try rex()
        let label = PaneTools.label(for: record.udid)
        let registered = Set(PaneRegistry(home: home).entries(udid: record.udid).map(\.block))
        let open = try await rex.blocks(deadline: call.deadline).filter { $0.label == label || registered.contains($0.id) }
        for block in open { try await rex.close(block: block.id, deadline: call.deadline) }
        return ["closed": .bool(!open.isEmpty), "already": .bool(open.isEmpty)]
    }

    private func isHidden(_ block: String, _ rex: RexCLI, _ deadline: Deadline) async throws -> Bool {
        let view = try await rex.sessionView(deadline: deadline)
        return !(RexLayout.placement(of: block, in: view)?.shown ?? false)
    }
}
