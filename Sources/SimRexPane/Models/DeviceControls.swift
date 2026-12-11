import SimRexCore

struct DeviceControls: Equatable, Sendable {
    private static let light = "light"
    private static let dark = "dark"
    private static let textSizes = [
        "extra-small", "small", "medium", "large", "extra-large", "extra-extra-large", "extra-extra-extra-large",
        "accessibility-medium", "accessibility-large", "accessibility-extra-large", "accessibility-extra-extra-large",
        "accessibility-extra-extra-extra-large",
    ]
    private static let standardTextSize = 3

    private var appearance = DeviceControls.light
    private var textSize = DeviceControls.standardTextSize

    mutating func flipAppearance() -> JSONValue {
        appearance = appearance == Self.dark ? Self.light : Self.dark
        return ["appearance": .string(appearance)]
    }

    mutating func stepTextSize(by offset: Int) -> JSONValue? {
        let next = textSize + offset
        guard Self.textSizes.indices.contains(next) else { return nil }
        textSize = next
        return ["text_size": .string(Self.textSizes[next])]
    }

    mutating func confirm(_ result: JSONValue) -> String {
        let applied = result["applied"]
        var parts: [String] = []
        if let value = applied["appearance"].stringValue {
            if [Self.light, Self.dark].contains(value) { appearance = value }
            parts.append("Appearance: \(value)")
        }
        if let value = applied["text_size"].stringValue {
            if let index = Self.textSizes.firstIndex(of: value) { textSize = index }
            parts.append("Text size: \(value)")
        }
        return parts.joined(separator: " · ")
    }
}
