import CryptoKit
import Foundation
import SimRexApps
import SimRexCore

struct RunSelection: Codable, Equatable, Sendable {
    let container: URL
    let scheme: String

    var kind: String { Self.kind(of: container) }

    private static func kind(of container: URL) -> String {
        container.pathExtension == "xcworkspace" ? "workspace" : "project"
    }

    static func preferences(in home: Home, root: URL) -> URL {
        let key = SHA256.hash(data: Data(root.path.utf8)).map { String(format: "%02x", $0) }.joined()
        return home.cache.appendingPathComponent("projects/\(key).json")
    }

    static func resolve(target: ProjectTarget, requested: String?, configuration: String, previous: Self?,
                        client: Client, json: Bool) async throws -> Self {
        guard !target.containers.isEmpty else {
            throw ToolFailure("not_found", "no Xcode project or workspace in \(target.root.path)",
                              hint: "run simrex run --directory <folder> or specify --project <file.xcodeproj> or --workspace <file.xcworkspace>")
        }
        let interactive = !json && isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1 && isatty(STDERR_FILENO) == 1
        let container = try choose(target.containers, preferred: previous?.container, title: "Xcode container",
                                   flag: "--\(kind(of: target.containers[0]))", interactive: interactive, label: \.lastPathComponent)
        if let requested { return Self(container: container, scheme: requested) }
        let preferred = previous?.container == container ? previous?.scheme : nil
        Interrupt.arm(.cancel(aftermath: "interrupted · cancelled Xcode scheme discovery"))
        let choices: [String]
        do {
            choices = try await Ticker.during(json ? nil : "finding iOS apps in \(container.lastPathComponent)") {
                try await runnable(in: container, configuration: configuration, preferred: preferred, client: client)
            }
        } catch SimRexError.timedOut(let operation) {
            throw ToolFailure("timed_out", "timed out discovering app schemes: \(operation)",
                              hint: "pass --scheme <name> to skip discovery or check package resolution in Xcode", retryable: true)
        }
        try Task.checkCancellation()
        Interrupt.arm(.stop("interrupted · no simulator started"))
        let scheme = try choose(choices, preferred: preferred, title: "scheme", flag: "--scheme", interactive: interactive, label: { $0 })
        return Self(container: container, scheme: scheme)
    }

    static func choose<Value: Equatable>(_ choices: [Value], preferred: Value?, title: String, flag: String,
                                         interactive: Bool, label: (Value) -> String) throws -> Value {
        if let preferred, choices.contains(preferred) { return preferred }
        if choices.count == 1 { return choices[0] }
        guard interactive else {
            throw ToolFailure("ambiguous", "choose a \(title): \(choices.map(label).joined(separator: ", "))", hint: "specify \(flag) <name> with simrex run")
        }
        StandardError.line("Choose a \(title) (remembered for this project):")
        for (index, item) in choices.enumerated() { StandardError.line("  \(index + 1). \(label(item))") }
        while true {
            StandardError.write("Enter 1–\(choices.count) or q to cancel: ")
            guard let line = readLine()?.trimmingCharacters(in: .whitespaces), line.lowercased() != "q" else {
                throw ToolFailure("cancelled", "no \(title) selected", hint: "pass \(flag) <name> with simrex run")
            }
            if let number = Int(line), (1...choices.count).contains(number) { return choices[number - 1] }
        }
    }

    private static func runnable(in container: URL, configuration: String, preferred: String?, client: Client) async throws -> [String] {
        let kind = Self.kind(of: container)
        let arguments = ["-\(kind)", container.path, "-json"]
        let command = Command(client.toolchain.xcodebuild, arguments + ["-list"])
        let deadline = Deadline.after(.seconds(120))
        let output = try await client.runner.run(command, deadline: deadline)
        guard output.succeeded, let listing = try? JSONValue.parse(output.stdout),
              let names = listing[kind]["schemes"].arrayValue?.compactMap(\.stringValue) else {
            throw ToolFailure("build_failed", "could not list schemes in \(container.path): \(output.failureDetail)",
                              hint: "open the \(kind) in Xcode and check package resolution and shared schemes")
        }
        if let preferred, names.contains(preferred) { return [preferred] }
        let schemes = Set(names).sorted()
        var apps: [String] = []
        var problem: String?
        for scheme in schemes {
            ProgressScope.report?("checking \(scheme)")
            let settings = Command(client.toolchain.xcodebuild, arguments + ["-scheme", scheme, "-configuration", configuration,
                                                                          "-destination", "generic/platform=iOS Simulator", "-showBuildSettings"])
            let output = try await client.runner.run(settings, deadline: deadline)
            guard output.succeeded else {
                if problem == nil { problem = "\(scheme): \(output.failureDetail)" }
                continue
            }
            do {
                _ = try XcodeAppProduct.resolve(settings: output.stdout, scheme: scheme, configuration: configuration)
                apps.append(scheme)
            } catch let failure as ToolFailure where failure.code == "no_app_product" || failure.code == "ambiguous" {
                if problem == nil { problem = failure.message }
            }
        }
        guard !apps.isEmpty else {
            let detail = problem.map { ": \($0)" } ?? ""
            throw ToolFailure("no_app_product", "no runnable \(configuration) iOS app scheme in \(container.lastPathComponent)\(detail)",
                              hint: "share an iOS application scheme in Xcode or pass --scheme <name> and --configuration <name>")
        }
        return apps
    }
}
