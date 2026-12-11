import Foundation
import SimRexCore

public enum MCPRegistration {
    public static let toolTimeoutMilliseconds = 600_000

    public static func claudeCodeCommand(binaryPath: String) -> String {
        "claude mcp add-json --scope user simrex \(shellQuoted(serverJSON(binaryPath: binaryPath)))"
    }

    public static func claudeCodeProjectFile(binaryPath: String) -> String {
        JSONValue.object(["mcpServers": ["simrex": server(binaryPath: binaryPath)]]).pretty
    }

    public static func codexCommand(binaryPath: String) -> String {
        "codex mcp add simrex -- \(shellQuoted(binaryPath)) mcp"
    }

    public static func codexConfig(binaryPath: String) -> String {
        """
        [mcp_servers.simrex]
        command = \(JSONValue.string(binaryPath).serialized)
        args = ["mcp"]
        tool_timeout_sec = \(toolTimeoutMilliseconds / 1000)
        """
    }

    public static func guide(binaryPath: String) -> String {
        """
        # Claude Code, for every project (10-minute tool timeout for sim_up and app_build_run):
        \(claudeCodeCommand(binaryPath: binaryPath))

        # Claude Code, shared with a project: put this in .mcp.json
        \(claudeCodeProjectFile(binaryPath: binaryPath))

        # Codex:
        \(codexCommand(binaryPath: binaryPath))

        # Codex, with a 10-minute tool timeout: put this in ~/.codex/config.toml
        \(codexConfig(binaryPath: binaryPath))
        """
    }

    private static func server(binaryPath: String) -> JSONValue {
        ["command": .string(binaryPath), "args": ["mcp"], "timeout": JSONValue(toolTimeoutMilliseconds)]
    }

    private static func serverJSON(binaryPath: String) -> String {
        server(binaryPath: binaryPath).serialized
    }

    private static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
