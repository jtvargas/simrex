import Foundation
import SimRexCore

struct AppBundle: Sendable, Equatable {
    let path: String
    let bundleID: String
    let executable: String

    static func read(at path: String) throws -> AppBundle {
        let info = URL(fileURLWithPath: path).appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: info),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String,
              let executable = plist["CFBundleExecutable"] as? String
        else {
            throw ToolFailure(
                "invalid_app", "\(path) is not an app bundle with CFBundleIdentifier and CFBundleExecutable in its Info.plist",
                hint: "pass the .app folder built for the iOS Simulator, or call app_build_run to build one")
        }
        return AppBundle(path: path, bundleID: bundleID, executable: executable)
    }
}
