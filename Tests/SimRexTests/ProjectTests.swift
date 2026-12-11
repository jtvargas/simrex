import Foundation
import SimRexCore
import Testing
@testable import simrex

@Suite struct ProjectTests {
    @Test func canonicalProjectWinsOverSameFolderNameAcrossCheckouts() throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: base) }
        let root = base.appendingPathComponent("one/App", isDirectory: true)
        let link = base.appendingPathComponent("link", isDirectory: true)
        for item in ["App.xcodeproj", "App.xcworkspace"] {
            try manager.createDirectory(at: root.appendingPathComponent(item), withIntermediateDirectories: true)
        }
        try manager.createSymbolicLink(at: link, withDestinationURL: root)
        let target = try ProjectTarget.discover(directory: link.path)
        let other = base.appendingPathComponent("two/App")
        let mine = simulator("mine", root: root)
        let records = [simulator("other", root: other), mine]
        #expect(target.containers.map(\.lastPathComponent) == ["App.xcworkspace"])
        #expect(try target.simulator(in: records) == mine.udid)
        let explicit = try ProjectTarget.discover(directory: root.path, project: "App.xcodeproj")
        #expect(explicit.containers.map(\.lastPathComponent) == ["App.xcodeproj"])
        #expect(target.root.path == explicit.root.path)
        #expect(throws: ToolFailure.self) { try target.simulator(in: [records[0]]) }
        #expect(throws: ToolFailure.self) { try target.simulator(in: records + [simulator("fresh", root: link)]) }
    }

    @Test func stalePreferenceCannotSelectAnotherBuildInNoninteractiveMode() throws {
        let schemes = ["Store", "Staging"]
        let choose = { (previous: String) in
            try RunSelection.choose(schemes, preferred: previous, title: "scheme", flag: "--scheme", interactive: false, label: { $0 })
        }
        #expect(try choose("Staging") == "Staging")
        #expect(throws: ToolFailure.self) { try choose("Removed") }
    }

    private func simulator(_ id: String, root: URL) -> SimRecord {
        SimRecord(udid: id, name: id, deviceType: "iPhone", runtime: "iOS", setPath: "/set", phase: .leased,
                  policy: .ephemeral, profile: .slim, idleSeconds: 60, project: root.path, paths: [])
    }
}
