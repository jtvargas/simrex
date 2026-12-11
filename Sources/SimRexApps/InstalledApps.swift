import Foundation
import SimRexCore

struct InstalledApp: Sendable, Equatable {
    let bundleID: String
    let name: String
    let executable: String?
    let isSystem: Bool
}

enum InstalledApps {
    static func parse(listapps data: Data) throws -> [InstalledApp] {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: [String: Any]] else {
            throw SimRexError.invalid("simctl listapps output is not a property list")
        }
        return plist.map { bundleID, entry in
            InstalledApp(
                bundleID: bundleID,
                name: entry["CFBundleDisplayName"] as? String ?? entry["CFBundleName"] as? String ?? bundleID,
                executable: entry["CFBundleExecutable"] as? String,
                isSystem: (entry["ApplicationType"] as? String) != "User")
        }
        .sorted { $0.bundleID < $1.bundleID }
    }

    static func running(launchctlList text: String) -> [String: Int] {
        let prefix = "UIKitApplication:"
        var pids: [String: Int] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let columns = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard columns.count == 3, let pid = Int(columns[0]), columns[2].hasPrefix(prefix) else { continue }
            let label = columns[2].dropFirst(prefix.count)
            pids[String(label.prefix { $0 != "[" })] = pid
        }
        return pids
    }
}
