import Foundation
import Synchronization
import Testing
@testable import SimRexCore
@testable import SimRexServices

@Suite struct ServicesTests {
    private let catalog: ServiceCatalog

    init() throws {
        catalog = try ServiceCatalog.load()
    }

    @Test func desiredLeavesOverlappingCategoryAndKeptLabelsOn() throws {
        let profile = ProfileSpec(except: ["icloud"], keep: ["com.apple.apsd"])
        let desired = profile.desired(for: .iOS, catalog)
        let icloud = try #require(catalog.category("icloud"))

        #expect(desired.isDisjoint(with: icloud.labels))
        #expect(!desired.contains("com.apple.amsaccountsd"))
        #expect(!desired.contains("com.apple.apsd"))
        #expect(desired.contains("com.apple.storekitd"))
        #expect(desired.count == catalog.slimmable.count - icloud.labels.count - 1)
        #expect(desired.isDisjoint(with: catalog.alwaysEnabled.keys))
        #expect(ProfileSpec.stock.desired(for: .iOS, catalog).isEmpty)
        #expect(ProfileSpec.slim.desired(for: .iOS, catalog) == catalog.slimmable)
        #expect(!ProfileSpec.slim.desired(for: .watchOS, catalog).contains("com.apple.homed"))
    }

    @Test func deltaTouchesOnlyManagedLabels() {
        let profile = ProfileSpec(except: ["icloud"], keep: ["com.apple.apsd"])
        let desired = profile.desired(for: .iOS, catalog)
        let current = desired.subtracting(["com.apple.storekitd"]).union(["com.apple.cloudd", "com.apple.apsd", "com.apple.nanonewscd", "com.apple.assistantd"])
        let delta = ProfileDelta(current: current, desired: desired, managed: catalog.managed)

        #expect(delta.toDisable == ["com.apple.storekitd"])
        #expect(delta.toEnable == ["com.apple.apsd", "com.apple.assistantd", "com.apple.cloudd"])
        #expect(ProfileDelta(current: desired.union(["com.apple.nanonewscd"]), desired: desired, managed: catalog.managed).isEmpty)
    }

    @Test func storeMergeKeepsForeignAndExplicitlyEnabledKeys() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("simrex-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OverrideStore(root: root.path)
        let udid = "0F0F0F0F-0000-4000-8000-000000000001"
        try FileManager.default.createDirectory(atPath: store.directory(udid), withIntermediateDirectories: true)
        let seeded: [String: Any] = ["com.example.foreign": true, "com.apple.nanonewscd": false, "com.apple.apsd": true, "com.apple.swcd": false, "odd": 3]
        try PropertyListSerialization.data(fromPropertyList: seeded, format: .binary, options: 0).write(to: URL(fileURLWithPath: store.path(udid)))

        try store.merge(udid: udid, disable: ["com.apple.storekitd", "com.apple.swcd"], enable: ["com.apple.apsd"])

        #expect(try store.readEntries(udid: udid) == [
            "com.example.foreign": true, "com.apple.nanonewscd": false, "com.apple.apsd": false, "com.apple.swcd": true, "com.apple.storekitd": true,
        ])
        #expect(try store.readDisabled(udid: udid) == ["com.example.foreign", "com.apple.swcd", "com.apple.storekitd"])

        let first = try Data(contentsOf: URL(fileURLWithPath: store.path(udid)))
        try store.merge(udid: udid, disable: ["com.apple.swcd", "com.apple.storekitd"], enable: ["com.apple.apsd"])
        #expect(try Data(contentsOf: URL(fileURLWithPath: store.path(udid))) == first)
        #expect(OverrideStore.serialize(["b": true, "a": false]) == OverrideStore.serialize(["a": false, "b": true]))
        #expect(String(decoding: first, as: UTF8.self).contains("\t<key>com.apple.apsd</key>\n\t<false/>\n"))
    }

    @Test func printDisabledParserCountsOnlyDisabledRows() {
        let sample = "\n\tdisabled services = {\n\t\t\"com.apple.MapKit.SnapshotService\" => disabled\n\t\t\"com.apple.assistant_service\" => enabled\n\t}\n"
        #expect(LaunchctlOutput.disabled(sample) == ["com.apple.MapKit.SnapshotService"])
        #expect(LaunchctlOutput.disabled("\tdisabled services = (no disabled services)\n").isEmpty)
        #expect(LaunchctlOutput.disabled("\t\"com.apple.a\" => true\n\t\"com.apple.b\" => false\nWarning: Please switch to user/foreground/<label>\n") == ["com.apple.a"])
    }

    @Test func launchctlListParserKeepsPidsOfRunningJobs() {
        let sample = "PID\tStatus\tLabel\n-\t0\tcom.apple.progressd\n3977\t0\tUIKitApplication:com.apple.family[a658][rb-legacy]\n3778\t0\tcom.apple.homed\n"
        let jobs = LaunchctlOutput.jobs(sample)
        #expect(jobs.loaded == ["com.apple.progressd", "UIKitApplication:com.apple.family[a658][rb-legacy]", "com.apple.homed"])
        #expect(jobs.pids == ["UIKitApplication:com.apple.family[a658][rb-legacy]": 3977, "com.apple.homed": 3778])
    }

    @Test func enabledNeighboursKeepLabelsSharedWithAFullyEnabledCategory() throws {
        let other = try #require(catalog.category("other"))
        let disabled = Set(other.labels)
        let shared: Set<String> = ["com.apple.amsaccountsd", "com.apple.amsengagementd", "com.apple.amsondevicestoraged"]

        #expect(catalog.enabledNeighbours(disabling: ["store"], individually: [], disabled: disabled) == shared)
        #expect(catalog.enabledNeighbours(disabling: ["store"], individually: ["com.apple.amsaccountsd"], disabled: disabled)
            == shared.subtracting(["com.apple.amsaccountsd"]))
        #expect(catalog.enabledNeighbours(disabling: ["store", "icloud"], individually: [], disabled: disabled).isEmpty)
        #expect(catalog.enabledNeighbours(disabling: ["store"], individually: [], disabled: disabled.union(["com.apple.cloudd"])).isEmpty)
    }

    @Test func jobPlistsAreFoundByLabelInEveryLaunchFolder() throws {
        let runtime = try RuntimeFixture()
        defer { runtime.remove() }
        let transfer = try runtime.job("com.apple.imcore.imtransferagent", file: "com.apple.imtransferagent", folder: "LaunchDaemons")
        let poster = try runtime.job("com.apple.PosterBoard", folder: "LaunchAngels")
        let push = try runtime.job("com.apple.apsd")
        _ = try runtime.job("com.apple.unmanaged", file: "com.apple.storekitd")
        try Data("not a plist".utf8).write(to: URL(fileURLWithPath: push).deletingLastPathComponent().appendingPathComponent("com.apple.swcd.plist"))

        let found = JobPlists(runtimeRoot: runtime.root.path, labels: catalog.managed)
            .resolve(["com.apple.imcore.imtransferagent", "com.apple.PosterBoard", "com.apple.apsd", "com.apple.storekitd", "com.apple.swcd"])
        #expect(found == ["com.apple.imcore.imtransferagent": transfer, "com.apple.PosterBoard": poster, "com.apple.apsd": push])
    }

    @Test func aLabelThatNeverAnswersIsReportedWhileTheRestStart() async throws {
        let runtime = try RuntimeFixture()
        defer { runtime.remove() }
        _ = try runtime.job("com.apple.apsd")
        _ = try runtime.job("com.apple.itunesstored")
        let labels = ["com.apple.apsd", "com.apple.itunesstored", "com.apple.siri.context.service"]
        let launchd = FakeLaunchd(disabled: Set(labels), silent: ["enable system/com.apple.siri.context.service"])

        let outcome = try await runtime.lever(launchd, catalog).start(labels, deadline: .after(.seconds(2)))

        #expect(outcome.stillDisabled == ["com.apple.siri.context.service"])
        #expect(outcome.failures.keys.sorted() == ["com.apple.siri.context.service"])
        #expect(outcome.changed == ["com.apple.apsd", "com.apple.itunesstored"])
        #expect(launchd.loaded == ["com.apple.apsd", "com.apple.itunesstored"])
    }

    @Test func aStaleHintIsCorrectedByTheReadBack() async throws {
        let runtime = try RuntimeFixture()
        defer { runtime.remove() }
        _ = try runtime.job("com.apple.apsd")
        let labels = ["com.apple.apsd", "com.apple.siri.context.service"]
        let launchd = FakeLaunchd(disabled: ["com.apple.siri.context.service"], loaded: ["com.apple.apsd"])
        let stale = ServiceSnapshot(disabled: ["com.apple.apsd"], jobs: LaunchdJobs(loaded: ["com.apple.siri.context.service"]))

        let outcome = try await runtime.lever(launchd, catalog).start(labels, assuming: stale, deadline: .after(.seconds(30)))

        #expect(outcome.stillDisabled.isEmpty)
        #expect(outcome.snapshot.disabled.isEmpty)
        #expect(launchd.disabled.isEmpty)
    }

    @Test func stoppingLeavesIdleServicesWithoutAJobPlistAlone() async throws {
        let runtime = try RuntimeFixture()
        defer { runtime.remove() }
        _ = try runtime.job("com.apple.apsd")
        let labels = ["com.apple.apsd", "com.apple.siri.context.service"]
        let idle = FakeLaunchd(disabled: Set(labels), loaded: ["com.apple.siri.context.service"])
        let busy = FakeLaunchd(disabled: Set(labels), loaded: ["com.apple.siri.context.service"], running: ["com.apple.siri.context.service"])

        _ = try await runtime.lever(idle, catalog).stop(labels, deadline: .after(.seconds(30)))
        _ = try await runtime.lever(busy, catalog).stop(labels, deadline: .after(.seconds(30)))

        #expect(idle.changes.isEmpty)
        #expect(busy.changes == ["disable system/com.apple.siri.context.service", "bootout system/com.apple.siri.context.service"])
    }

    @Test func doctorFailsAFeatureWhoseDaemonIsEnabledButNotLoaded() async throws {
        let runtime = try RuntimeFixture()
        defer { runtime.remove() }
        _ = try runtime.job("com.apple.apsd")
        _ = try runtime.job("com.apple.swcd")
        let launchd = FakeLaunchd(disabled: [], loaded: ["com.apple.swcd"])
        let snapshot = try await runtime.lever(launchd, catalog).snapshot(deadline: .after(.seconds(30)))
        let features = try [#require(catalog.feature("push")), #require(catalog.feature("universal-links"))]

        let checks = catalog.doctor(features, disabled: snapshot.disabled, dormant: snapshot.dormant)

        #expect(checks.map(\.ok) == [false, true])
        #expect(checks.first?.dormant == ["com.apple.apsd"])
    }

    private func controller(saved profile: ProfileSpec, _ launchd: FakeLaunchd, _ ledger: SavedProfiles) -> ServiceController {
        let record = SimRecord(udid: "fixture", name: "fixture", deviceType: "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro",
                               runtime: "com.apple.CoreSimulator.SimRuntime.iOS-27-2", setPath: "/nonexistent", phase: .kept, policy: .keep,
                               profile: profile, idleSeconds: 60)
        let toolchain = Toolchain(developerDir: "", simctl: "simctl", xcodebuild: "", idbCompanion: nil, idb: nil, rex: nil, selfPath: "")
        let context = SimContext(record: record, home: Home(root: FileManager.default.temporaryDirectory), toolchain: toolchain, runner: launchd,
                                 streamer: SystemCommandStreamer(), events: ledger, footprint: ledger, profiles: ledger)
        return ServiceController(context: context, catalog: catalog)
    }

    @Test func overlappingNamesRequireScopeBeforeAnyToggleButRequirementsPreferFeatures() async throws {
        let launchd = FakeLaunchd(disabled: catalog.slimmable)
        let ledger = SavedProfiles()
        let controller = controller(saved: .slim, launchd, ledger)
        let failure = await #expect(throws: ToolFailure.self) {
            try await controller.enable(ids: ["push", "icloud"], labels: [], persist: true, deadline: .after(.seconds(30)))
        }
        #expect(failure?.code == "ambiguous_service")
        #expect(failure?.hint?.contains("feature:icloud") == true)
        #expect(failure?.hint?.contains("category:icloud") == true)
        #expect(launchd.changes.isEmpty)
        #expect(ledger.saved.isEmpty)

        let selector = ServiceSelector(catalog: catalog)
        #expect(try selector.toggles(ids: ["feature:icloud"], labels: []).labels == ["com.apple.cloudd"])
        #expect(try selector.toggles(ids: ["category:icloud"], labels: []).categories == ["icloud"])
        let requirements = try selector.features(ids: ["icloud", "category:icloud"])
        #expect(requirements.features.first?.labels == ["com.apple.cloudd"])
        #expect(requirements.features.last?.labels == catalog.category("icloud")?.labels)
        #expect(requirements.features.first?.id != requirements.features.last?.id)
    }

    @Test func failedPersistenceDoesNotAdvanceTheSavedProfileOrSuppressARetry() async throws {
        let launchd = FakeLaunchd(disabled: [], loaded: ["com.apple.apsd"])
        let ledger = SavedProfiles()
        ledger.failNextSave()
        let controller = controller(saved: .slim, launchd, ledger)
        let failure = await #expect(throws: ToolFailure.self) {
            try await controller.require(ids: ["push"], persist: true, deadline: .after(.seconds(30)))
        }
        #expect(failure?.code == "profile_not_saved")
        #expect(ledger.saved.isEmpty)
        let retry = try await controller.require(ids: ["push"], persist: true, deadline: .after(.seconds(30)))
        #expect(retry["persisted"] == true)
        #expect(ledger.saved == [ProfileSpec(name: "slim", keep: ["com.apple.apsd"])])
    }

    @Test func enabledButUnloadedIsNotReadyAndOnlyAFailedStartSuggestsRestart() async throws {
        let launchd = FakeLaunchd(disabled: ["com.apple.apsd"], loaded: ["com.apple.swcd", "com.apple.cloudd"], running: ["com.apple.cloudd"])
        let ledger = SavedProfiles()
        let controller = controller(saved: .slim, launchd, ledger)
        let ids = ["push", "universal-links", "icloud", "health"]
        let before = try await controller.doctor(ids: ids, deadline: .after(.seconds(30)))
        #expect(before["counts"] == ["total": 4, "disabled": 1, "enabled": 3, "loaded": 2, "running": 1, "not_loaded": 1, "restart_required": 0])
        let result = try await controller.require(ids: ["push"], persist: true, deadline: .after(.seconds(30)))
        #expect(result["ok"] == false)
        #expect(result["persisted"] == false)
        #expect(result["needs_reboot"] == true)
        #expect(result["features"].arrayValue?.first?["not_loaded"] == ["com.apple.apsd"])
        #expect(ledger.saved.isEmpty)
        let after = try await controller.doctor(ids: ids, deadline: .after(.seconds(30)))
        #expect(after["counts"]["disabled"] == 0)
        #expect(after["counts"]["not_loaded"] == 2)
        #expect(after["counts"]["restart_required"] == 1)
        #expect(after["features"].arrayValue?.first?["needs_reboot"] == true)
    }

    @Test func persistRefusesToStopAFeatureThatASavedCategoryKeepsOn() async throws {
        let launchd = FakeLaunchd(disabled: [], loaded: ["com.apple.apsd"])
        let ledger = SavedProfiles()
        let controller = controller(saved: ProfileSpec(name: "slim", except: ["store"]), launchd, ledger)

        let failure = await #expect(throws: ToolFailure.self) {
            try await controller.disable(ids: ["push"], labels: [], persist: true, deadline: .after(.seconds(30)))
        }

        #expect(failure?.code == "conflict")
        #expect(ledger.saved.isEmpty)
        #expect(launchd.changes.isEmpty)
    }

    @Test func adoptingAProfileSwitchesTheRunningSimulatorAndSavesIt() async throws {
        let launchd = FakeLaunchd(disabled: catalog.slimmable)
        let ledger = SavedProfiles()
        let controller = controller(saved: .slim, launchd, ledger)
        let wanted = ProfileSpec(name: "slim", except: ["store"], keep: ["com.apple.swcd"])

        let result = try await controller.adopt(["name": "slim", "except": ["store"], "keep": ["com.apple.swcd"]], deadline: .after(.seconds(30)))
        let again = try await controller.adopt(["name": "slim", "except": ["store"], "keep": ["com.apple.swcd"]], deadline: .after(.seconds(30)))

        #expect(launchd.disabled == wanted.desired(for: .iOS, catalog))
        #expect(ledger.saved == [wanted])
        #expect(result["turned_on"].intValue == 15)
        #expect(result["profile_edited"].boolValue == true)
        #expect(again["already"].boolValue == true)
    }

    @Test func addedRequirementsSkipWhatTheProfileAlreadyKeepsOn() throws {
        let seeder = ServiceSeeder(home: Home(root: FileManager.default.temporaryDirectory),
                                   toolchain: Toolchain(developerDir: "", simctl: "simctl", xcodebuild: "", idbCompanion: nil, idb: nil, rex: nil, selfPath: ""),
                                   runner: UnsignedRunner())

        #expect(try seeder.adding(requires: ["push", "universal-links"], to: ProfileSpec(name: "mine", except: ["store"]))
            == ProfileSpec(name: "mine", except: ["store"], keep: ["com.apple.swcd"]))
        #expect(try seeder.adding(requires: ["push"], to: .stock) == .stock)
        #expect(throws: ToolFailure.self) { try seeder.adding(requires: ["bogus"], to: .slim) }
    }

    @Test func adviceComesFromEntitlementsLinkedIntoASimulatorBuild() async throws {
        let entitlements: [String: Any] = [
            "aps-environment": "development", "com.apple.developer.healthkit": true, "com.apple.developer.icloud-services": ["CloudKit"],
            "com.apple.developer.associated-domains": ["applinks:example.com"], "com.apple.security.application-groups": ["group.example"],
        ]
        let blob = try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
        let thin = MachOFixture.executable(entitlements: blob)

        #expect(EmbeddedEntitlements.data(in: thin) == blob)
        #expect(EmbeddedEntitlements.data(in: MachOFixture.universal(thin)) == blob)
        #expect(EmbeddedEntitlements.data(in: MachOFixture.executable(entitlements: blob, claimedLength: 1 << 40)) == nil)
        #expect(EmbeddedEntitlements.data(in: thin.prefix(100)) == nil)
        #expect(EmbeddedEntitlements.data(in: Data("#!/bin/sh\n".utf8)) == nil)

        let app = FileManager.default.temporaryDirectory.appendingPathComponent("simrex-app-\(UUID().uuidString)/Demo.app")
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Demo"], format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        try thin.write(to: app.appendingPathComponent("Demo"))
        #expect(await EntitlementAdvisor.suggestedFeatures(appPath: app.path, runner: UnsignedRunner()) == ["push", "universal-links", "icloud", "health"])

        try MachOFixture.executable(entitlements: Data("<plist><dict><key>aps-environment".utf8)).write(to: app.appendingPathComponent("Demo"))
        #expect(await EntitlementAdvisor.suggestedFeatures(appPath: app.path, runner: UnsignedRunner()).isEmpty)
    }
}

private struct RuntimeFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("simrex-runtime-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func job(_ label: String, file: String? = nil, folder: String = "LaunchDaemons") throws -> String {
        let directory = root.appendingPathComponent("System/Library/\(folder)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(file ?? label).plist")
        try PropertyListSerialization.data(fromPropertyList: ["Label": label], format: .binary, options: 0).write(to: url)
        return url.path
    }

    func lever(_ launchd: FakeLaunchd, _ catalog: ServiceCatalog) -> ServiceSwitch {
        ServiceSwitch(launchctl: LaunchctlClient(udid: "fixture", runner: launchd, simctl: { Command("simctl", $0) }),
                      plists: JobPlists(runtimeRoot: root.path, labels: catalog.managed))
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

private final class FakeLaunchd: CommandRunning {
    private struct State {
        var disabled: Set<String>
        var loaded: Set<String>
        var changes: [String] = []
    }

    private let state: Mutex<State>
    private let running: Set<String>
    private let silent: Set<String>

    init(disabled: Set<String>, loaded: Set<String> = [], running: Set<String> = [], silent: Set<String> = []) {
        state = Mutex(State(disabled: disabled, loaded: loaded))
        self.running = running
        self.silent = silent
    }

    var disabled: Set<String> { state.withLock(\.disabled) }
    var loaded: Set<String> { state.withLock(\.loaded) }
    var changes: [String] { state.withLock(\.changes) }

    func run(_ command: Command, deadline: Deadline) async throws -> CommandOutput {
        let arguments = Array(command.arguments.drop { $0 != "launchctl" }.dropFirst())
        guard !arguments.isEmpty else { return CommandOutput(status: 1, stdout: Data(), stderr: Data()) }
        let line = arguments.joined(separator: " ")
        if silent.contains(line) {
            try? await Task.sleep(for: deadline.remaining)
            throw SimRexError.timedOut(line)
        }
        let text = state.withLock { state in answer(arguments, line, &state) }
        return CommandOutput(status: 0, stdout: Data(text.utf8), stderr: Data())
    }

    private func answer(_ arguments: [String], _ line: String, _ state: inout State) -> String {
        let jobs = arguments.filter { $0.hasSuffix(".plist") }.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
        let target = arguments.last?.split(separator: "/").last.map(String.init) ?? ""
        switch arguments.first {
        case "print-disabled":
            return "\tdisabled services = {\n" + state.disabled.sorted().map { "\t\t\"\($0)\" => disabled\n" }.joined() + "\t}\n"
        case "list":
            return "PID\tStatus\tLabel\n" + state.loaded.sorted().map { "\(running.contains($0) ? "77" : "-")\t0\t\($0)\n" }.joined()
        case "load":
            state.disabled.subtract(jobs)
            state.loaded.formUnion(jobs)
        case "unload":
            state.disabled.formUnion(jobs)
            state.loaded.subtract(jobs)
        case "bootstrap": state.loaded.formUnion(jobs.filter { !state.disabled.contains($0) })
        case "enable": state.disabled.remove(target)
        case "disable": state.disabled.insert(target)
        case "bootout": state.loaded.remove(target)
        default: break
        }
        state.changes.append(line)
        return ""
    }
}

private struct UnsignedRunner: CommandRunning {
    func run(_ command: Command, deadline: Deadline) async throws -> CommandOutput {
        CommandOutput(status: 1, stdout: Data(), stderr: Data())
    }
}

private final class SavedProfiles: EventSink, FootprintRecording, ProfileRecording {
    private let profiles = Mutex<[ProfileSpec]>([])
    private let fail = Mutex(false)

    func failNextSave() { fail.withLock { $0 = true } }

    var saved: [ProfileSpec] { profiles.withLock { $0 } }

    func publish(_ event: HostEvent) {}

    func record(paths: [String], for udid: String) async {}

    func saveProfile(_ profile: ProfileSpec, for udid: String) async throws {
        let shouldFail = fail.withLock { value in
            defer { value = false }
            return value
        }
        if shouldFail { throw CocoaError(.fileWriteOutOfSpace) }
        profiles.withLock { $0.append(profile) }
    }
}

private enum MachOFixture {
    static func executable(entitlements: Data, claimedLength: UInt64? = nil) -> Data {
        var image = Data()
        func word(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { image.append(contentsOf: $0) } }
        func long(_ value: UInt64) { withUnsafeBytes(of: value.littleEndian) { image.append(contentsOf: $0) } }
        func name(_ text: String) { image.append(contentsOf: Array(text.utf8) + [UInt8](repeating: 0, count: 16 - text.utf8.count)) }
        let commandSize: UInt32 = 72 + 80
        for value in [0xFEED_FACF, 0x0100_000C, 0, 2, 1, commandSize, 0, 0] as [UInt32] { word(value) }
        word(0x19)
        word(commandSize)
        name("__TEXT")
        for _ in 0..<4 { long(0) }
        for value in [5, 5, 1, 0] as [UInt32] { word(value) }
        name("__entitlements")
        name("__TEXT")
        long(0)
        long(claimedLength ?? UInt64(entitlements.count))
        word(32 + commandSize)
        for _ in 0..<7 { word(0) }
        return image + entitlements
    }

    static func universal(_ slice: Data) -> Data {
        var image = Data()
        let offset: UInt32 = 4096
        for value in [0xCAFE_BABE, 1, 0x0100_000C, 0, offset, UInt32(slice.count), 12] as [UInt32] {
            withUnsafeBytes(of: value.bigEndian) { image.append(contentsOf: $0) }
        }
        return image + Data(count: Int(offset) - image.count) + slice
    }
}
