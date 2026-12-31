struct InputDecoder {
    private static let escape: UInt8 = 0x1B
    private static let kittyID = Array("i=\(ScreenStage.kittyQueryID)".utf8)
    private static let pasteEnd: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E]
    private static let pasteBeginCode = 200
    private static let sizeReportCode = 48
    private static let wheelBit = 64
    private static let motionBit = 32
    private static let optionBit = 8
    private static let buttonMask = 3

    private enum Step {
        case events([TerminalEvent], consumed: Int)
        case incomplete
    }

    private var pending: [UInt8] = []
    private var paste: [UInt8]?

    var isWaiting: Bool { paste == nil && !pending.isEmpty }

    var hasPartialGraphicsReply: Bool { pending.count >= 2 && pending[0] == Self.escape && pending[1] == 0x5F }

    var isPasting: Bool { paste != nil }

    mutating func feed(_ bytes: some Sequence<UInt8>) -> [TerminalEvent] {
        pending.append(contentsOf: bytes)
        var events: [TerminalEvent] = []
        var index = 0
        scan: while index < pending.count {
            if paste != nil {
                guard let consumed = collectPaste(from: index, into: &events) else { break scan }
                index = consumed
                continue
            }
            switch step(at: index) {
            case .events(let found, let consumed):
                events.append(contentsOf: found)
                index += consumed
            case .incomplete:
                break scan
            }
        }
        pending.removeFirst(min(index, pending.count))
        return events
    }

    mutating func flush() -> [TerminalEvent] {
        guard paste == nil, !pending.isEmpty else { return [] }
        let lone = pending == [Self.escape]
        pending.removeAll()
        return lone ? [.key(.escape)] : []
    }

    mutating func endPaste() -> [TerminalEvent] {
        guard let collected = paste else { return [] }
        let text = String(decoding: collected + pending, as: UTF8.self)
        paste = nil
        pending.removeAll()
        return text.isEmpty ? [] : [.paste(text)]
    }

    private mutating func collectPaste(from index: Int, into events: inout [TerminalEvent]) -> Int? {
        let end = Self.pasteEnd
        var search = index
        while search + end.count <= pending.count {
            if pending[search] == Self.escape, pending[search..<search + end.count].elementsEqual(end) {
                paste?.append(contentsOf: pending[index..<search])
                events.append(.paste(String(decoding: paste ?? [], as: UTF8.self)))
                paste = nil
                return search + end.count
            }
            search += 1
        }
        var keep = min(end.count - 1, pending.count - index)
        while keep > 0, !pending[(pending.count - keep)...].elementsEqual(end[..<keep]) { keep -= 1 }
        paste?.append(contentsOf: pending[index..<pending.count - keep])
        pending.removeSubrange(index..<pending.count - keep)
        return nil
    }

    private mutating func step(at index: Int) -> Step {
        let byte = pending[index]
        switch byte {
        case Self.escape: return escapeSequence(at: index)
        case 0x0D: return key(.enter)
        case 0x09: return key(.tab)
        case 0x7F: return key(.backspace)
        case 0x01...0x1A: return key(.control(Character(Unicode.Scalar(byte + 0x60))))
        case 0x20...0x7E: return key(.character(Character(Unicode.Scalar(byte))))
        case 0x80...: return scalar(at: index)
        default: return .events([], consumed: 1)
        }
    }

    private func key(_ key: TerminalKey, consumed: Int = 1) -> Step {
        .events([.key(key)], consumed: consumed)
    }

    private func scalar(at index: Int) -> Step {
        let lead = pending[index]
        let length = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 0
        guard length > 0 else { return .events([], consumed: 1) }
        guard index + length <= pending.count else {
            return pending[(index + 1)...].allSatisfy { $0 & 0xC0 == 0x80 } ? .incomplete : .events([], consumed: 1)
        }
        let decoded = String(decoding: pending[index..<index + length], as: UTF8.self)
        guard decoded.unicodeScalars.count == 1, let character = decoded.first, character != "\u{FFFD}" else { return .events([], consumed: 1) }
        return key(.character(character), consumed: length)
    }

    private mutating func escapeSequence(at index: Int) -> Step {
        guard index + 1 < pending.count else { return .incomplete }
        switch pending[index + 1] {
        case 0x5B: return controlSequence(at: index)
        case 0x5F: return applicationCommand(at: index)
        case 0x4F:
            guard index + 2 < pending.count else { return .incomplete }
            return .events(Self.cursorKey(pending[index + 2]).map { [.key($0)] } ?? [], consumed: 3)
        default: return key(.escape)
        }
    }

    private func applicationCommand(at index: Int) -> Step {
        let start = index + 2
        guard let end = pending[start...].firstIndex(of: Self.escape), end + 1 < pending.count else { return .incomplete }
        guard pending[end + 1] == UInt8(ascii: "\\") else { return .events([], consumed: end - index) }
        let consumed = end + 2 - index
        let command = pending[start..<end]
        guard command.first == UInt8(ascii: "G"), let separator = command.firstIndex(of: UInt8(ascii: ";")) else {
            return .events([], consumed: consumed)
        }
        var fields = command[(start + 1)..<separator]
        while !fields.isEmpty {
            let next = fields.firstIndex(of: UInt8(ascii: ",")) ?? separator
            if fields[..<next].elementsEqual(Self.kittyID) {
                return .events([.kittySupported(command[(separator + 1)...].elementsEqual("OK".utf8))], consumed: consumed)
            }
            if next == separator { break }
            fields = fields[(next + 1)...]
        }
        return .events([], consumed: consumed)
    }

    private mutating func controlSequence(at index: Int) -> Step {
        var cursor = index + 2
        while cursor < pending.count, (0x20...0x3F).contains(pending[cursor]) { cursor += 1 }
        guard cursor < pending.count else { return .incomplete }
        let final = pending[cursor]
        guard (0x40...0x7E).contains(final) else { return .events([], consumed: cursor - index) }
        let parameters = pending[(index + 2)..<cursor]
        return .events(interpret(parameters, final: final), consumed: cursor - index + 1)
    }

    private mutating func interpret(_ parameters: ArraySlice<UInt8>, final: UInt8) -> [TerminalEvent] {
        if parameters.first == UInt8(ascii: "<") {
            guard final == UInt8(ascii: "M") || final == UInt8(ascii: "m") else { return [] }
            return Self.pointer(Self.numbers(parameters.dropFirst()), released: final == UInt8(ascii: "m")).map { [.pointer($0)] } ?? []
        }
        let values = Self.numbers(parameters)
        switch final {
        case UInt8(ascii: "I") where parameters.isEmpty: return [.focus(true)]
        case UInt8(ascii: "O") where parameters.isEmpty: return [.focus(false)]
        case UInt8(ascii: "t"):
            guard values.count >= 5, values[0] == Self.sizeReportCode else { return [] }
            return [.resize(TerminalSize(rows: values[1], columns: values[2], pixelWidth: values[4], pixelHeight: values[3]))]
        case UInt8(ascii: "~"):
            if values.first == Self.pasteBeginCode {
                paste = []
                return []
            }
            return values.first.flatMap(Self.editingKey).map { [.key($0)] } ?? []
        default:
            return Self.cursorKey(final).map { [.key($0)] } ?? []
        }
    }

    private static func pointer(_ values: [Int], released: Bool) -> PointerReport? {
        guard values.count == 3 else { return nil }
        let code = values[0]
        let button = code & buttonMask
        let kind: PointerReport.Kind
        if code & wheelBit != 0 {
            guard button < 2 else { return nil }
            kind = .wheel(lines: button == 0 ? -1 : 1)
        } else if code & motionBit != 0 {
            guard button == 0 || button == buttonMask else { return nil }
            kind = button == 0 ? .drag : .hover
        } else {
            guard button == 0 else { return nil }
            kind = released ? .release : .press
        }
        return PointerReport(kind: kind, x: values[1], y: values[2], option: code & optionBit != 0)
    }

    private static func numbers(_ parameters: ArraySlice<UInt8>) -> [Int] {
        parameters.split(separator: UInt8(ascii: ";"), omittingEmptySubsequences: false).map { field in
            field.prefix { (0x30...0x39).contains($0) }.reduce(0) { ($0 &* 10) &+ Int($1 - 0x30) }
        }
    }

    private static func cursorKey(_ final: UInt8) -> TerminalKey? {
        switch final {
        case UInt8(ascii: "A"): .up
        case UInt8(ascii: "B"): .down
        case UInt8(ascii: "C"): .right
        case UInt8(ascii: "D"): .left
        case UInt8(ascii: "H"): .home
        case UInt8(ascii: "F"): .end
        default: nil
        }
    }

    private static func editingKey(_ code: Int) -> TerminalKey? {
        switch code {
        case 1, 7: .home
        case 3: .forwardDelete
        case 4, 8: .end
        case 5: .pageUp
        case 6: .pageDown
        default: nil
        }
    }
}
