import Foundation

struct LogLineParser {
    private struct RawEvent: Decodable {
        let eventType: String
        let messageType: String?
        let timestamp: String
        let processImagePath: String
        let processID: Int
        let threadID: UInt64
        let machTimestamp: UInt64
        let subsystem: String?
        let category: String?
        let eventMessage: String?
    }

    private let decoder = JSONDecoder()

    func parse(_ line: String) -> LogRecord? {
        guard line.utf8.first == UInt8(ascii: "{") else { return nil }
        return parse(Data(line.utf8))
    }

    func parse(_ line: Data) -> LogRecord? {
        guard line.first == UInt8(ascii: "{"),
              let event = try? decoder.decode(RawEvent.self, from: line),
              event.eventType == "logEvent",
              let level = event.messageType.flatMap(LogLevel.init(name:)),
              let time = LogTimestamp(event.timestamp)
        else { return nil }
        let process = event.processImagePath.split(separator: "/").last.map(String.init) ?? event.processImagePath
        return LogRecord(
            time: time, level: level, process: process, pid: event.processID, subsystem: event.subsystem ?? "",
            category: event.category ?? "", message: event.eventMessage ?? "",
            key: LogEventKey(machTimestamp: event.machTimestamp, pid: event.processID, threadID: event.threadID))
    }
}
