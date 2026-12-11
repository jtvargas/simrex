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
