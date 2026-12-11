import Foundation

enum LogPredicate {
    static let noisyProcesses = ["backboardd", "runningboardd", "SpringBoard", "log", "SimulatorFrameworkBridge-iOS"]
    private static let accessibilityChatter = "(subsystem == \"com.apple.Accessibility\" AND (messageType == info OR messageType == debug))"

    static func make(focus executables: [String]) -> String {
        let focus = executables.isEmpty ? "" : "(process IN {\(list(executables))} AND NOT \(accessibilityChatter)) OR "
        return "eventType == logEvent AND (\(focus)messageType == error OR messageType == fault OR "
            + "(messageType == default AND NOT process IN {\(list(noisyProcesses))}))"
    }

    private static func list(_ names: [String]) -> String {
        names.map { "\"" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
            .joined(separator: ",")
    }
}
