import Foundation
import SimRexCore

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
        if workspaces.count == 1 { return .workspace(folder + "/" + workspaces[0]) }
        if workspaces.isEmpty, projects.count == 1 { return .project(folder + "/" + projects[0]) }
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
        return full
    }
}

struct XcodeBuilder: Sendable {
    let context: SimContext
    let apps: AppController

    private struct Params: Decodable {
        let scheme: String
        let project: String?
        let workspace: String?
        let directory: String?
        let configuration: String?
    }

    func buildAndRun(_ call: ToolCall) async throws -> JSONValue {
        let params = try call.decode(Params.self)
        let container = try BuildContainer.locate(project: params.project, workspace: params.workspace, directory: params.directory)
        let configuration = params.configuration ?? "Debug"
        let derivedData = context.home.buildFolder(context.udid).appendingPathComponent(params.scheme.replacingOccurrences(of: "/", with: "_"))
        try FileManager.default.createDirectory(at: derivedData, withIntermediateDirectories: true)
        await context.footprint.record(paths: [context.home.buildFolder(context.udid).path], for: context.udid)

        let started = ContinuousClock.now
        let command = Command(context.toolchain.xcodebuild, container.arguments + [
            "-scheme", params.scheme, "-configuration", configuration, "-destination", "generic/platform=iOS Simulator",
            "-derivedDataPath", derivedData.path, "-quiet", "build",
        ])
        let output = try await context.runner.run(command, deadline: call.deadline)
        let buildMilliseconds = (ContinuousClock.now - started).milliseconds
        guard output.succeeded else { throw failure(output, scheme: params.scheme) }

        let appPath = try product(in: derivedData, scheme: params.scheme, configuration: configuration)
        let installed = try await apps.install(path: appPath, deadline: call.deadline)
        let launched = try await apps.launch(
            bundleID: installed.bundle.bundleID, arguments: [], environment: [:], relaunch: true, deadline: call.deadline)
        return [
            "bundle_id": .string(installed.bundle.bundleID), "pid": JSONValue(launched.pid), "app_path": .string(appPath),
            "build_ms": JSONValue(buildMilliseconds), "suggested_features": JSONValue(installed.suggestedFeatures),
            "log_focus": .string(launched.executable), "errors": [],
        ]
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

    private func product(in derivedData: URL, scheme: String, configuration: String) throws -> String {
        let manager = FileManager.default
        let products = derivedData.appendingPathComponent("Build/Products")
        let suffix = "-iphonesimulator"
        let folders = ((try? manager.contentsOfDirectory(atPath: products.path)) ?? []).filter { $0.hasSuffix(suffix) }
        let ordered = folders.filter { $0 == configuration + suffix } + folders.filter { $0 != configuration + suffix }.sorted()
        for folder in ordered {
            let base = products.appendingPathComponent(folder)
            let bundles = ((try? manager.contentsOfDirectory(atPath: base.path)) ?? []).filter { $0.hasSuffix(".app") }
            if bundles.contains(scheme + ".app") { return base.appendingPathComponent(scheme + ".app").path }
            let newest = bundles.map { base.appendingPathComponent($0) }.max { modified($0) < modified($1) }
            if let newest { return newest.path }
        }
        throw ToolFailure(
            "no_app_product", "\(scheme) built but left no .app under \(products.path)",
            hint: "pass a scheme that builds an iOS application, not a framework or test bundle")
    }

    private func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }
}
