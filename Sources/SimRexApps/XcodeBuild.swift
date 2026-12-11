import CryptoKit
import Foundation
import SimRexCore
import Synchronization

struct BuildError: Sendable, Hashable {
    let file: String?
    let line: Int?
    let message: String

    var json: JSONValue {
        var object: JSONValue = ["message": .string(message)]
        if let file { object["file"] = .string(file) }
        if let line { object["line"] = JSONValue(line) }
        return object
    }
}

enum XcodeBuildErrorParser {
    private static let markers = [": fatal error: ", ": error: "]

    static func parse(_ line: Substring) -> BuildError? {
        if line.hasPrefix("error: ") {
            return BuildError(file: nil, line: nil, message: clean(line.dropFirst("error: ".count)))
        }
        for marker in markers {
            guard let range = line.range(of: marker) else { continue }
            let message = clean(line[range.upperBound...])
            var parts = line[..<range.lowerBound].split(separator: ":", omittingEmptySubsequences: false)
            var numbers: [Int] = []
            while numbers.count < 2, parts.count > 1, let number = parts.last.flatMap({ Int($0) }) {
                numbers.insert(number, at: 0)
                parts.removeLast()
            }
            let file = parts.joined(separator: ":")
            guard file.hasPrefix("/"), let lineNumber = numbers.first else {
                return BuildError(file: nil, line: nil, message: message)
            }
            return BuildError(file: file, line: lineNumber, message: message)
        }
        return nil
    }

    static func errors(in text: String, limit: Int = 20) -> [BuildError] {
        summary(in: text, limit: limit).listed
    }

    static func summary(in text: String, limit: Int = 20) -> (listed: [BuildError], total: Int) {
        var seen = Set<BuildError>()
        var located: [BuildError] = []
        var general: [BuildError] = []
        for line in text.split(whereSeparator: \.isNewline) {
            guard let error = parse(line), seen.insert(error).inserted else { continue }
            if error.file != nil { located.append(error) } else { general.append(error) }
        }
        let relevant = located.isEmpty ? general : located
        return (Array(relevant.prefix(limit)), relevant.count)
    }

    private static func clean(_ message: Substring) -> String {
        message.trimmingCharacters(in: .whitespaces)
    }
}

enum BuildContainer: Sendable, Equatable {
    case workspace(String)
    case project(String)

    var arguments: [String] {
        switch self {
        case .workspace(let path): ["-workspace", path]
        case .project(let path): ["-project", path]
        }
    }

    func buildKey(scheme: String, configuration: String) -> String {
        let identity = (arguments + [scheme, configuration]).joined(separator: "\0")
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func locate(project: String?, workspace: String?, directory: String?) throws -> BuildContainer {
        if let workspace { return .workspace(try resolve(workspace, in: directory)) }
        if let project { return .project(try resolve(project, in: directory)) }
        guard let directory else {
            throw ToolFailure("invalid", "no project, workspace or directory given", hint: "pass directory, or the full path as project or workspace")
        }
        let folder = (directory as NSString).expandingTildeInPath
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: folder) else {
            throw ToolFailure("not_found", "cannot read directory \(folder)", hint: "pass the folder that holds the .xcodeproj or .xcworkspace")
        }
        let workspaces = entries.filter { $0.hasSuffix(".xcworkspace") }.sorted()
        let projects = entries.filter { $0.hasSuffix(".xcodeproj") }.sorted()
        if workspaces.count == 1 { return .workspace(try resolve(workspaces[0], in: folder)) }
        if workspaces.isEmpty, projects.count == 1 { return .project(try resolve(projects[0], in: folder)) }
        let found = workspaces + projects
        guard !found.isEmpty else {
            throw ToolFailure("not_found", "no .xcodeproj or .xcworkspace in \(folder)", hint: "pass project or workspace with a full path, or the directory that holds one")
        }
        throw ToolFailure("ambiguous", "\(folder) holds \(found.joined(separator: ", "))", hint: "pass one of them as project or workspace")
    }

    private static func resolve(_ path: String, in directory: String?) throws -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let full: String
        if expanded.hasPrefix("/") {
            full = expanded
        } else if let directory {
            full = ((directory as NSString).expandingTildeInPath as NSString).appendingPathComponent(expanded)
        } else {
            throw ToolFailure("invalid", "\(path) is relative and no directory was given", hint: "pass a full path, or directory as well")
        }
        guard FileManager.default.fileExists(atPath: full) else {
            throw ToolFailure("not_found", "\(full) does not exist", hint: "check the path of the .xcodeproj or .xcworkspace")
        }
        return URL(fileURLWithPath: full).resolvingSymlinksInPath().standardizedFileURL.path
    }
}

package struct XcodeAppProduct: Sendable {
    let path: String
    let bundleID: String?

    private struct Target: Decodable {
        let target: String
        let buildSettings: Settings
    }

    private struct Settings: Decodable {
        let PRODUCT_TYPE: String?
        let PLATFORM_NAME: String?
        let CONFIGURATION: String?
        let TARGET_BUILD_DIR: String?
        let FULL_PRODUCT_NAME: String?
        let PRODUCT_BUNDLE_IDENTIFIER: String?
    }

    package static func resolve(settings: Data, scheme: String, configuration: String) throws -> XcodeAppProduct {
        guard let targets = try? JSONDecoder().decode([Target].self, from: settings) else {
            throw ToolFailure("build_failed", "cannot read xcodebuild settings for \(scheme)",
                              hint: "inspect xcodebuild -showBuildSettings -json for this scheme")
        }
        let applications = targets.filter {
            let settings = $0.buildSettings
            return settings.PRODUCT_TYPE == "com.apple.product-type.application"
                && settings.PLATFORM_NAME == "iphonesimulator" && settings.CONFIGURATION == configuration
        }
        guard let application = applications.first else {
            throw ToolFailure("no_app_product", "\(scheme) has no iOS Simulator app for \(configuration)",
                              hint: "pass a scheme and configuration that build an iOS application")
        }
        guard applications.count == 1 else {
            throw ToolFailure("ambiguous", "\(scheme) builds multiple iOS apps: \(applications.map(\.target).joined(separator: ", "))",
                              hint: "choose a scheme with one iOS app or use app_install with the exact .app path")
        }
        let settings = application.buildSettings
        guard let directory = settings.TARGET_BUILD_DIR, directory.hasPrefix("/"),
              let name = settings.FULL_PRODUCT_NAME, name.hasSuffix(".app"), !name.contains("/") else {
            throw ToolFailure("no_app_product", "no app path for \(application.target) in \(configuration)",
                              hint: "check TARGET_BUILD_DIR and FULL_PRODUCT_NAME in xcodebuild -showBuildSettings")
        }
        return XcodeAppProduct(path: (directory as NSString).appendingPathComponent(name), bundleID: settings.PRODUCT_BUNDLE_IDENTIFIER)
    }
}

final class XcodeBuilder: Sendable {
    private let context: SimContext
    private let apps: AppController
    private let current = Mutex<JSONValue?>(nil)

    init(context: SimContext, apps: AppController) {
        self.context = context
        self.apps = apps
    }

    var progress: JSONValue? { current.withLock { $0 } }

    private enum Phase: String {
        case build, install, launch, done, failed
    }

    private func report(_ phase: Phase, _ text: String, for call: ToolCall, hint: String? = nil, readiness: String? = nil) {
        var data: JSONValue = [
            "tool": .string(call.name), "client_id": JSONValue(call.client.id), "phase": .string(phase.rawValue), "text": .string(text),
        ]
        if let hint { data["hint"] = .string(hint) }
        if let readiness { data["readiness"] = .string(readiness) }
        current.withLock { $0 = phase == .done || phase == .failed ? nil : data }
        context.events.publish(HostEvent(EventName.note, data))
    }

    private struct Params: Decodable {
        let scheme: String
        let project: String?
        let workspace: String?
        let directory: String?
        let configuration: String?
    }

    func buildAndRun(_ call: ToolCall) async throws -> JSONValue {
        do {
            return try await run(call, params: call.decode(Params.self))
        } catch {
            let failure = ToolFailure(error)
            report(.failed, String(failure.message.prefix(240)), for: call, hint: failure.hint ?? "check the app_build_run error before retrying")
            throw error
        }
    }

    private func run(_ call: ToolCall, params: Params) async throws -> JSONValue {
        let container = try BuildContainer.locate(project: params.project, workspace: params.workspace, directory: params.directory)
        let configuration = params.configuration ?? "Debug"
        let root = context.home.buildFolder(context.udid)
        let derivedData = root.appendingPathComponent(container.buildKey(scheme: params.scheme, configuration: configuration))
        try FileManager.default.createDirectory(at: derivedData, withIntermediateDirectories: true)
        await context.footprint.record(paths: [root.path], for: context.udid)

        report(.build, "Building \(params.scheme) (\(configuration))", for: call)
        let started = ContinuousClock.now
        let arguments = container.arguments + [
            "-scheme", params.scheme, "-configuration", configuration, "-destination", "generic/platform=iOS Simulator",
            "-derivedDataPath", derivedData.path,
        ]
        let command = Command(context.toolchain.xcodebuild, arguments + ["-quiet", "build"])
        let output = try await context.runner.run(command, deadline: call.deadline)
        let buildMilliseconds = (ContinuousClock.now - started).milliseconds
        guard output.succeeded else { throw failure(output, scheme: params.scheme) }

        let query = Command(context.toolchain.xcodebuild, arguments + ["-showBuildSettings", "-json"])
        let settings = try await context.runner.run(query, deadline: call.deadline)
        guard settings.succeeded else { throw failure(settings, scheme: params.scheme) }
        let product = try XcodeAppProduct.resolve(settings: settings.stdout, scheme: params.scheme, configuration: configuration)
        report(.install, "Installing \((product.path as NSString).lastPathComponent)", for: call)
        let installed = try await apps.install(path: product.path, expectedBundleID: product.bundleID, deadline: call.deadline)
        report(.launch, "Launching \(installed.bundle.bundleID)", for: call)
        let launched = try await apps.launch(
            bundleID: installed.bundle.bundleID, arguments: [], environment: [:], relaunch: true, deadline: call.deadline)
        let readiness = launched["readiness"].stringValue
        report(readiness == "exited" ? .failed : .done, "\(params.scheme) · \(readiness ?? "unverified")", for: call,
               hint: launched["hint"].stringValue, readiness: readiness)
        return launched.merging([
            "app_path": .string(product.path), "build_ms": JSONValue(buildMilliseconds),
            "suggested_features": JSONValue(installed.suggestedFeatures), "errors": [],
        ])
    }

    private func failure(_ output: CommandOutput, scheme: String) -> ToolFailure {
        let (errors, total) = XcodeBuildErrorParser.summary(in: output.text + "\n" + String(decoding: output.stderr, as: UTF8.self))
        guard !errors.isEmpty else {
            return ToolFailure(
                "build_failed", "xcodebuild exited \(output.status): \(output.failureDetail)",
                hint: "check the scheme name and that it builds for the iOS Simulator, then call app_build_run again")
        }
        let listed = JSONValue.array(errors.map(\.json)).serialized
        return ToolFailure(
            "build_failed", "building \(scheme) failed with \(total > errors.count ? "\(total) errors, the first \(errors.count) are" : "\(total) error(s)"): \(listed)",
            hint: errors.contains { $0.file != nil }
                ? "fix the listed file and line, then call app_build_run again"
                : "fix what the message names (scheme, project or configuration), then call app_build_run again")
    }
}
