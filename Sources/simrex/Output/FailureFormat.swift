import Foundation
import SimRexCore

enum FailureFormat {
    static func text(_ failure: ToolFailure, sim: String? = nil) -> String {
        let message = ListedFailure.text(failure) ?? failure.message
        return failure.hint.map { "\(message)\n\(CommandHints.line($0, sim: sim))" } ?? message
    }
}

enum ListedFailure {
    private static let renderers: [String: (JSONValue) -> String] = ["build_failed": buildError, "ambiguous": element]

    static func text(_ failure: ToolFailure) -> String? {
        guard let render = renderers[failure.code], let start = failure.message.range(of: ": ["),
              let end = failure.message.range(of: "]", options: .backwards), start.upperBound <= end.lowerBound else { return nil }
        let list = failure.message[failure.message.index(before: start.upperBound)..<end.upperBound]
        guard let items = (try? JSONValue.parse(String(list)))?.arrayValue else { return nil }
        let head = failure.message[..<start.lowerBound].replacingOccurrences(of: " 1 error(s)", with: " 1 error").replacingOccurrences(of: " error(s)", with: " errors")
        return ([head + failure.message[end.upperBound...]] + items.map { "  " + render($0) }).joined(separator: "\n")
    }

    private static func buildError(_ error: JSONValue) -> String {
        let text = error["message"].stringValue ?? error.serialized
        guard let file = error["file"].stringValue else { return text }
        return "\(file)\(error["line"].intValue.map { ":\($0)" } ?? ""): \(text)"
    }

    private static func element(_ element: JSONValue) -> String {
        let frame = element["frame"].arrayValue?.compactMap(\.doubleValue).map { String(Int($0.rounded())) }
        return [element["type"].stringValue, element["label"].stringValue.map { "\"\($0)\"" }, element["id"].stringValue.map { "id=\($0)" },
                frame.flatMap { $0.count == 4 ? "\($0[0]),\($0[1]) \($0[2])×\($0[3])" : nil }].compactMap { $0 }.joined(separator: "  ")
    }
}
