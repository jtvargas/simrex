import Foundation
import SimRexCore

enum LogLevel: Int, Sendable, Comparable, CaseIterable {
    case debug, info, standard, error, fault

    static func < (left: LogLevel, right: LogLevel) -> Bool { left.rawValue < right.rawValue }

    var name: String {
        switch self {
        case .debug: "debug"
        case .info: "info"
        case .standard: "default"
        case .error: "error"
        case .fault: "fault"
        }
    }

    init?(name: String) {
        guard let level = LogLevel.allCases.first(where: { $0.name == name.lowercased() }) else { return nil }
        self = level
    }
}

struct LogTimestamp: Sendable, Equatable {
    let iso: String
    let milliseconds: Int64

    init?(_ raw: String) {
        let bytes = Array(raw.utf8)
        func number(_ range: Range<Int>) -> Int? {
            guard range.upperBound <= bytes.count else { return nil }
            var value = 0
            for index in range {
                let digit = Int(bytes[index]) - 48
                guard (0...9).contains(digit) else { return nil }
                value = value * 10 + digit
            }
            return value
        }
        guard bytes.count >= 19, bytes[10] == UInt8(ascii: " "),
              let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
              let hour = number(11..<13), let minute = number(14..<16), let second = number(17..<19)
        else { return nil }

        var index = 19
        var fraction = 0
        var digits = 0
        if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
            index += 1
            while index < bytes.count, (48...57).contains(bytes[index]) {
                if digits < 3 {
                    fraction = fraction * 10 + Int(bytes[index]) - 48
                    digits += 1
                }
                index += 1
            }
        }
        while digits < 3 {
            fraction *= 10
            digits += 1
        }
        while index < bytes.count, bytes[index] == UInt8(ascii: " ") { index += 1 }

        var offset = 0
        var zone = "Z"
        if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-"),
           let hours = number(index + 1..<index + 3), let minutes = number(index + 3..<index + 5) {
            let negative = bytes[index] == UInt8(ascii: "-")
            offset = (hours * 3600 + minutes * 60) * (negative ? -1 : 1)
            zone = (negative ? "-" : "+") + LogTimestamp.padded(hours, 2) + ":" + LogTimestamp.padded(minutes, 2)
        }

        let days = LogTimestamp.daysFromCivil(year: year, month: month, day: day)
        milliseconds = Int64(days * 86_400 + hour * 3600 + minute * 60 + second - offset) * 1000 + Int64(fraction)
        iso = String(decoding: bytes[0..<10], as: UTF8.self) + "T" + String(decoding: bytes[11..<19], as: UTF8.self)
            + "." + LogTimestamp.padded(fraction, 3) + zone
    }

    private static func padded(_ value: Int, _ width: Int) -> String {
        let text = String(value)
        return String(repeating: "0", count: max(0, width - text.count)) + text
    }

    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let shifted = month <= 2 ? year - 1 : year
        let era = (shifted >= 0 ? shifted : shifted - 399) / 400
        let yearOfEra = shifted - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }
}

struct LogEventKey: Sendable, Hashable {
    let machTimestamp: UInt64
    let pid: Int
    let threadID: UInt64
}

struct LogRecord: Sendable, Equatable {
    static let messageLimit = 2000

    var seq = 0
    let time: String
    let milliseconds: Int64
    let level: LogLevel
    let process: String
    let pid: Int
    let subsystem: String
    let category: String
    let message: String
    let cut: Bool
    let key: LogEventKey
    let byteCount: Int

    init(time: LogTimestamp, level: LogLevel, process: String, pid: Int, subsystem: String, category: String, message: String,
         key: LogEventKey) {
        let (kept, cut) = LogRecord.cut(message)
        self.time = time.iso
        self.milliseconds = time.milliseconds
        self.level = level
        self.process = process
        self.pid = pid
        self.subsystem = subsystem
        self.category = category
        self.message = kept
        self.cut = cut
        self.key = key
        let escapes = kept.utf8.reduce(0) { $0 + ($1 < 0x20 ? 5 : $1 == 0x22 || $1 == 0x5C || $1 == 0x2F ? 1 : 0) }
        self.byteCount = 104 + time.iso.utf8.count + process.utf8.count + subsystem.utf8.count + category.utf8.count + kept.utf8.count + escapes
    }

    var json: JSONValue {
        var object: [String: JSONValue] = [
            "seq": JSONValue(seq), "t": .string(time), "lvl": .string(level.name), "proc": .string(process),
            "pid": JSONValue(pid), "msg": .string(message),
        ]
        if !subsystem.isEmpty { object["sub"] = .string(subsystem) }
        if !category.isEmpty { object["cat"] = .string(category) }
        if cut { object["cut"] = true }
        return .object(object)
    }

    private static func cut(_ message: String) -> (String, Bool) {
        let utf8 = message.utf8
        guard utf8.count > messageLimit else { return (message, false) }
        var end = utf8.index(utf8.startIndex, offsetBy: messageLimit)
        while end > utf8.startIndex, utf8[end] & 0xC0 == 0x80 { utf8.formIndex(before: &end) }
        return (String(message[..<end]), true)
    }
}
