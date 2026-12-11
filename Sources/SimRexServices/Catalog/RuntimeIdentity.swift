import Foundation

enum SimPlatform: String, Sendable {
    case iOS
    case tvOS
    case watchOS
    case visionOS
}

struct RuntimeIdentity: Sendable, Equatable {
    let platform: SimPlatform?
    let version: [Int]

    init(_ runtime: String) {
        let tail = runtime.replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.", with: "")
        let parts = tail.split(separator: "-")
        let family = parts.first.map(String.init) ?? ""
        platform = family == "xrOS" ? .visionOS : SimPlatform(rawValue: family)
        version = parts.dropFirst().prefix { $0.allSatisfy(\.isNumber) }.compactMap { Int($0) }
    }
}
