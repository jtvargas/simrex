import SimRexCore
import SimRexLifecycle

struct SimResolver: Sendable {
    private static let missingCode = "sim_not_found"
    private static let listedNames = 8

    let fleet: Fleet

    func callAsFunction(_ handle: String) async throws -> SimRecord {
        do {
            return try await fleet.resolve(handle)
        } catch var failure as ToolFailure where failure.code == Self.missingCode {
            let names = ((try? await fleet.list(includeSpares: false)) ?? []).map(\.name)
            failure.hint = Self.hint(for: handle, among: names) ?? failure.hint
            throw failure
        }
    }

    static func hint(for handle: String, among names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        if let match = Closest.match(for: handle, among: names) { return "did you mean '\(match)'? call sim_list to see every simulator" }
        let listed = names.sorted().prefix(listedNames).joined(separator: ", ")
        return "simulators that exist: \(listed)\(names.count > listedNames ? ", …" : ""); call sim_up to start another"
    }
}

enum Closest {
    static func match(for wanted: String, among candidates: [String]) -> String? {
        let target = wanted.lowercased()
        guard !target.isEmpty else { return nil }
        if let same = candidates.first(where: { $0.lowercased() == target }) { return same }
        let related = candidates.filter { $0.lowercased().hasPrefix(target) || target.hasPrefix($0.lowercased()) }
        if related.count == 1 { return related[0] }
        let tolerance = max(1, target.count / 3)
        return candidates.map { (name: $0, distance: distance(target, $0.lowercased())) }
            .filter { $0.distance <= tolerance }.min { $0.distance < $1.distance }?.name
    }

    static func distance(_ first: String, _ second: String) -> Int {
        let (source, target) = (Array(first), Array(second))
        var row = Array(0...target.count)
        for (line, letter) in source.enumerated() {
            var diagonal = row[0]
            row[0] = line + 1
            for (column, other) in target.enumerated() {
                let above = row[column + 1]
                row[column + 1] = letter == other ? diagonal : min(diagonal, above, row[column]) + 1
                diagonal = above
            }
        }
        return row[target.count]
    }
}
