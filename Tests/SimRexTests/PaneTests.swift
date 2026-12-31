import AppKit
import Foundation
import Testing
@testable import SimRexCore
@testable import SimRexPane

@Suite struct PaneInputDecoderTests {
    private static let escape = "\u{1B}"

    private func decode(_ text: String) -> [TerminalEvent] {
        var decoder = InputDecoder()
        return decoder.feed(Array(text.utf8))
    }

    private func decodeByteByByte(_ text: String) -> [TerminalEvent] {
        var decoder = InputDecoder()
        return Array(text.utf8).flatMap { decoder.feed([$0]) }
    }

    private func pointer(_ kind: PointerReport.Kind, _ x: Int, _ y: Int, option: Bool = false) -> TerminalEvent {
        .pointer(PointerReport(kind: kind, x: x, y: y, option: option))
    }

    @Test func pixelPressDragReleaseKeepPixelCoordinates() {
        let bytes = "\(Self.escape)[<0;143;77M\(Self.escape)[<32;150;80M\(Self.escape)[<0;150;80m"
        let expected = [pointer(.press, 143, 77), pointer(.drag, 150, 80), pointer(.release, 150, 80)]
        #expect(decode(bytes) == expected)
        #expect(decodeByteByByte(bytes) == expected)
    }

    @Test func wheelHoverAndOtherButtons() {
        #expect(decode("\(Self.escape)[<65;161;99M") == [pointer(.wheel(lines: 1), 161, 99)])
        #expect(decode("\(Self.escape)[<64;161;99M") == [pointer(.wheel(lines: -1), 161, 99)])
        #expect(decode("\(Self.escape)[<35;161;99M") == [pointer(.hover, 161, 99)])
        #expect(decode("\(Self.escape)[<2;10;10M\(Self.escape)[<2;10;10m\(Self.escape)[<34;11;10M").isEmpty)
    }

    @Test func optionDragCarriesTheModifierThroughTheWholeGesture() {
        let bytes = "\(Self.escape)[<8;300;400M\(Self.escape)[<40;310;420M\(Self.escape)[<8;310;420m"
        let expected = [pointer(.press, 300, 400, option: true), pointer(.drag, 310, 420, option: true), pointer(.release, 310, 420, option: true)]
        #expect(decode(bytes) == expected)
        #expect(decodeByteByByte(bytes) == expected)
    }

    @Test func bracketedPasteIsOneEventEvenWhenSplitAnywhere() {
        let content = "pasted é \(Self.escape)[A 日本\r\nline"
        let bytes = Array("a\(Self.escape)[200~\(content)\(Self.escape)[201~b".utf8)
        let expected: [TerminalEvent] = [.key(.character("a")), .paste(content), .key(.character("b"))]
        for cut in 1..<bytes.count {
            var decoder = InputDecoder()
            let events = decoder.feed(bytes[..<cut]) + decoder.feed(bytes[cut...])
            #expect(events == expected, "split at byte \(cut)")
        }
        #expect(decodeByteByByte(String(decoding: bytes, as: UTF8.self)) == expected)
    }

    @Test func splitGraphicsRepliesNeverBecomeShortcutsOrTypedText() {
        let end = Self.escape + "\\"
        let id = ScreenStage.kittyQueryID
        let replies = "\(Self.escape)_Gi=\(id);OK\(end)\(Self.escape)_Gp=1,i=\(id);EINVAL:bad data\(end)"
        let unrelated = "\(Self.escape)_Gi=7;quit\(end)\(Self.escape)_other\(end)"
        #expect(decodeByteByByte("v" + replies + unrelated + "q") == [
            .key(.character("v")), .kittySupported(true), .kittySupported(false), .key(.character("q")),
        ])
    }

    @Test func arrowsEditingAndControlKeys() {
        let bytes = "\(Self.escape)[A\(Self.escape)[B\(Self.escape)[C\(Self.escape)[D\(Self.escape)[H\(Self.escape)[F\(Self.escape)[3~"
            + "\(Self.escape)OA\(Self.escape)[1;5C\u{01}\u{07}\u{03}\r\t\u{7F}x é"
        let expected: [TerminalEvent] = [
            .key(.up), .key(.down), .key(.right), .key(.left), .key(.home), .key(.end), .key(.forwardDelete), .key(.up), .key(.right),
            .key(.control("a")), .key(.control("g")), .key(.control("c")), .key(.enter), .key(.tab), .key(.backspace),
            .key(.character("x")), .key(.character(" ")), .key(.character("é")),
        ]
        #expect(decode(bytes) == expected)
        #expect(decodeByteByByte(bytes) == expected)
    }

    @Test func focusAndSizeReports() {
        let bytes = "\(Self.escape)[I\(Self.escape)[O\(Self.escape)[48;40;100;800;1000t"
        let expected: [TerminalEvent] = [.focus(true), .focus(false), .resize(TerminalSize(rows: 40, columns: 100, pixelWidth: 1000, pixelHeight: 800))]
        #expect(decode(bytes) == expected)
        #expect(decodeByteByByte(bytes) == expected)
    }

    @Test func aLoneEscapeWaitsForTheFlushAndASplitSequenceDoesNot() {
        var decoder = InputDecoder()
        #expect(decoder.feed([0x1B]).isEmpty)
        #expect(decoder.isWaiting)
        #expect(decoder.flush() == [.key(.escape)])
        #expect(!decoder.isWaiting)

        #expect(decoder.feed([0x1B]).isEmpty)
        #expect(decoder.feed(Array("[<0;5".utf8)).isEmpty)
        #expect(decoder.feed(Array(";6M".utf8)) == [pointer(.press, 5, 6)])
        #expect(decoder.flush().isEmpty)

        #expect(decoder.feed([0x1B, 0x71]) == [.key(.escape), .key(.character("q"))])
        #expect(decoder.feed([0xE6, 0x97]).isEmpty)
        #expect(decoder.feed([0xA5]) == [.key(.character("日"))])
    }

    @Test func aPasteThatNeverClosesCanBeEndedAndKeysDecodeAgain() {
        var decoder = InputDecoder()
        #expect(decoder.feed(Array("\(Self.escape)[200~half a paste".utf8)).isEmpty)
        #expect(decoder.feed(Array("q\(Self.escape)[20".utf8)).isEmpty)
        #expect(decoder.isPasting)
        #expect(decoder.endPaste() == [.paste("half a pasteq\(Self.escape)[20")])
        #expect(!decoder.isPasting)
        #expect(decoder.feed(Array("q".utf8)) == [.key(.character("q"))])
    }
}

@Suite struct PaneTargetTests {
    private let id = "33E7C26D-E71A-4F3D-9194-972223027349"

    @Test func attachingToALiveRunDoesNotReacquireIt() throws {
        let options = PaneOptions(sim: id, up: ["name": "Sample", "project": "/elsewhere"])
        let live: JSONValue = ["name": "Sample", "sim": .string(id), "state": "booted", "phase": "leased", "project": "/app"]
        let target = try PaneTarget(options, listing: ["sims": [live]])
        #expect(target == .attach(live))
    }

    @Test func aStoppedTargetIsResumedByIdentityAndNeverReplacedByName() throws {
        let options = PaneOptions(sim: id, up: ["name": "Sample", "project": "/elsewhere"])
        let stopped: JSONValue = ["name": "Sample", "sim": .string(id), "state": "shutdown", "phase": "kept", "project": "/app"]
        let target = try PaneTarget(options, listing: ["sims": [stopped]])
        #expect(target == .start(["name": .string(id), "project": "/app"]))
        #expect(throws: ToolFailure.self) {
            try PaneTarget(options, listing: ["sims": [["name": "Sample", "sim": "different", "state": "booted", "phase": "leased"]]])
        }
    }
}

@Suite struct PaneScreenshotTests {
    private let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="

    @Test func consecutiveSavesKeepBothOriginalPNGs() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let screenshot = try PaneScreenshot(["image": ["mime": "image/png", "data": .string(png)]])
        let first = try screenshot.save(in: folder)
        let second = try screenshot.save(in: folder)
        #expect(first != second)
        for file in [first, second] {
            #expect(file.deletingLastPathComponent().path == folder.path)
            #expect(file.pathExtension == "png")
            #expect(try Data(contentsOf: file).base64EncodedString() == png)
        }
    }

    @MainActor @Test func copyReplacesTextWithImageNotAFileReference() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("previous contents", forType: .string)
        let screenshot = try PaneScreenshot(["image": ["mime": "image/png", "data": .string(png)]])
        try screenshot.copy(to: pasteboard)
        #expect(pasteboard.data(forType: .png)?.base64EncodedString() == png)
        #expect(pasteboard.availableType(from: [.string, .fileURL]) == nil)
    }

    @Test func rejectsMissingAndInvalidScreenshotsBeforeWriting() {
        for result: JSONValue in [.emptyObject, ["image": ["mime": "image/png", "data": "bm90IGEgcG5n"]]] {
            #expect(throws: ToolFailure.self) { try PaneScreenshot(result) }
        }
    }
}

@Suite struct PaneTypingTests {
    @Test func onlyTheMostRecentTapCanSwitchModes() throws {
        var typing = PaneTyping()
        typing.beginTap()
        let previous = try #require(typing.tap)
        typing.beginTap()
        let current = try #require(typing.tap)
        typing.confirm(true, after: previous)
        #expect(!typing.active)
        typing.confirm(true, after: current)
        #expect(typing.active)
        typing.beginTap()
        let next = try #require(typing.tap)
        typing.confirm(nil, after: next)
        #expect(!typing.active)
    }

    @Test func earlyInputWaitsForTheRightFieldAndExitAlwaysWorks() throws {
        var typing = PaneTyping()
        typing.beginTap()
        let first = try #require(typing.tap)
        _ = typing.deferWhileFocusing(.paste("first field"))
        typing.beginTap()
        let second = try #require(typing.tap)
        _ = typing.deferWhileFocusing(.key(.character("q")))
        _ = typing.deferWhileFocusing(.paste("second field"))
        let deferredExit = typing.deferWhileFocusing(.key(.control("g")))
        #expect(!deferredExit)
        #expect(typing.confirm(true, after: first).isEmpty)
        #expect(typing.confirm(true, after: second) == [.key(.character("q")), .paste("second field")])
        #expect(!typing.hasInput)
    }

    @Test func manualExitAndShortcutInputCancelLateFocus() throws {
        var typing = PaneTyping()
        typing.beginTap()
        let first = try #require(typing.tap)
        typing.setManual(false)
        typing.confirm(true, after: first)
        #expect(!typing.active)
        typing.beginTap()
        let second = try #require(typing.tap)
        typing.cancelTap()
        typing.confirm(true, after: second)
        #expect(!typing.active)
        typing.setManual(true)
        typing.beginTap()
        typing.confirm(false, after: second)
        #expect(typing.active)
    }
}

@Suite struct PaneServicesBoardTests {
    private func report(_ states: [(String, String)]) -> JSONValue {
        [
            "profile": "slim", "rung": "store", "disabled": 165, "managed": 173, "detail": "categories",
            "rows": .array(states.map { id, state in
                ["id": .string(id), "name": .string(id.capitalized), "state": .string(state), "disabled": 3, "total": 4, "memory_mb": 80, "downside": "stops working"]
            }),
        ]
    }

    private func loaded() -> ServicesBoard {
        var board = ServicesBoard()
        board.show(categories: report([("store", "off"), ("siri", "off")]))
        return board
    }

    private func row(_ board: ServicesBoard, _ id: String) -> ServicesBoard.Row? {
        board.rows.first { $0.id == .category(id) }
    }

    @Test func doctorClearsAnEarlierMemoryWarningWithoutHidingFeatureFailures() {
        var board = loaded()
        board.show(categories: report([("store", "off")]).merging(["cost_note": "Possible reduced cache sharing"]))
        #expect(board.header.costNote != nil)
        board.show(doctor: ["shared_cache_unshared": false, "features": [["id": "storekit", "ok": false]]])
        #expect(board.header.costNote == nil)
        #expect(board.findings?.first?.id == "storekit")
    }

    @Test func enabledIsNotNecessarilyLoadedOrRunning() {
        var board = loaded()
        _ = board.toggleExpansion()
        board.show(daemons: [
            "detail": "daemons", "rows": [
                ["label": "disabled", "state": "off", "loaded": false, "categories": ["store"]],
                ["label": "waiting", "state": "on", "loaded": false, "categories": ["store"]],
                ["label": "idle", "state": "on", "loaded": true, "running": false, "categories": ["store"]],
                ["label": "busy", "state": "on", "loaded": true, "pid": 42, "categories": ["store"]],
                ["label": "restart", "state": "on", "loaded": false, "needs_reboot": true, "categories": ["store"]],
            ],
        ])
        let states = board.rows.filter(\.isDaemon).map(ServicesRenderer.stateText)
        #expect(states == ["disabled", "not loaded", "loaded", "running", "restart needed"])
    }

    @Test func aToggleShowsPendingAtOnceAndNamesTheCall() {
        var board = loaded()
        let toggle = board.toggleSelected()
        #expect(toggle == ServicesBoard.Toggle(target: .row(.category("store")), turnOn: true))
        #expect(row(board, "store")?.state == .on)
        #expect(row(board, "store")?.isPending == true)
        #expect(row(board, "siri")?.isPending == false)
        let request = toggle.map { board.request(for: $0) }
        #expect(request?.tool == "services_enable")
        #expect(request?.arguments == ["features": ["category:store"]])
    }

    @Test func readBackReplacesTheOptimisticRowAndFlashesIt() {
        var board = loaded()
        _ = board.toggleSelected()
        let next = board.finish(categories: report([("store", "partial"), ("siri", "off")]), daemons: nil, result: ["changed": ["a", "b"], "not_started": ["c"]])
        #expect(next == nil)
        #expect(board.inFlight == nil)
        #expect(row(board, "store")?.state == .partial)
        #expect(row(board, "store")?.isPending == false)
        #expect(row(board, "store")?.isFlashing == true)
        #expect(row(board, "siri")?.isFlashing == false)
        #expect(board.notice?.isError == false)
        board.endFlash()
        #expect(row(board, "store")?.isFlashing == false)
    }

    @Test func aFailedToggleRevertsAndKeepsTheHint() {
        var board = loaded()
        _ = board.toggleSelected()
        let next = board.fail(ToolFailure("services_still_disabled", "2 of 14 services are still disabled", hint: "call services_status with detail daemons"))
        #expect(next == nil)
        #expect(row(board, "store")?.state == .off)
        #expect(row(board, "store")?.isPending == false)
        #expect(board.notice == ServicesBoard.Notice(message: "2 of 14 services are still disabled", hint: "call services_status with detail daemons", isError: true))
    }

    @Test func togglesPressedWhileOneIsInFlightRunInOrder() {
        var board = loaded()
        let first = board.toggleSelected()
        board.move(by: 1)
        #expect(board.toggleSelected() == nil)
        board.move(by: -1)
        #expect(board.toggleSelected() == nil)
        #expect(board.queued.count == 2)
        #expect(row(board, "siri")?.isPending == true)
        #expect(row(board, "store")?.state == .off)
        #expect(row(board, "store")?.isPending == true)

        let second = board.finish(categories: report([("store", "on"), ("siri", "off")]), daemons: nil, result: ["changed": ["a"]])
        #expect(first == ServicesBoard.Toggle(target: .row(.category("store")), turnOn: true))
        #expect(second == ServicesBoard.Toggle(target: .row(.category("siri")), turnOn: true))
        #expect(row(board, "siri")?.state == .on)
        #expect(row(board, "siri")?.isPending == true)

        let third = board.fail(ToolFailure("timed_out", "services_enable did not finish", hint: "call it again"))
        #expect(third == ServicesBoard.Toggle(target: .row(.category("store")), turnOn: false))
        #expect(row(board, "siri")?.state == .off)
        #expect(row(board, "siri")?.isPending == false)
        #expect(third.map { board.request(for: $0).tool } == "services_disable")

        #expect(board.finish(categories: report([("store", "off"), ("siri", "off")]), daemons: nil, result: ["changed": ["a"]]) == nil)
        #expect(board.inFlight == nil)
        #expect(board.queued.isEmpty)
        #expect(board.rows.allSatisfy { !$0.isPending })
    }
}
