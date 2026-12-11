import SimRexCore

enum ClientName {
    static func resolve(_ kind: ClientKind, environment: [String: String]) -> String {
        guard kind != .pane else { return kind.rawValue }
        if let product = environment["AI_AGENT"]?.split(separator: "/").first?.trimmingCharacters(in: .whitespaces), !product.isEmpty { return product }
        if environment["CLAUDECODE"] == "1" { return "claude-code" }
        if environment.keys.contains(where: { $0.hasPrefix("CODEX_") }) { return "codex" }
        return kind.rawValue
    }
}
