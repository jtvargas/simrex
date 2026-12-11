import Foundation
import SimRexCore

public struct ServiceSeeder: ServiceProvisioning {
    private let home: Home
    private let runner: any CommandRunning
    private let store = OverrideStore()

    public init(home: Home, toolchain: Toolchain, runner: any CommandRunning) {
        self.home = home
        self.runner = runner
    }

    public func resolveProfile(named name: String?, requires features: [String]) throws -> ProfileSpec {
        let catalog = try ServiceCatalog.load()
        let base: ProfileSpec = switch name?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case nil, "", ProfileSpec.slim.name: .slim
        case ProfileSpec.stockName: .stock
        case let saved?: try ProfileLibrary(folder: home.profiles, catalog: catalog).load(saved)
        }
        return try adding(requires: features, to: base)
    }

    public func adding(requires features: [String], to profile: ProfileSpec) throws -> ProfileSpec {
        let catalog = try ServiceCatalog.load()
        let (required, categories) = try ServiceSelector(catalog: catalog).features(ids: features)
        let labels = required.filter { !categories.contains($0.id) }.flatMap(\.labels)
        return ProfileEditor(catalog: catalog).enabling(profile, categories: categories, labels: labels)
    }

    public func seed(udid: String, runtime: String, profile: ProfileSpec, deadline: Deadline) async throws {
        let catalog = try ServiceCatalog.load()
        let identity = RuntimeIdentity(runtime)
        let desired = profile.desired(for: identity.platform, catalog)
        guard desired.isEmpty || catalog.persistsOverrides(identity) else { return }
        guard let current = try? store.readDisabled(udid: udid) else { return }
        let delta = ProfileDelta(current: current, desired: desired, managed: catalog.managed)
        guard !delta.isEmpty else { return }
        try await requireShutdown(udid, deadline: deadline)
        try? store.merge(udid: udid, disable: delta.toDisable, enable: delta.toEnable)
    }

    private func requireShutdown(_ udid: String, deadline: Deadline) async throws {
        let probe = try await runner.run(Command("/usr/bin/pgrep", ["-f", "\(udid)/data/var/run/launchd_bootstrap"]), deadline: deadline)
        switch probe.status {
        case 1: return
        case 0:
            throw ToolFailure("conflict", "the simulator is running, so its launchd override store cannot be written",
                              hint: "change services live with services_enable or services_disable, or call sim_down first")
        default:
            throw SimRexError.commandFailed(command: "pgrep", status: probe.status, detail: probe.errorText)
        }
    }
}
