import Foundation
import SimRexCore

public func makeAppEngines(
    _ context: SimContext,
    input: (any InputInjecting)?,
    frontmost: (any FrontmostReporting)?,
    suggestFeatures: @escaping @Sendable (String) async -> [String]
) -> [any HostEngine] {
    let focus = FocusRegistry()
    let simctl = Simctl(context: context)
    let settle = LaunchSettle(frontmost: frontmost) { await input?.lastFrameAge() }
    let apps = AppController(simctl: simctl, focus: focus, settle: settle, suggestFeatures: suggestFeatures)
    return [
        AppsEngine(
            apps: apps,
            builder: XcodeBuilder(context: context, apps: apps),
            device: DeviceController(context: context, simctl: simctl, input: input),
            focus: focus),
        LogsEngine(context: context, focus: focus),
    ]
}
