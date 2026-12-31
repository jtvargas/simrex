import Foundation
import SimRexCore

struct DoctorCheck: Equatable {
    enum Level: String {
        case info
        case ok
        case warn
        case fail
    }

    let level: Level
    let name: String
    let detail: String
    var fix: String?

    var json: JSONValue {
        var object: JSONValue = ["level": .string(level.rawValue), "check": .string(name), "detail": .string(detail)]
        if let fix { object["fix"] = .string(fix) }
        return object
    }

    func inCommands(sim: String?) -> DoctorCheck {
        var check = self
        check.fix = fix.map { CommandHints.translated($0, sim: sim) }
        return check
    }
}

enum DoctorChecks {
    static let xcodeDeveloperDir = "/Applications/Xcode.app/Contents/Developer"
    private static let cellarFolder = "idb-companion"

    private static func restart(_ name: String) -> String { "simrex down \(name) --keep, then simrex up \(name)" }

    static func toolchain(_ failure: ToolFailure, xcodeInstalled: Bool) -> [DoctorCheck] {
        let reason = (failure.message.components(separatedBy: "; ").first ?? failure.message).replacingOccurrences(of: "unavailable: ", with: "")
        let cause = reason.contains("CommandLineTools") ? "\(reason) (the Command Line Tools alone have no simulator)" : reason
        let select = "sudo xcode-select -s \(xcodeDeveloperDir)"
        return [DoctorCheck(level: .fail, name: "xcode", detail: cause, fix: xcodeInstalled ? select : "install Xcode from the App Store, open it once, then run \(select)")]
    }

    static func volume(home: String, supportsClones: Bool?) -> [DoctorCheck] {
        guard supportsClones == false else { return [] }
        return [DoctorCheck(level: .warn, name: "home volume", detail: "\(home) is on a volume that cannot clone files, so snapshots are full copies",
                            fix: "set SIMREX_HOME to a folder on an APFS volume")]
    }

    static func windowTitles(granted: Bool) -> [DoctorCheck] {
        guard !granted else { return [DoctorCheck(level: .ok, name: "screen recording", detail: "granted, so the pane can read Rex's window title")] }
        return [DoctorCheck(level: .warn, name: "screen recording", detail: "not granted to Rex, so the pane cannot read Rex's window title to tell whether its tab is in front",
                            fix: "System Settings > Privacy & Security > Screen & System Audio Recording: switch Rex on, then restart Rex")]
    }

    static func host(name: String, booted: Bool, answer: Result<String, ToolFailure>) -> [DoctorCheck] {
        let restart = restart(name)
        switch answer {
        case .success(let version):
            guard version != SimRex.version else { return [] }
            return [DoctorCheck(level: .warn, name: "host of \(name)", detail: "runs simrex \(version) and this is \(SimRex.version)", fix: restart)]
        case .failure(let failure) where failure.code == "timed_out":
            return [DoctorCheck(level: .fail, name: "host of \(name)", detail: "is running but does not answer", fix: restart)]
        case .failure(let failure) where failure.code == "wire_mismatch":
            return [DoctorCheck(level: .warn, name: "host of \(name)", detail: failure.message, fix: restart)]
        case .failure:
            guard booted else { return [] }
            return [DoctorCheck(level: .warn, name: "host of \(name)", detail: "\(name) is booted with no host, so nothing retires it when idle",
                                fix: "simrex up \(name) to give it a host, or simrex down \(name)")]
        }
    }

    static func fleet(_ report: JSONValue) -> [DoctorCheck] {
        var checks = [DoctorCheck(level: .ok, name: "xcode", detail: report["xcode"]["developer_dir"].stringValue ?? "")]
        for runtime in report["runtimes"].arrayValue ?? [] where runtime["available"].boolValue == true {
            let build = runtime["build"].stringValue.map { " (\($0))" } ?? ""
            checks.append(DoctorCheck(level: .ok, name: "runtime", detail: "\(runtime["name"].stringValue ?? "")\(build) · \(runtime["device_types"].intValue ?? 0) device types"))
        }
        let device = report["default_device"]
        if device["present"].boolValue == true, let runtime = device["runtime"].stringValue {
            checks.append(DoctorCheck(level: .ok, name: "device", detail: "\(device["name"].stringValue ?? "") on \(runtime)"))
        }
        let home = report["home"]
        let free = home["free_bytes"].doubleValue.map { " · \(Units.bytes($0)) free" } ?? ""
        let fleet = "\(Units.count(report["sims"].intValue ?? 0, "simulator")) · \(Units.count(report["spares"].arrayValue?.count ?? 0, "spare"))"
        checks.append(DoctorCheck(level: .ok, name: "home", detail: "\(home["path"].stringValue ?? "")\(free) · \(fleet)"))
        return checks + (report["problems"].arrayValue?.compactMap(\.stringValue) ?? []).map(problem)
    }

    static func companion(path: String?, resolvedPath: String?, versionOutput: Result<String, ToolFailure>?) -> [DoctorCheck] {
        guard let path, let versionOutput else { return [] }
        switch versionOutput {
        case .failure(let failure):
            return [DoctorCheck(level: .fail, name: "idb_companion", detail: "\(path) does not run: \(failure.message)", fix: "brew reinstall meta/fb/idb-companion")]
        case .success(let output):
            let folders = (resolvedPath ?? path).split(separator: "/").map(String.init)
            let version = folders.firstIndex(of: cellarFolder).flatMap { folders.indices.contains($0 + 1) ? folders[$0 + 1] : nil }
            let built = (try? JSONValue.parse(output))?["build_date"].stringValue.map { "built \($0)" }
            return [DoctorCheck(level: .ok, name: "idb_companion", detail: [version, built, path].compactMap { $0 }.joined(separator: " · "))]
        }
    }

    static func rex(path: String?, version: String?, installed: Bool, config: String) -> [DoctorCheck] {
        let found = path.map { path -> [DoctorCheck] in
            guard let version, !RexVersion.isSupported(version) else {
                return [DoctorCheck(level: .ok, name: "rex", detail: [version, path].compactMap { $0 }.joined(separator: " · "))]
            }
            return [DoctorCheck(level: .warn, name: "rex", detail: "Rex \(version) is older than 1.0, which the pane needs · \(path)", fix: "update Rex to 1.0 or newer")]
        } ?? []
        return found + [installed
            ? DoctorCheck(level: .ok, name: "rex integration", detail: "simrex.lua is loaded by \(config)")
            : DoctorCheck(level: .warn, name: "rex integration", detail: "simrex.lua is not loaded by \(config)", fix: "simrex rex install")]
    }

    static func display(_ probe: JSONValue) -> [DoctorCheck] {
        let frame = probe["frame"]
        guard probe["ok"].boolValue == true else {
            let missing = probe["missing"].arrayValue?.compactMap(\.stringValue) ?? []
            let detail = missing.isEmpty ? frame["error"].stringValue ?? "no usable frame" : "SimulatorKit lacks \(missing.joined(separator: ", "))"
            return [DoctorCheck(level: .fail, name: "display probe", detail: detail, fix: probe["hint"].stringValue)]
        }
        let detail = "SimulatorKit ready · first frame \(frame["width"].intValue ?? 0)×\(frame["height"].intValue ?? 0) \(frame["pixel_format"].stringValue ?? "") in \(frame["ms"].intValue ?? 0) ms"
        return [DoctorCheck(level: .ok, name: "display probe", detail: detail)]
    }

    static func engines(_ status: Result<JSONValue, ToolFailure>) -> [DoctorCheck] {
        switch status {
        case .failure(let failure):
            return [DoctorCheck(level: .fail, name: "host", detail: failure.message, fix: failure.hint)]
        case .success(let status):
            return (status["engines"].objectValue ?? [:]).sorted { $0.key < $1.key }.map { name, engine in
                let state = engine["state"].stringValue
                let level: DoctorCheck.Level = switch state {
                case "up": .ok
                case "degraded", "starting": .warn
                default: .fail
                }
                let rung = state == "starting" ? "still starting" : "rung \(engine["rung"].stringValue ?? "unknown")"
                let fix = state == "starting" ? "run simrex doctor --sim again in a few seconds" : engine["hint"].stringValue
                return DoctorCheck(level: level, name: "\(name) engine", detail: [rung, engine["detail"].stringValue].compactMap { $0 }.joined(separator: " · "),
                                   fix: level == .ok ? nil : fix)
            }
        }
    }

    static func sharedCache(_ status: Result<JSONValue, ToolFailure>) -> [DoctorCheck] {
        guard let services = (try? status.get())?["services"],
              let verdict = services.objectValue?["shared_cache_unshared"] else { return [] }
        guard let suspected = verdict.boolValue else {
            return [DoctorCheck(level: .info, name: "shared cache",
                                detail: "No settled sharingd reading yet. Check again after 30 seconds.")]
        }
        guard let detail = services["shared_cache_detail"].stringValue else { return [] }
        return [DoctorCheck(level: suspected ? .warn : .ok, name: "shared cache", detail: detail,
                            fix: services["shared_cache_hint"].stringValue)]
    }

    private static func problem(_ text: String) -> DoctorCheck {
        guard let split = text.range(of: "; ") else { return DoctorCheck(level: .warn, name: "setup", detail: text) }
        return DoctorCheck(level: .warn, name: "setup", detail: String(text[..<split.lowerBound]), fix: String(text[split.upperBound...]))
    }
}

enum DoctorFormat {
    static func text(_ result: JSONValue) -> String {
        let checks = result["checks"].arrayValue ?? []
        let table = Table.render(checks.map { check in
            [check["level"].stringValue ?? "", check["check"].stringValue ?? "",
             [check["detail"].stringValue, check["fix"].stringValue.map { "fix: \($0)" }].compactMap { $0 }.joined(separator: " · ")]
        })
        let attention = checks.count { check in
            let level = check["level"].stringValue
            return level == DoctorCheck.Level.warn.rawValue || level == DoctorCheck.Level.fail.rawValue
        }
        return [table, attention == 0 ? "everything SimRex needs is in place" : "\(Units.count(attention, "check")) \(attention == 1 ? "needs" : "need") attention"]
            .joined(separator: "\n")
    }

    static func failed(_ result: JSONValue) -> Bool {
        (result["checks"].arrayValue ?? []).contains { $0["level"].stringValue == DoctorCheck.Level.fail.rawValue }
    }
}
