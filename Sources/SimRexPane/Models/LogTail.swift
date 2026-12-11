import SimRexCore

struct LogTail {
    enum Level: String, Equatable, Sendable {
        case debug
        case info
        case standard = "default"
        case error
        case fault
    }

    struct Line: Equatable, Sendable {
        var time: String
        var level: Level
        var process: String
        var message: String
    }

    static let capacity = 2000
    private static let pageLimit = 200
    private static let clockStart = 11
    private static let clockLength = 12

    private(set) var lines: [Line] = []
    private(set) var errorsOnly = false
    private(set) var appOnly = false
    private(set) var focus: [String] = []
    private(set) var generation = 0
    private(set) var dropped = 0
    private(set) var streamAlive: Bool?
    private var cursor: String?

    var query: JSONValue {
        var query: JSONValue = ["limit": JSONValue(Self.pageLimit)]
        if let cursor { query["cursor"] = .string(cursor) }
        if errorsOnly { query["level"] = .string(Level.error.rawValue) }
        query["process"] = JSONValue(appOnly ? focus : [])
        return query
    }

    mutating func append(_ page: JSONValue, generation asked: Int) -> Bool {
        guard asked == generation else { return false }
        if page["reset"].boolValue == true { lines = [] }
        dropped += page["dropped"].intValue ?? 0
        streamAlive = page["stream"]["alive"].boolValue
        for entry in page["lines"].arrayValue ?? [] {
            lines.append(Line(time: Self.clock(entry["t"].stringValue ?? ""), level: Level(rawValue: entry["lvl"].stringValue ?? "") ?? .standard,
                              process: entry["proc"].stringValue ?? "", message: entry["msg"].stringValue ?? ""))
        }
        if lines.count > Self.capacity { lines.removeFirst(lines.count - Self.capacity) }
        if let next = page["next_cursor"].stringValue { cursor = next }
        return page["more"].boolValue == true
    }

    mutating func toggleErrors() {
        errorsOnly.toggle()
        restart()
    }

    mutating func toggleApp(focus executables: [String]) -> Bool {
        guard appOnly || !executables.isEmpty else { return false }
        appOnly.toggle()
        focus = executables
        restart()
        return true
    }

    private mutating func restart() {
        lines = []
        cursor = nil
        dropped = 0
        generation += 1
    }

    private static func clock(_ stamp: String) -> String {
        let characters = Array(stamp)
        guard characters.count >= clockStart + clockLength else { return stamp }
        return String(characters[clockStart..<clockStart + clockLength])
    }
}
