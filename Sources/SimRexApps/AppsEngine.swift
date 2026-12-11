import Foundation
import SimRexCore

struct AppsEngine: HostEngine {
    let name = "apps"
    let apps: AppController
    let builder: XcodeBuilder
    let device: DeviceController
    let focus: FocusRegistry

    func start() async throws {}

    func stop() async {}

    func handlers() -> [String: ToolHandler] {
        [
            "app_install": { try await apps.install($0) },
            "app_launch": { try await apps.launch($0) },
            "app_terminate": { try await apps.terminate($0) },
            "app_list": { try await apps.list($0) },
            "app_build_run": { try await builder.buildAndRun($0) },
            "device_set": { try await device.set($0) },
            "device_push": { try await device.push($0) },
            "device_open_url": { try await device.openURL($0) },
        ]
    }

    func status() async -> JSONValue {
        var result: JSONValue = ["log_focus": JSONValue(focus.executables)]
        if let progress = builder.progress { result["progress"] = progress }
        return result
    }
}
