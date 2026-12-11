import ArgumentParser
import CoreGraphics
import Foundation
import SimRexCore
import SimRexDisplay
import SimRexHost

struct DoctorCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Check what SimRex needs on this Mac; with --sim also that simulator's display and engines. Exits 1 when a check fails.")

    @Option(help: "Simulator name or UDID to check as well.")
    var sim: String?

    @OptionGroup var output: OutputOptions

    func run() async throws {
        let result = try await report()
        output.show(result, text: DoctorFormat.text)
        if DoctorFormat.failed(result) { throw ExitCode.failure }
    }

    private func report() async throws -> JSONValue {
        let client: Client
        do {
            client = try await Composition.client(.cli)
        } catch {
            let checks = DoctorChecks.toolchain(ToolFailure(error), xcodeInstalled: FileManager.default.fileExists(atPath: DoctorChecks.xcodeDeveloperDir))
            return ["ok": false, "checks": .array(checks.map(\.json))]
        }
        do {
            let report = try await DoctorInquiry(client: client).report(sim: sim)
            await client.dispatcher.close()
            return report
        } catch {
            await client.dispatcher.close()
            throw error
        }
    }
}

struct DoctorInquiry {
    private static let patience = Duration.seconds(10)
    private static let hostPatience = Duration.seconds(3)
    private static let hello = ClientHello(name: "simrex-doctor", kind: .host)

    let client: Client
    var environment = ProcessInfo.processInfo.environment

    func report(sim: String?) async throws -> JSONValue {
        var report = await client.fleet.doctor()
        let installer = client.rexInstaller
        let companion = client.toolchain.idbCompanion
        let rex = client.toolchain.rex
        var checks = DoctorChecks.fleet(report)
        let developer = URL(fileURLWithPath: client.toolchain.developerDir)
        let contents = developer.deletingLastPathComponent()
        let version = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist"))?["CFBundleShortVersionString"] as? String
        report["xcode"]["version"] = JSONValue(version)
        if version?.split(separator: ".").first != "27" {
            checks.append(DoctorCheck(level: .warn, name: "compatibility", detail: "Xcode \(version ?? "unknown") is outside the tested Xcode 27 series",
                                      fix: "select Xcode 27 with DEVELOPER_DIR or verify the private display APIs with simrex doctor --sim <name>"))
        }
        let frameworks = [contents.appendingPathComponent("SharedFrameworks"), developer.appendingPathComponent("Library/PrivateFrameworks")]
        if !frameworks.contains(where: { FileManager.default.fileExists(atPath: $0.appendingPathComponent("SimulatorKit.framework/SimulatorKit").path) }) {
            checks.append(DoctorCheck(level: .warn, name: "SimulatorKit", detail: "no SimulatorKit in the selected Xcode; live display may be unavailable",
                                      fix: "select a full Xcode installation; run headless with simrex run --headless"))
        }
        checks += DoctorChecks.volume(home: client.home.root.path, supportsClones: supportsClones(client.home.root))
        checks += DoctorChecks.companion(path: companion, resolvedPath: companion.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
                                         versionOutput: await companionVersion(companion))
        checks += DoctorChecks.rex(path: rex, version: RexVersion.find(path: rex, environment: environment), installed: installer.isInstalled,
                                   config: installer.configFile.path)
        if RexVersion.isInside(environment), environment["SIMREX_RENDERER"] == "native" {
            checks += DoctorChecks.windowTitles(granted: CGPreflightScreenCaptureAccess())
        }
        checks += await hosts()
        report["rex"] = ["installed": .bool(installer.isInstalled), "config": .string(installer.configFile.path), "lua": .string(installer.luaFile.path)]
        var name: String?
        if let sim {
            let record = try await client.resolve(sim)
            let probe = await displayProbe(record)
            let status = await status(record)
            checks += DoctorChecks.display(probe) + DoctorChecks.engines(status) + DoctorChecks.sharedCache(status)
            report["display_probe"] = probe
            report["sim_status"] = (try? status.get()) ?? .null
            name = record.name
        }
        report["checks"] = .array(checks.map { $0.inCommands(sim: name).json })
        report["ok"] = .bool(!DoctorFormat.failed(report))
        return report
    }

    private func supportsClones(_ root: URL) -> Bool? {
        var folder = root
        while !FileManager.default.fileExists(atPath: folder.path), folder.path != "/" { folder.deleteLastPathComponent() }
        return try? folder.resourceValues(forKeys: [.volumeSupportsFileCloningKey]).volumeSupportsFileCloning
    }

    private func hosts() async -> [DoctorCheck] {
        guard let sims = (try? await client.tools.call("sim_list", arguments: .emptyObject, reason: nil))?["sims"].arrayValue else { return [] }
        var checks: [DoctorCheck] = []
        for sim in sims {
            guard let udid = sim["sim"].stringValue, let name = sim["name"].stringValue else { continue }
            checks += DoctorChecks.host(name: name, booted: sim["state"].stringValue == "booted", answer: await hostVersion(udid))
        }
        return checks
    }

    private func hostVersion(_ udid: String) async -> Result<String, ToolFailure> {
        do {
            let connection = try await HostConnection.connect(socket: client.home.hostSocket(udid), hello: Self.hello, deadline: .after(Self.hostPatience))
            connection.close()
            return .success(connection.welcome.version)
        } catch {
            return .failure(ToolFailure(error))
        }
    }

    private func companionVersion(_ path: String?) async -> Result<String, ToolFailure>? {
        guard let path else { return nil }
        do {
            return .success(try await client.runner.checked(Command(path, ["--version"]), deadline: .after(Self.patience)).trimmed)
        } catch {
            return .failure(ToolFailure(error))
        }
    }

    private func displayProbe(_ record: SimRecord) async -> JSONValue {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: DisplayProbe.run(udid: record.udid, deviceSetPath: record.setPath))
            }
        }
    }

    private func status(_ record: SimRecord) async -> Result<JSONValue, ToolFailure> {
        do {
            return .success(try await client.tools.call(HostMethod.status, arguments: ["sim": .string(record.udid)], reason: nil))
        } catch {
            return .failure(ToolFailure(error))
        }
    }
}

enum RexVersion {
    private static let terminalName = "rex"
    private static let oldestMajor = 1

    static func isInside(_ environment: [String: String]) -> Bool {
        environment["TERM_PROGRAM"] == terminalName
    }

    static func find(path: String?, environment: [String: String]) -> String? {
        if isInside(environment), let version = environment["TERM_PROGRAM_VERSION"], !version.isEmpty { return version }
        guard let path else { return nil }
        let bundle = URL(fileURLWithPath: path).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
        return NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    static func isSupported(_ version: String) -> Bool {
        version.split(separator: ".").first.flatMap { Int($0) }.map { $0 >= oldestMajor } ?? true
    }
}
