import Foundation
import SimRexCore

struct AppController: Sendable {
    let simctl: Simctl
    let focus: FocusRegistry
    let settle: LaunchSettle
    let suggestFeatures: @Sendable (String) async -> [String]

    private struct InstallParams: Decodable {
        let path: String
    }

    private struct LaunchParams: Decodable {
        let bundleID: String
        let args: [String]?
        let env: [String: String]?
        let relaunch: Bool?

        enum CodingKeys: String, CodingKey {
            case bundleID = "bundle_id"
            case args, env, relaunch
        }
    }

    private struct TerminateParams: Decodable {
        let bundleID: String

        enum CodingKeys: String, CodingKey {
            case bundleID = "bundle_id"
        }
    }

    private struct ListParams: Decodable {
        let includeSystem: Bool?

        enum CodingKeys: String, CodingKey {
            case includeSystem = "include_system"
        }
    }

    func install(_ call: ToolCall) async throws -> JSONValue {
        let params = try call.decode(InstallParams.self)
        let installed = try await install(path: params.path, deadline: call.deadline)
        return [
            "bundle_id": .string(installed.bundle.bundleID),
            "executable": .string(installed.bundle.executable),
            "suggested_features": JSONValue(installed.suggestedFeatures),
        ]
    }

    func install(path: String, expectedBundleID: String? = nil, deadline: Deadline) async throws -> (bundle: AppBundle, suggestedFeatures: [String]) {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else {
            throw ToolFailure("invalid", "path must be absolute, got \(path)", hint: "pass the full path of the .app bundle")
        }
        guard FileManager.default.fileExists(atPath: expanded) else {
            throw ToolFailure("not_found", "\(expanded) does not exist", hint: "pass the full path of a built .app bundle, or call app_build_run to build one")
        }
        let bundle = try AppBundle.read(at: expanded)
        if let expectedBundleID, !expectedBundleID.isEmpty, expectedBundleID != bundle.bundleID {
            throw ToolFailure("invalid_app", "\(expanded) contains \(bundle.bundleID), expected \(expectedBundleID)",
                              hint: "check PRODUCT_BUNDLE_IDENTIFIER and the app's Info.plist for this configuration")
        }
        _ = try await simctl.checked(
            "install", [expanded], deadline: deadline, code: "install_failed",
            hint: "the bundle must be built for the iOS Simulator (arm64), not for a device; app_build_run builds one")
        focus.remember(executable: bundle.executable, forBundle: bundle.bundleID)
        return (bundle, await suggestFeatures(expanded))
    }

    func launch(_ call: ToolCall) async throws -> JSONValue {
        let params = try call.decode(LaunchParams.self)
        return try await launch(bundleID: params.bundleID, arguments: params.args ?? [], environment: params.env ?? [:],
                                relaunch: params.relaunch ?? false, deadline: call.deadline)
    }

    func launch(bundleID: String, arguments: [String], environment: [String: String], relaunch: Bool,
                deadline: Deadline) async throws -> JSONValue {
        let executable = try await executable(forBundle: bundleID, deadline: deadline)
        focus.focus(on: executable)
        let running = relaunch ? nil : await runningPid(of: bundleID, deadline: deadline)
        let output = try await simctl.run(
            "launch", [bundleID] + arguments, options: relaunch ? ["--terminate-running-process"] : [],
            environment: childEnvironment(environment), deadline: deadline)
        guard output.succeeded else {
            throw ToolFailure(
                "launch_failed", "simctl launch failed: \(output.failureDetail)",
                hint: "check logs_query and logs_crashes for \(executable) before trying app_launch again", retryable: true)
        }
        guard let pid = output.trimmed.split(separator: ":").last.flatMap({ Int32($0.trimmingCharacters(in: .whitespaces)) }), pid > 0 else {
            throw ToolFailure("launch_failed", "simctl launch printed no pid: \(output.trimmed)", hint: "call app_list to see whether it is running", retryable: true)
        }
        let state = try await settle.wait(for: pid, deadline: deadline)
        var result: JSONValue = [
            "pid": JSONValue(Int(pid)), "bundle_id": .string(bundleID), "log_focus": .string(executable),
            "readiness": .string(state.readiness), "settled": .string(state.settled),
        ]
        if let hint = state.hint(for: pid) { result["hint"] = .string(hint) }
        if running == Int(pid) {
            result["already"] = true
            if !arguments.isEmpty || !environment.isEmpty {
                result["note"] = "the app was already running, so args and env were not applied; pass relaunch: true to restart it with them"
            }
        }
        return result
    }

    private func runningPid(of bundleID: String, deadline: Deadline) async -> Int? {
        guard let services = try? await simctl.run("spawn", ["launchctl", "list"], deadline: deadline), services.succeeded else { return nil }
        return InstalledApps.running(launchctlList: services.text)[bundleID]
    }

    func terminate(_ call: ToolCall) async throws -> JSONValue {
        let params = try call.decode(TerminateParams.self)
        let output = try await simctl.run("terminate", [params.bundleID], deadline: call.deadline)
        if output.succeeded { return ["terminated": true, "already": false] }
        guard output.status == 3 || output.errorText.contains("found nothing to terminate") else {
            throw ToolFailure("terminate_failed", "simctl terminate failed: \(output.failureDetail)", hint: "call app_list to check the bundle id", retryable: true)
        }
        return ["terminated": true, "already": true]
    }

    func list(_ call: ToolCall) async throws -> JSONValue {
        let params = try call.decode(ListParams.self)
        async let listing = simctl.checked(
            "listapps", deadline: call.deadline, code: "list_failed", hint: "call sim_status to check the simulator is booted", retryable: true)
        async let services = simctl.run("spawn", ["launchctl", "list"], deadline: call.deadline)
        let installed = try InstalledApps.parse(listapps: try await listing.stdout)
        let running = InstalledApps.running(launchctlList: try await services.text)
        for app in installed {
            if let executable = app.executable { focus.remember(executable: executable, forBundle: app.bundleID) }
        }
        let includeSystem = params.includeSystem ?? false
        let shown = installed.filter { includeSystem || !$0.isSystem }
        var result: JSONValue = ["apps": .array(shown.map { describe($0, pid: running[$0.bundleID]) })]
        if !includeSystem {
            result["system_apps_hidden"] = JSONValue(installed.count - shown.count)
        }
        return result
    }

    private func describe(_ app: InstalledApp, pid: Int?) -> JSONValue {
        var object: JSONValue = [
            "bundle_id": .string(app.bundleID), "name": .string(app.name),
            "type": app.isSystem ? "system" : "user", "running": .bool(pid != nil),
        ]
        if let pid { object["pid"] = JSONValue(pid) }
        return object
    }

    private func executable(forBundle bundleID: String, deadline: Deadline) async throws -> String {
        if let known = focus.executable(forBundle: bundleID) { return known }
        let output = try await simctl.run("get_app_container", [bundleID, "app"], deadline: deadline)
        guard output.succeeded else {
            throw ToolFailure(
                "app_not_installed", "\(bundleID) is not installed on this simulator",
                hint: "call app_list for installed bundle ids, or app_install / app_build_run to install it")
        }
        let executable = try AppBundle.read(at: output.trimmed).executable
        focus.remember(executable: executable, forBundle: bundleID)
        return executable
    }

    private func childEnvironment(_ environment: [String: String]) -> [String: String]? {
        guard !environment.isEmpty else { return nil }
        var merged = ProcessInfo.processInfo.environment
        for (key, value) in environment { merged["SIMCTL_CHILD_\(key)"] = value }
        return merged
    }
}
