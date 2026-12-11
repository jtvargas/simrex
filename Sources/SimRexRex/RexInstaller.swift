import Foundation
import SimRexCore

public struct RexInstaller: Sendable {
    private let home: Home
    private let toolchain: Toolchain
    private let runner: any CommandRunning
    private let environment: [String: String]

    public init(home: Home, toolchain: Toolchain, runner: any CommandRunning = SystemCommandRunner(),
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.home = home
        self.toolchain = toolchain
        self.runner = runner
        self.environment = environment
    }

    public var luaFile: URL { home.rex.appendingPathComponent("simrex.lua") }

    public var configFile: URL {
        if let custom = environment["REX_CONFIG"], !custom.isEmpty { return URL(fileURLWithPath: custom) }
        let base = environment["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        return base.appendingPathComponent("rex/init.lua")
    }

    public var loaderLine: String { "dofile(\"\(luaFile.path)\").setup()" }

    public var isInstalled: Bool {
        FileManager.default.fileExists(atPath: luaFile.path) && configText.contains(luaFile.path)
    }

    public func install() async throws -> JSONValue {
        let rex = try rexBinary()
        try AtomicFile.write(Data(SimrexLua.template.replacingOccurrences(of: "@SIMREX_BIN@", with: toolchain.selfPath).utf8), to: luaFile)
        let original = try? Data(contentsOf: configFile)
        let text = configText
        let added = !text.contains(luaFile.path)
        if added { try writeConfig(text + (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + loaderLine + "\n") }
        let check = try await runner.run(Command(rex, ["config", "check"]), deadline: .after(.seconds(15)))
        guard check.succeeded else {
            if let original { try AtomicFile.write(original, to: configFile) } else { try? FileManager.default.removeItem(at: configFile) }
            if added { try? FileManager.default.removeItem(at: luaFile) }
            throw ToolFailure("rex_config_rejected", "Rex rejected the configuration, so it was put back as it was: \(check.errorText.isEmpty ? check.trimmed : check.errorText)",
                              hint: "run `rex config check` to see what else in init.lua fails")
        }
        let reload = try await runner.run(Command(rex, ["config", "reload"]), deadline: .after(.seconds(15)))
        return ["lua": .string(luaFile.path), "config": .string(configFile.path), "line": .string(loaderLine), "added": .bool(added),
                "reloaded": .bool(reload.succeeded), "keys": ["open": "ctrl+p>s", "beside": "ctrl+p>b", "services": "ctrl+p>v"]]
    }

    public func uninstall() async throws -> JSONValue {
        let lines = configText.components(separatedBy: "\n")
        let kept = lines.filter { !$0.contains(luaFile.path) }
        let removedLine = kept.count != lines.count
        if removedLine {
            let text = kept.joined(separator: "\n")
            if text.isEmpty { try FileManager.default.removeIfPresent(configFile.path) } else { try writeConfig(text) }
        }
        let removedFile = FileManager.default.fileExists(atPath: luaFile.path)
        try FileManager.default.removeIfPresent(luaFile.path)
        var reloaded = false
        if removedLine, let rex = toolchain.rex {
            reloaded = (try? await runner.run(Command(rex, ["config", "reload"]), deadline: .after(.seconds(15))).succeeded) ?? false
        }
        return ["removed_line": .bool(removedLine), "removed_file": .bool(removedFile), "reloaded": .bool(reloaded), "already": .bool(!removedLine && !removedFile)]
    }

    private var configText: String {
        (try? String(contentsOf: configFile, encoding: .utf8)) ?? ""
    }

    private func writeConfig(_ text: String) throws {
        do {
            try AtomicFile.write(Data(text.utf8), to: configFile)
        } catch {
            throw ToolFailure("rex_config_unwritable", "\(configFile.path) cannot be written: \(ToolFailure(error).message)",
                              hint: "make it writable, or add this line to it yourself and run `rex config reload`: \(loaderLine)")
        }
    }

    private func rexBinary() throws -> String {
        guard let rex = toolchain.rex else {
            throw ToolFailure("rex_not_found", "the rex command was not found", hint: "install Rex, or run this inside a Rex pane")
        }
        return rex
    }
}
