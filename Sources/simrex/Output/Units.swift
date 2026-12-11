import Foundation

enum Units {
    private static let byteSteps: [(unit: String, size: Double)] = [("GB", 1e9), ("MB", 1e6), ("KB", 1e3)]

    static func bytes(_ count: Double) -> String {
        guard let step = byteSteps.first(where: { count >= $0.size }) else { return "\(Int(count)) B" }
        let scaled = count / step.size
        return scaled >= 100 ? "\(Int(scaled.rounded())) \(step.unit)" : String(format: "%.1f %@", scaled, step.unit)
    }

    static func span(milliseconds: Double) -> String {
        milliseconds < 1000 ? "\(Int(milliseconds)) ms" : String(format: "%.1f s", milliseconds / 1000)
    }

    static func age(seconds: Double) -> String {
        switch seconds {
        case ..<60: "\(Int(max(0, seconds))) s"
        case ..<3600: "\(Int(seconds / 60)) min"
        case ..<86_400: "\(Int(seconds / 3600)) h"
        default: "\(Int(seconds / 86_400)) d"
        }
    }

    static func count(_ number: Int, _ noun: String) -> String {
        "\(number) \(noun)\(number == 1 ? "" : "s")"
    }
}

enum Mark {
    static func state(_ state: String?) -> String {
        switch state {
        case "on", "up", "running", "booted": "●"
        case "partial", "degraded", "warming", "starting": "◐"
        default: "○"
        }
    }
}

enum Next {
    static func line(_ command: String) -> String { "next: \(command)" }
}
