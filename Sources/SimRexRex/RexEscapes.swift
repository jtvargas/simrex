import CryptoKit
import Foundation

public enum RexStatus {
    public enum State: String, Sendable {
        case idle
        case working
        case blocked
        case done
        case error
    }

    private static let messageBytes = 2000

    public static func report(_ state: State, message: String, progress: Int? = nil) -> String {
        var fields = ["state=\(state.rawValue)", "app=simrex"]
        if let progress, state == .working { fields.append("progress=\(min(100, max(0, progress)))") }
        fields.append("msg=\(encode(message))")
        return "\u{1B}]7501;\(fields.joined(separator: ":"))\u{1B}\\"
    }

    public static let clear = "\u{1B}]7501;state=clear\u{1B}\\"

    private static func encode(_ message: String) -> String {
        let line = String(String.UnicodeScalarView(message.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        var end = line.startIndex
        var size = 0
        for index in line.indices {
            size += line[index].utf8.count
            guard size <= messageBytes else { break }
            end = line.index(after: index)
        }
        return Data(line[..<end].utf8).base64EncodedString()
    }
}

public struct RexResume: Sendable {
    private let token: String

    public init?(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let token = environment["OSC7577_TOKEN"], !token.isEmpty else { return nil }
        self.token = token
        unsetenv("OSC7577_TOKEN")
    }

    public init(token: String) {
        self.token = token
    }

    public func report(arguments: [String], pid: Int32 = ProcessInfo.processInfo.processIdentifier, time: Int = Int(Date().timeIntervalSince1970)) -> String {
        let argv = arguments.map { Data($0.utf8).base64EncodedString() }.joined(separator: ",")
        return sequence("pid=\(pid):time=\(time):argv=\(argv)")
    }

    public func clear(pid: Int32 = ProcessInfo.processInfo.processIdentifier, time: Int = Int(Date().timeIntervalSince1970)) -> String {
        sequence("pid=\(pid):time=\(time):clear=1")
    }

    private func sequence(_ body: String) -> String {
        let mac = SHA256.hash(data: Data((body + ":" + token).utf8)).map { String(format: "%02x", $0) }.joined()
        return "\u{1B}]7577;\(body):mac=\(mac)\u{1B}\\"
    }
}
