import Foundation

public struct Toolchain: Sendable {
    public let developerDir: String
    public let simctl: String
    public let xcodebuild: String
    public let idbCompanion: String?
    public let idb: String?
    public let rex: String?
    public let selfPath: String

    public init(developerDir: String, simctl: String, xcodebuild: String, idbCompanion: String?, idb: String?, rex: String?, selfPath: String) {
        self.developerDir = developerDir
        self.simctl = simctl
        self.xcodebuild = xcodebuild
        self.idbCompanion = idbCompanion
        self.idb = idb
        self.rex = rex
        self.selfPath = selfPath
    }

    public static func resolve(runner: any CommandRunning = SystemCommandRunner(), environment: [String: String] = ProcessInfo.processInfo.environment) async throws -> Toolchain {
        let developerDir = try await developerDirectory(runner: runner, environment: environment)
        let simctl = developerDir + "/usr/bin/simctl"
        let xcodebuild = developerDir + "/usr/bin/xcodebuild"
        guard FileManager.default.isExecutableFile(atPath: simctl) else {
            throw SimRexError.unavailable("simctl not found in \(developerDir); install Xcode and run xcode-select")
        }
        let rex = environment["REX_BIN_DIR"].map { $0 + "/rex" }.flatMap(executable) ?? find("rex", environment: environment)
        return Toolchain(
            developerDir: developerDir, simctl: simctl, xcodebuild: xcodebuild,
            idbCompanion: environment["SIMREX_IDB_COMPANION"].flatMap(executable) ?? find("idb_companion", environment: environment),
            idb: find("idb", environment: environment), rex: rex,
            selfPath: Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? CommandLine.arguments[0])
    }

    public func simctlCommand(set: String?, _ arguments: [String], input: Data? = nil) -> Command {
        Command(simctl, (set.map { ["--set", $0] } ?? []) + arguments, input: input)
    }

    private static let selectedDeveloperLink = "/var/db/xcode_select_link"

    private static func developerDirectory(runner: any CommandRunning, environment: [String: String]) async throws -> String {
        if environment["DEVELOPER_DIR"]?.isEmpty != false,
           let selected = try? FileManager.default.destinationOfSymbolicLink(atPath: selectedDeveloperLink),
           FileManager.default.isExecutableFile(atPath: selected + "/usr/bin/simctl") {
            return selected
        }
        return try await runner.checked(Command("/usr/bin/xcode-select", ["-p"]), deadline: .after(.seconds(20))).trimmed
    }

    private static func executable(_ path: String) -> String? {
        FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    private static func find(_ name: String, environment: [String: String]) -> String? {
        let search = (environment["PATH"] ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
        return search.lazy.map { $0 + "/" + name }.first(where: FileManager.default.isExecutableFile(atPath:))
    }
}
