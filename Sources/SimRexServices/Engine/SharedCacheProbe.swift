import Foundation
import SimRexCore

struct SharedCacheProbe: Sendable {
    static let tool = "/usr/bin/footprint"
    static let threshold: Double = 16 * 1_048_576
    static let settleSeconds: TimeInterval = 30

    let runner: any CommandRunning

    func isUnshared(pid: pid_t) async -> Bool? {
        guard let output = try? await runner.run(Command(Self.tool, ["-p", String(pid)]), deadline: .after(.seconds(10))), output.succeeded else { return nil }
        return Self.dirtyConstantData(output.text).map { $0 > Self.threshold }
    }

    static func dirtyConstantData(_ text: String) -> Double? {
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 3, fields.last == "__DATA_CONST", let amount = Double(fields[0]) else { continue }
            switch fields[1] {
            case "B": return amount
            case "KB": return amount * 1024
            case "MB": return amount * 1_048_576
            case "GB": return amount * 1_073_741_824
            default: continue
            }
        }
        return nil
    }
}
