import Foundation
import Testing
import SimRexCore

@Suite struct CommandRunnerTests {
    @Test func taskCancelledBeforeItStartsRunsNothing() async {
        let task = Task { try await SystemCommandRunner().run(Command("/bin/sleep", ["3"]), deadline: .after(.seconds(30))) }
        task.cancel()
        let began = ContinuousClock.now
        let result = await task.result

        #expect(throws: CancellationError.self) { try result.get() }
        #expect(began.duration(to: .now) < .seconds(2))
    }

    @Test func manyCommandsWithLargeOutputAllFinish() async throws {
        let sizes = try await within(.seconds(60)) {
            await withTaskGroup(of: Int.self) { group in
                for _ in 0..<100 {
                    group.addTask {
                        let command = Command("/bin/dd", ["if=/dev/zero", "bs=1024", "count=200"])
                        return (try? await SystemCommandRunner().run(command, deadline: .after(.seconds(30))))?.stdout.count ?? -1
                    }
                }
                return await group.reduce(into: [Int]()) { $0.append($1) }
            }
        }

        #expect(sizes == Array(repeating: 204_800, count: 100))
    }

    @Test func inputForAChildThatNeverReadsItIsDropped() async throws {
        let unread = Data(repeating: 0x61, count: 1 << 20)

        let output = try await SystemCommandRunner().run(Command("/usr/bin/true", input: unread), deadline: .after(.seconds(10)))

        #expect(output.succeeded)
    }
}

@Suite struct AtomicFileTests {
    @Test func writeGoesThroughASymlinkInsteadOfReplacingIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("simrex-atomic-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("dotfiles/init.lua"), link = folder.appendingPathComponent("init.lua")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        try AtomicFile.write(Data("new".utf8), to: link)

        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
        #expect(try Data(contentsOf: target) == Data("new".utf8))
    }
}
