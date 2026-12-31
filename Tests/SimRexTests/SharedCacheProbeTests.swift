import Foundation
import Testing
@testable import SimRexCore
@testable import SimRexServices

@Suite struct SharedCacheProbeTests {
    private let process = SimProcessTree.Member(pid: 42, name: "sharingd", started: Date(timeIntervalSince1970: 1_750_000_000))

    @Test func usesOnlyDirtyBytesAndKeepsTheThresholdStrict() async {
        let measured = await sample("""
              Dirty         Clean   Reclaimable    Regions    Category
         93323264 B           0 B           0 B         55    __DATA
         92999352 B           0 B           0 B       1184    __DATA_CONST
        """)
        #expect(measured?.dirtyBytes == 92_999_352)
        let atLimit = await sample("16777216 B 93323264 B 0 B 1184 __DATA_CONST")
        #expect(atLimit?.dirtyBytes == 16_777_216)
        #expect(atLimit?.suspected == false)

        let above = await sample("\t16777217 B  0 B  0 B  1184  __DATA_CONST  \n")
        #expect(above?.dirtyBytes == 16_777_217)
        #expect(above?.suspected == true)
        let clean = await sample("0 B 93323264 B 0 B 55 __DATA_CONST")
        #expect(clean?.suspected == false)
    }

    @Test(arguments: [
        "", "93323264 B 0 B 0 B 1 __DATA_CONST_EXTRA", "93323264 B 0 B 0 B 1 __DATA_CONST (nofootprint)",
        "93323264 __DATA_CONST", "93323264 B bad B 0 B 1 __DATA_CONST", "-1 B 0 B 0 B 1 __DATA_CONST",
        "NaN B 0 B 0 B 1 __DATA_CONST", "9223372036854775808 B 0 B 0 B 1 __DATA_CONST",
        "89 MB 0 B 0 B 1 __DATA_CONST", "93323264 B 0 B 0 B 1 __DATA_CONST\n0 B 0 B 0 B 1 __DATA_CONST",
    ])
    func ambiguousOrMalformedOutputIsUnknown(_ text: String) async {
        #expect(await sample(text) == nil)
    }

    @Test func failedCommandCannotReportAReading() async {
        let row = "93323264 B 0 B 0 B 1184 __DATA_CONST"
        #expect(await sample(row, status: 1) == nil)
        #expect(await sample(row, status: nil) == nil)
    }

    @Test(arguments: [Int64(0), 93_323_264])
    func waitsForSettlementAndExpiresEitherVerdict(_ bytes: Int64) {
        var monitor = SharedCacheMonitor()
        let settled = process.started.addingTimeInterval(30)
        let early = monitor.needsSample(for: process, now: settled.addingTimeInterval(-0.001))
        #expect(!early)
        #expect(monitor.sample == nil)
        let ready = monitor.needsSample(for: process, now: settled)
        #expect(ready)
        monitor.record(SharedCacheSample(dirtyBytes: bytes), for: process, now: settled)
        let cached = monitor.needsSample(for: process, now: settled.addingTimeInterval(59))
        #expect(!cached)
        #expect(monitor.sample?.dirtyBytes == bytes)
        let due = monitor.needsSample(for: process, now: settled.addingTimeInterval(60))
        #expect(due)
        #expect(monitor.sample == nil)
    }

    @Test func failedRefreshDropsStaleVerdictAndRetriesSoon() {
        var monitor = SharedCacheMonitor()
        let settled = process.started.addingTimeInterval(30)
        monitor.record(SharedCacheSample(dirtyBytes: 93_323_264), for: process, now: settled)
        let refresh = settled.addingTimeInterval(60)
        let due = monitor.needsSample(for: process, now: refresh)
        #expect(due)
        monitor.record(nil, for: process, now: refresh)
        let immediate = monitor.needsSample(for: process, now: refresh.addingTimeInterval(1))
        #expect(!immediate)
        #expect(monitor.sample == nil)
        let retry = monitor.needsSample(for: process, now: refresh.addingTimeInterval(5))
        #expect(retry)
        monitor.record(SharedCacheSample(dirtyBytes: 0), for: process, now: refresh.addingTimeInterval(5))
        #expect(monitor.sample?.suspected == false)
    }

    @Test func missingOrRestartedProcessMustSettleAgain() {
        var monitor = SharedCacheMonitor()
        let now = process.started.addingTimeInterval(40)
        let high = SharedCacheSample(dirtyBytes: 93_323_264)
        monitor.record(high, for: process, now: now)
        let missing = monitor.needsSample(for: nil, now: now)
        #expect(!missing)
        #expect(monitor.sample == nil)
        let returned = monitor.needsSample(for: process, now: now)
        #expect(returned)
        monitor.record(high, for: process, now: now)
        let replacement = SimProcessTree.Member(pid: process.pid, name: process.name, started: now)
        let restarted = monitor.needsSample(for: replacement, now: now)
        #expect(!restarted)
        #expect(monitor.sample == nil)
    }

    @Test func distinguishesProcessIdentitiesAndSelectsOldestAcrossPIDWrap() {
        let later = process.started.addingTimeInterval(0.000001)
        let wrapped = SimProcessTree.Member(pid: 2, name: process.name, started: later)
        let other = SimProcessTree.Member(pid: 1, name: "other", started: .distantPast)
        let tree = SimProcessTree(members: [other, wrapped, process])
        #expect(tree.oldest(named: "sharingd")?.pid == process.pid)

        let now = process.started.addingTimeInterval(40)
        let changedPID = SimProcessTree.Member(pid: 2, name: process.name, started: process.started)
        let reusedPID = SimProcessTree.Member(pid: process.pid, name: process.name, started: later)
        for replacement in [changedPID, reusedPID] {
            var monitor = SharedCacheMonitor()
            monitor.record(SharedCacheSample(dirtyBytes: 0), for: process, now: now)
            let due = monitor.needsSample(for: replacement, now: now)
            #expect(due)
            #expect(monitor.sample == nil)
        }
    }

    private func sample(_ text: String, status: Int32? = 0) async -> SharedCacheSample? {
        await SharedCacheProbe(runner: FootprintOutput(text: text, status: status)).sample(pid: process.pid)
    }
}

private struct FootprintOutput: CommandRunning {
    let text: String
    let status: Int32?

    func run(_ command: Command, deadline: Deadline) async throws -> CommandOutput {
        guard let status else { throw SimRexError.timedOut(command.description) }
        return CommandOutput(status: status, stdout: Data(text.utf8), stderr: Data())
    }
}
