import Foundation
import Synchronization
import Testing
@testable import SimRexApps
@testable import SimRexCore

@Suite struct AppsTests {
    private static let rawActivityRecord = #"""
    {"timezoneName":"","eventType":"activityCreateEvent","launchPersonaName":"","formatString":"","userID":501,"activityIdentifier":949840,"subsystem":"","category":"","personaType":0,"threadID":157847,"launchPersonaType":0,"senderImageUUID":"018778E8-9DED-36B0-B1D2-78AD70FCBDC2","launchPersonaID":4294967295,"backtrace":{"frames":[{"imageOffset":112340,"imageUUID":"018778E8-9DED-36B0-B1D2-78AD70FCBDC2"}]},"bootUUID":"","processImagePath":"\/private\/var\/run\/com.apple.security.cryptexd\/mnt\/com.apple.iPhoneOS.SimulatorRuntime-v24.2.8117.0.trkPWC\/Library\/Developer\/CoreSimulator\/Profiles\/Runtimes\/iOS 27.2.simruntime\/Contents\/Resources\/RuntimeRoot\/Applications\/Preferences.app\/Preferences","senderImagePath":"\/private\/var\/run\/com.apple.security.cryptexd\/mnt\/com.apple.iPhoneOS.SimulatorRuntime-v24.2.8117.0.trkPWC\/Library\/Developer\/CoreSimulator\/Profiles\/Runtimes\/iOS 27.2.simruntime\/Contents\/Resources\/RuntimeRoot\/System\/Library\/PrivateFrameworks\/RunningBoardServices.framework\/RunningBoardServices","personaID":4294967295,"timestamp":"2026-12-10 18:46:15.241925-0500","creatorActivityID":0,"machTimestamp":141780865748,"personaName":"","eventMessage":"observedProcessStatesDidChange","processImageUUID":"991095AB-C0FF-379B-BD75-264E285550E2","traceID":787428532305592578,"processID":7091,"senderProgramCounter":112340,"parentActivityIdentifier":949747}
    """#

    private func record(_ message: String, level: LogLevel = .standard, process: String = "Notes", mach: UInt64) -> LogRecord {
        LogRecord(
            time: LogTimestamp("2026-12-10 18:44:05.928037-0500")!, level: level, process: process, pid: 41, subsystem: "com.example",
            category: "ui", message: message, key: LogEventKey(machTimestamp: mach, pid: 41, threadID: 7))
    }

    private func ring(_ count: Int, capacity: Int = LogRing.defaultCapacity, level: (Int) -> LogLevel = { _ in .standard }) -> LogRing {
        var ring = LogRing(epoch: "a1b2c3d4", capacity: capacity)
        for index in 1...count { ring.append(record("line \(index)", level: level(index), mach: UInt64(index))) }
        return ring
    }

    @Test func queryWithoutCursorReturnsTheNewestLinesAndTheHeadCursor() throws {
        let page = try ring(10).page(LogQuery(limit: 3))
        #expect(page.lines.map(\.seq) == [8, 9, 10])
        #expect(page.nextCursor == "a1b2c3d4.10")
        #expect(!page.more)
        #expect(page.dropped == 0)
        #expect(!page.reset)
    }

    @Test func limitCutsThePageAndTheCursorResumesWithoutGapsOrRepeats() throws {
        let ring = ring(10)
        let first = try ring.page(LogQuery(cursor: "a1b2c3d4.2", limit: 3))
        #expect(first.lines.map(\.seq) == [3, 4, 5])
        #expect(first.more)
        #expect(first.nextCursor == "a1b2c3d4.5")

        let second = try ring.page(LogQuery(cursor: first.nextCursor, limit: 500))
        #expect(second.lines.map(\.seq) == [6, 7, 8, 9, 10])
        #expect(!second.more)
        #expect(second.nextCursor == "a1b2c3d4.10")

        let third = try ring.page(LogQuery(cursor: second.nextCursor))
        #expect(third.lines.isEmpty)
        #expect(third.nextCursor == "a1b2c3d4.10")
    }

    @Test func evictionIsReportedAsDroppedLines() throws {
        let size = record("line 10", mach: 1).byteCount
        let ring = ring(20, capacity: size * 5)
        #expect(ring.firstSeq == 16)
        #expect(ring.bytes <= size * 5)

        let page = try ring.page(LogQuery(cursor: "a1b2c3d4.4"))
        #expect(page.dropped == 11)
        #expect(page.lines.map(\.seq) == [16, 17, 18, 19, 20])
        #expect(page.lines.first?.message == "line 16")
        #expect(!page.reset)

        #expect(try ring.page(LogQuery(cursor: "a1b2c3d4.15")).dropped == 0)
        #expect(try ring.page(LogQuery(cursor: "a1b2c3d4.18")).lines.map(\.seq) == [19, 20])
    }

    @Test func unknownEpochRestartsFromTheOldestLineAndSaysSo() throws {
        let size = record("line 10", mach: 1).byteCount
        let page = try ring(20, capacity: size * 5).page(LogQuery(cursor: "ffffffff.900", limit: 2))
        #expect(page.reset)
        #expect(page.dropped == 0)
        #expect(page.lines.map(\.seq) == [16, 17])
        #expect(page.more)
        #expect(page.nextCursor == "a1b2c3d4.17")
        #expect(throws: ToolFailure.self) { try ring(3).page(LogQuery(cursor: "not a cursor")) }
    }

    @Test func cursorAdvancesPastLinesTheFilterRejected() throws {
        let ring = ring(10) { $0 == 2 || $0 == 4 ? .error : .standard }
        var query = LogQuery(cursor: "a1b2c3d4.0")
        query.filter.minimum = .error
        let page = try ring.page(query)
        #expect(page.lines.map(\.seq) == [2, 4])
        #expect(!page.more)
        #expect(page.nextCursor == "a1b2c3d4.10")

        query.limit = 1
        let cut = try ring.page(query)
        #expect(cut.lines.map(\.seq) == [2])
        #expect(cut.more)
        #expect(cut.nextCursor == "a1b2c3d4.2")

        query.cursor = page.nextCursor
        #expect(try ring.page(query).lines.isEmpty)
    }

    @Test func aFloodFromOtherProcessesLeavesTheLaunchedAppsLinesInTheRing() throws {
        let size = record("line 10", mach: 1).byteCount
        var ring = LogRing(epoch: "a1b2c3d4", capacity: size * 10)
        for index in 1...3 { ring.append(record("mine \(index)", mach: UInt64(index)), launched: true) }
        for index in 4...103 { ring.append(record("line \(index)", process: "Maps", mach: UInt64(index))) }
        ring.append(record("mine 4", mach: 104), launched: true)
        #expect(ring.bytes <= size * 10)

        let page = try ring.page(LogQuery(cursor: "a1b2c3d4.0", limit: 500))
        #expect(page.lines.filter { $0.process == "Notes" }.map(\.seq) == [1, 2, 3, 104])
        #expect(page.lines.map(\.seq) == page.lines.map(\.seq).sorted())
        #expect(page.dropped == 104 - page.lines.count)
        #expect(page.nextCursor == "a1b2c3d4.104")

        let newest = try ring.page(LogQuery(limit: 2))
        #expect(newest.lines.map(\.seq) == [103, 104])
        #expect(try ring.page(LogQuery(cursor: "a1b2c3d4.103")).lines.map(\.seq) == [104])
        #expect(ring.records(after: 2, count: 2).map(\.seq).first == 3)
    }

    @Test func containsMatchesBytesOfNonASCIIText() throws {
        var ring = LogRing(epoch: "a1b2c3d4")
        ring.append(record("paid 12 € for café ☕️", mach: 1))
        ring.append(record("paid 12 $ for tea", mach: 2))
        var query = LogQuery(cursor: "a1b2c3d4.0")
        query.filter.contains = "€ for café"
        #expect(try ring.page(query).lines.map(\.seq) == [1])
        query.filter.contains = "for"
        #expect(try ring.page(query).lines.map(\.seq) == [1, 2])
        query.filter.contains = "coffee"
        #expect(try ring.page(query).lines.isEmpty)
    }

    @Test func parserKeepsLogEventsAndDropsEverythingElse() throws {
        let parser = LogLineParser()
        #expect(parser.parse(Self.rawActivityRecord) == nil)
        #expect(parser.parse(#"Filtering the log data using "process == "Preferences"""#) == nil)
        #expect(parser.parse("") == nil)
        #expect(parser.parse(#"{"count":7837,"finished":1}"#) == nil)

        let logEvent = Self.rawActivityRecord.replacingOccurrences(
            of: #""eventType":"activityCreateEvent""#, with: #""eventType":"logEvent","messageType":"Error""#)
        let record = try #require(parser.parse(logEvent))
        #expect(record.time == "2026-12-10T18:46:15.241-05:00")
        #expect(record.milliseconds == 1_796_946_375_241)
        #expect(record.level == .error)
        #expect(record.process == "Preferences")
        #expect(record.pid == 7091)
        #expect(record.message == "observedProcessStatesDidChange")
        #expect(record.key == LogEventKey(machTimestamp: 141_780_865_748, pid: 7091, threadID: 157_847))
        #expect(record.json == ["seq": 0, "t": "2026-12-10T18:46:15.241-05:00", "lvl": "error", "proc": "Preferences", "pid": 7091,
                                "msg": "observedProcessStatesDidChange"])
    }

    @Test func xcodebuildErrorsWithAFileAndLineReplaceTheSummaryLinesAroundThem() {
        let output = """
        error: the following command failed with exit code 1 but produced no further output
        macro expansion @State:8:46: error: cannot convert value of type 'String' to expected argument type 'Int'
        /Users/me/App/Sources/ContentView.swift:12:9: error: cannot find 'foo' in scope
        /Users/me/App/Sources/ContentView.swift:14:1: warning: variable 'x' was never used
        /Users/me/App/Sources/ContentView.swift:12:9: note: did you mean 'for'?
        /Users/me/App/Sources/ContentView.swift:12:9: error: cannot find 'foo' in scope
        /Users/me/App/My: Folder/Bridge.h:3:10: fatal error: 'Missing.h' file not found
        /Users/me/App/Info.plist:7: error: unexpected character
        ** BUILD FAILED **
        """
        #expect(XcodeBuildErrorParser.errors(in: output) == [
            BuildError(file: "/Users/me/App/Sources/ContentView.swift", line: 12, message: "cannot find 'foo' in scope"),
            BuildError(file: "/Users/me/App/My: Folder/Bridge.h", line: 3, message: "'Missing.h' file not found"),
            BuildError(file: "/Users/me/App/Info.plist", line: 7, message: "unexpected character"),
        ])
        #expect(XcodeBuildErrorParser.errors(in: output, limit: 2).count == 2)
    }

    @Test func xcodebuildErrorsWithoutAFileAreKeptWhenNothingElseExplainsTheFailure() {
        let output = """
        xcodebuild: error: The project named "App" does not contain a scheme named "Nope".
        error: no such module 'Charts'
        ** BUILD FAILED **
        """
        #expect(XcodeBuildErrorParser.errors(in: output) == [
            BuildError(file: nil, line: nil, message: #"The project named "App" does not contain a scheme named "Nope"."#),
            BuildError(file: nil, line: nil, message: "no such module 'Charts'"),
        ])
    }

    @Test func buildErrorSummaryCountsErrorsBeyondTheListedOnes() {
        let output = (1...25).map { "/src/App.swift:\($0):5: error: broken \($0)" }.joined(separator: "\n")
        let summary = XcodeBuildErrorParser.summary(in: output, limit: 20)
        #expect(summary.listed.count == 20)
        #expect(summary.total == 25)
    }

    private final class Frontmost: FrontmostReporting {
        let answers: Mutex<[FrontmostApp]>

        init(_ answers: [FrontmostApp]) {
            self.answers = Mutex(answers)
        }

        func frontmostApp(deadline: Deadline) async -> FrontmostApp {
            answers.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }
        }
    }

    @Test func launchWaitsUntilTheLaunchedAppIsInFront() async {
        let arriving = Frontmost([.app(pid: 7), .none, .app(pid: 42)])
        let settle = LaunchSettle(input: nil, frontmost: arriving)
        #expect(await settle.wait(for: 42, expectingChange: true, deadline: .after(.seconds(3))) == nil)
        #expect(arriving.answers.withLock { $0 } == [.app(pid: 42)])
    }

    @Test func launchReportsATimeoutWhenAnotherAppStaysInFront() async {
        let settle = LaunchSettle(input: nil, frontmost: Frontmost([.app(pid: 7)]))
        #expect(await settle.wait(for: 42, expectingChange: true, deadline: .after(.milliseconds(350))) == false)
    }
}
