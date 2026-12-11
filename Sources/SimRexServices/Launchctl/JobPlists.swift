import Foundation
import SimRexCore

struct JobPlists: Sendable {
    static let folders = ["System/Library/LaunchDaemons", "System/Library/LaunchAgents", "System/Library/LaunchAngels"]

    let runtimeRoot: String?
    private let paths: [String: String]
    let labels: Set<String>

    init(runtimeRoot: String?, labels: Set<String>) {
        self.runtimeRoot = runtimeRoot
        paths = runtimeRoot.map { Self.index(root: $0, labels: labels) } ?? [:]
        self.labels = runtimeRoot == nil ? labels : Set(paths.keys)
    }

    var rootKnown: Bool { runtimeRoot != nil }

    static func locate(runtime: String, labels: Set<String>, runner: any CommandRunning, simctl: @Sendable ([String]) -> Command, deadline: Deadline) async -> JobPlists {
        guard let output = try? await runner.run(simctl(["list", "runtimes", "-j"]), deadline: deadline.sooner(of: .seconds(30))), output.succeeded,
              let listing = try? JSONDecoder().decode(Listing.self, from: output.stdout),
              let root = listing.runtimes.first(where: { $0.identifier == runtime })?.runtimeRoot,
              FileManager.default.fileExists(atPath: root)
        else { return JobPlists(runtimeRoot: nil, labels: labels) }
        return JobPlists(runtimeRoot: root, labels: labels)
    }

    func resolve(_ labels: [String]) -> [String: String] {
        var found: [String: String] = [:]
        for label in labels {
            if let path = paths[label] { found[label] = path }
        }
        return found
    }

    private static func index(root: String, labels: Set<String>) -> [String: String] {
        var found: [String: String] = [:]
        for folder in folders {
            let directory = "\(root)/\(folder)"
            let files = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
            for file in files.sorted() where file.hasSuffix(".plist") {
                let path = "\(directory)/\(file)"
                guard let label = label(in: path), labels.contains(label), found[label] == nil else { continue }
                found[label] = path
            }
        }
        return found
    }

    private static func label(in path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return plist["Label"] as? String
    }

    private struct Listing: Decodable {
        struct Runtime: Decodable {
            let identifier: String
            let runtimeRoot: String?
        }

        let runtimes: [Runtime]
    }
}
