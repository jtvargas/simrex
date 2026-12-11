import ArgumentParser
import Foundation

enum ArgumentOrder {
    private static let groups: [any ParsableCommand.Type] = [UICommand.self, AppCommand.self]
    private static let simArgument = "<sim>"

    static func normalised(_ arguments: [String]) -> [String] {
        guard arguments.count >= 3, let verbs = verbs(of: arguments[0]), !arguments[1].hasPrefix("-"),
              !verbs.contains(arguments[1]), verbs.contains(arguments[2]) else { return arguments }
        var reordered = arguments
        reordered.swapAt(1, 2)
        return reordered
    }

    static func presented(_ help: String) -> String {
        var text = help
        for group in groups.compactMap({ $0.configuration.commandName }) {
            for verb in verbs(of: group) ?? [] {
                text = text.replacingOccurrences(of: "simrex \(group) \(verb) \(simArgument)", with: "simrex \(group) \(simArgument) \(verb)")
            }
        }
        return text
    }

    private static func verbs(of group: String) -> Set<String>? {
        guard let group = groups.first(where: { $0.configuration.commandName == group }) else { return nil }
        return Set(group.configuration.subcommands.compactMap { $0.configuration.commandName })
    }
}
