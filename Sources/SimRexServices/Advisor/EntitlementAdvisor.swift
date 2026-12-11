import Foundation
import SimRexCore

public enum EntitlementAdvisor {
    public static func suggestedFeatures(appPath: String, runner: any CommandRunning) async -> [String] {
        let info = plist(FileManager.default.contents(atPath: appPath + "/Info.plist"))
        let embedded = (info["CFBundleExecutable"] as? String).map { plist(EmbeddedEntitlements.data(executable: appPath + "/" + $0)) } ?? [:]
        let entitlements = embedded.isEmpty ? await signedEntitlements(appPath: appPath, runner: runner) : embedded
        let evidence = Evidence(entitlements: entitlements, info: info, bundleFiles: (try? FileManager.default.contentsOfDirectory(atPath: appPath)) ?? [])
        return rules.filter { $0.applies(evidence) }.map(\.feature)
    }

    private struct Evidence {
        let entitlements: [String: Any]
        let info: [String: Any]
        let bundleFiles: [String]

        func entitled(_ keys: String...) -> Bool {
            keys.contains { key in
                switch entitlements[key] {
                case nil: false
                case let flag as Bool: flag
                case let list as [Any]: !list.isEmpty
                case let text as String: !text.isEmpty
                default: true
                }
            }
        }

        func declares(_ keys: String...) -> Bool {
            keys.contains { info[$0] != nil }
        }

        func lists(_ key: String, _ value: String) -> Bool {
            (info[key] as? [String])?.contains(value) == true
        }
    }

    private struct Rule: Sendable {
        let feature: String
        let applies: @Sendable (Evidence) -> Bool
    }

    private static let rules: [Rule] = [
        Rule(feature: "push") { $0.entitled("aps-environment") || $0.lists("UIBackgroundModes", "remote-notification") },
        Rule(feature: "storekit") { evidence in
            evidence.entitled("com.apple.developer.in-app-payments") || evidence.bundleFiles.contains { $0.hasSuffix(".storekit") }
        },
        Rule(feature: "universal-links") { $0.entitled("com.apple.developer.associated-domains") },
        Rule(feature: "siri") { $0.entitled("com.apple.developer.siri") || $0.declares("NSSiriUsageDescription") },
        Rule(feature: "icloud") {
            $0.entitled("com.apple.developer.icloud-container-identifiers", "com.apple.developer.ubiquity-container-identifiers",
                        "com.apple.developer.ubiquity-kvstore-identifier", "com.apple.developer.icloud-services")
        },
        Rule(feature: "health") {
            $0.entitled("com.apple.developer.healthkit") || $0.declares("NSHealthShareUsageDescription", "NSHealthUpdateUsageDescription")
        },
        Rule(feature: "homekit") { $0.entitled("com.apple.developer.homekit") || $0.declares("NSHomeKitUsageDescription") },
        Rule(feature: "wallet") {
            $0.entitled("com.apple.developer.pass-type-identifiers", "com.apple.developer.payment-pass-provisioning",
                        "com.apple.developer.contactless-payment-pass-provisioning")
        },
        Rule(feature: "game-center") { $0.entitled("com.apple.developer.game-center") || $0.lists("UIRequiredDeviceCapabilities", "gamekit") },
    ]

    private static func signedEntitlements(appPath: String, runner: any CommandRunning) async -> [String: Any] {
        let command = Command("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", appPath])
        guard let output = try? await runner.run(command, deadline: .after(.seconds(15))), output.succeeded else { return [:] }
        return plist(output.stdout)
    }

    private static func plist(_ data: Data?) -> [String: Any] {
        guard let data, !data.isEmpty else { return [:] }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]) ?? [:]
    }
}
