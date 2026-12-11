import Foundation
import SimRexCore

actor ServiceController {
    private let context: SimContext
    private let catalog: ServiceCatalog
    private let selector: ServiceSelector
    private let editor: ProfileEditor
    private let report: ServiceReport
    private let library: ProfileLibrary
    private let launchctl: LaunchctlClient
    private let platform: SimPlatform?
    private var profile: ProfileSpec
    private var edited: Bool
    private var rung: ServiceRung
    private var missing: [String] = []
    private var snapshot: ServiceSnapshot?
    private var plists: JobPlists?
    private var sharedCacheUnshared: Bool?
    private var settledSharingd: pid_t?
    private var retiring: Set<String> = []
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(context: SimContext, catalog: ServiceCatalog) {
        self.context = context
        self.catalog = catalog
        platform = RuntimeIdentity(context.record.runtime).platform
        selector = ServiceSelector(catalog: catalog)
        editor = ProfileEditor(catalog: catalog)
        report = ServiceReport(catalog: catalog, exceptions: catalog.exceptions(for: platform))
        library = ProfileLibrary(folder: context.home.profiles, catalog: catalog)
        launchctl = LaunchctlClient(udid: context.udid, runner: context.runner, simctl: { [context] in context.simctl($0) })
        profile = context.record.profile
        edited = library.differsFromNamesake(context.record.profile)
        rung = context.record.profile.isStock ? .stock : .store
    }

    func start() async throws {
        await acquire()
        defer { release() }
        let deadline = Deadline.after(.seconds(180))
        await context.footprint.record(paths: [OverrideStore().directory(context.udid)], for: context.udid)
        let lever = await lever(deadline: deadline)
        let booted = try await lever.snapshot(deadline: deadline)
        let applied = await apply(profile, from: booted, with: lever, deadline: deadline)
        guard !applied.delta.isEmpty else {
            commit(applied.state, rung: applied.desired.isEmpty ? .stock : .store, missing: [])
            return
        }
        let check = applied.check
        let reached: ServiceRung = check.ok
            ? (applied.desired.isEmpty ? .stock : .live)
            : (applied.state.disabled.isDisjoint(with: applied.desired) ? .stock : .degraded)
        commit(applied.state, rung: reached, missing: check.missing)
        let detail = check.ok
            ? "the launchd override store was not honoured at boot; the profile was applied live"
            : "\(check.missing.count) services could not be disabled and \(check.extra.count) could not be enabled"
        context.events.publish(HostEvent(EventName.engine, [
            "engine": "services", "state": JSONValue(check.ok ? "up" : "degraded"), "rung": JSONValue(reached.rawValue), "detail": JSONValue(detail),
        ]))
        publish(applied.state)
    }

    func status() async -> JSONValue {
        let state: ServiceSnapshot?
        if let snapshot { state = snapshot } else {
            state = try? await lever(deadline: .after(.seconds(15))).snapshot(deadline: .after(.seconds(15)))
            if let state { remember(state) }
        }
        let tree = SimProcessTree.capture(udid: context.udid)
        await probeSharedCache(in: tree)
        var result: JSONValue = [
            "profile": JSONValue(profile.name ?? ProfileEditor.customName),
            "profile_edited": JSONValue(edited),
            "rung": JSONValue((state == nil ? ServiceRung.degraded : rung).rawValue),
            "disabled": state.map { JSONValue(report.disabledCount($0)) } ?? .null,
            "managed": JSONValue(report.slimmable.count),
            "processes": tree.map { JSONValue($0.members.count) } ?? .null,
            "bytes": tree.map { JSONValue($0.bytes) } ?? .null,
            "shared_cache_unshared": sharedCacheUnshared.map { JSONValue($0) } ?? .null,
        ]
        if !missing.isEmpty { result["missing"] = JSONValue(missing) }
        return result
    }

    func describe(_ detail: ServiceDetail, deadline: Deadline) async throws -> JSONValue {
        let lever = await lever(deadline: deadline)
        async let reading = lever.snapshot(deadline: deadline)
        if sharedCacheUnshared == nil { await probeSharedCache(in: SimProcessTree.capture(udid: context.udid)) }
        let state = try await reading
        remember(state)
        return summary(detail, state)
    }

    func adopt(_ wanted: JSONValue, deadline: Deadline) async throws -> JSONValue {
        let hint = "send the profile that sim_up resolved, as an object with name, except and keep"
        guard wanted.objectValue != nil else { throw ToolFailure("invalid_profile", "services_adopt needs a profile object", hint: hint) }
        let adopted: ProfileSpec
        do { adopted = try library.parse(Data(wanted.serialized.utf8)) } catch let error as ProfileFormatError {
            throw ToolFailure("invalid_profile", "the profile to adopt is not valid: \(error.reason)", hint: hint)
        }
        await acquire()
        defer { release() }
        let lever = await lever(deadline: deadline)
        let applied = await apply(adopted, from: try await lever.snapshot(deadline: deadline), with: lever, deadline: deadline)
        let switched = !applied.delta.isEmpty
        guard applied.check.ok else {
            settle(applied.state, changed: switched)
            throw ToolFailure("services_not_applied",
                              "\(applied.check.missing.count) services could not be switched off and \(applied.check.extra.count) could not be switched on",
                              hint: "call sim_up again with the same arguments", retryable: true)
        }
        let replaced = adopted != profile
        await save(adopted)
        commit(applied.state, rung: applied.desired.isEmpty ? .stock : switched ? .live : rung, missing: [])
        if switched || replaced { publish(applied.state) }
        var result = report.header(profile: profile, edited: edited, rung: rung, missing: missing, snapshot: applied.state)
        result["ok"] = true
        result["already"] = JSONValue(!switched && !replaced)
        result["turned_on"] = JSONValue(applied.delta.toEnable.count)
        result["turned_off"] = JSONValue(applied.delta.toDisable.count)
        return result
    }

    func enable(ids: [String], labels: [String], persist: Bool, deadline: Deadline) async throws -> JSONValue {
        await acquire()
        defer { release() }
        let selection = try selector.toggles(ids: ids, labels: labels)
        guard !selection.isEmpty else { return Self.toggleResult(changed: [], notStarted: [], stillEnabled: [], persisted: nil) }
        let targets = catalog.covered(categories: selection.categories, labels: selection.labels).sorted()
        let outcome = try await lever(deadline: deadline).start(targets, assuming: snapshot, deadline: deadline)
        settle(outcome.snapshot, changed: !outcome.changed.isEmpty)
        try Self.requireEnabled(outcome)
        if persist { await save(editor.enabling(profile, categories: selection.categories, labels: selection.labels)) }
        return Self.toggleResult(changed: outcome.changed, notStarted: outcome.notStarted, stillEnabled: [], persisted: persist ? true : nil)
    }

    func disable(ids: [String], labels: [String], persist: Bool, deadline: Deadline) async throws -> JSONValue {
        await acquire()
        defer { release() }
        let selection = try selector.toggles(ids: ids, labels: labels)
        guard !selection.isEmpty else { return Self.toggleResult(changed: [], notStarted: [], stillEnabled: [], persisted: nil) }
        if let pinned = selection.namedLabels.first(where: { !report.slimmable.contains($0) }) {
            let reason = catalog.alwaysEnabled[pinned] ?? "this platform needs it"
            throw ToolFailure("never_disabled", "\(pinned) is never disabled: \(reason)", hint: "leave it out and call services_disable again")
        }
        let lever = await lever(deadline: deadline)
        let before = try await lever.snapshot(deadline: deadline)
        let covered = catalog.covered(categories: selection.categories, labels: selection.labels)
        let kept = catalog.enabledNeighbours(disabling: selection.categories, individually: Set(selection.labels), disabled: before.disabled)
        let targets = covered.subtracting(kept).intersection(report.slimmable)
        let edited = persist ? try editor.disabling(profile, categories: selection.categories, named: selection.labels, stopped: targets) : nil
        let outcome = try await lever.stop(targets.sorted(), from: before, deadline: deadline)
        settle(outcome.snapshot, changed: !outcome.changed.isEmpty)
        guard outcome.notDisabled.isEmpty else {
            throw ToolFailure("services_still_enabled",
                              "\(outcome.notDisabled.count) of \(targets.count) disable overrides did not take: \(Self.listing(outcome.notDisabled, outcome.failures))",
                              hint: "call services_status with detail daemons, then services_disable again", retryable: true)
        }
        if let edited { await save(edited) }
        return Self.toggleResult(changed: outcome.changed, notStarted: [], stillEnabled: covered.subtracting(targets).sorted(), persisted: persist ? true : nil)
    }

    func require(ids: [String], persist: Bool, deadline: Deadline) async throws -> JSONValue {
        await acquire()
        defer { release() }
        let (features, categories) = try selector.features(ids: ids)
        guard !features.isEmpty else { return ["ok": true, "already": true, "features": []] }
        let targets = Set(features.flatMap(\.labels)).sorted()
        let outcome = try await lever(deadline: deadline).start(targets, assuming: snapshot, deadline: deadline)
        settle(outcome.snapshot, changed: !outcome.changed.isEmpty)
        let rows = features.map { Self.requirement($0, outcome) }
        let ok = outcome.stillDisabled.isEmpty && outcome.notStarted.isEmpty
        if persist && ok {
            let individual = features.filter { !categories.contains($0.id) }.flatMap(\.labels)
            await save(editor.enabling(profile, categories: categories, labels: individual))
        }
        var result: JSONValue = ["ok": JSONValue(ok), "already": JSONValue(ok && outcome.changed.isEmpty), "features": .array(rows)]
        if persist && ok { result["persisted"] = true }
        if !ok {
            result["hint"] = outcome.stillDisabled.isEmpty
                ? "the services are enabled but launchd has not loaded them; restart the simulator with sim_down then sim_up and requires set"
                : "call services_require again; if it still fails, start the simulator with sim_up and requires set"
        }
        return result
    }

    func doctor(ids: [String], deadline: Deadline) async throws -> JSONValue {
        let chosen = try selector.features(ids: ids).features
        let state = try await lever(deadline: deadline).snapshot(deadline: deadline)
        remember(state)
        let (ok, rows) = report.checks(chosen.isEmpty ? catalog.features : chosen, state)
        var result: JSONValue = ["ok": JSONValue(ok), "features": rows]
        if let sharedCacheUnshared { result["shared_cache_unshared"] = JSONValue(sharedCacheUnshared) }
        if !ok {
            let broken = rows.arrayValue?.filter { $0["ok"] == false }.compactMap { $0["id"].stringValue } ?? []
            result["hint"] = JSONValue(chosen.isEmpty
                ? "call services_require with the features you need, for example \(JSONValue(Array(broken.prefix(1))).serialized); each failed row names the categories that switch it on"
                : "call services_require with \(JSONValue(broken).serialized)")
        }
        return result
    }

    private static func requirement(_ feature: ServiceCatalog.Feature, _ outcome: StartOutcome) -> JSONValue {
        let stillDisabled = feature.labels.filter(outcome.stillDisabled.contains)
        let notStarted = feature.labels.filter(outcome.notStarted.contains)
        let failed = stillDisabled.map { label -> JSONValue in
            ["label": JSONValue(label), "reason": JSONValue(outcome.failures[label] ?? "the disable override is still in place")]
        } + notStarted.map { label -> JSONValue in
            ["label": JSONValue(label), "reason": "enabled, but launchd has not loaded it; it starts at the next boot"]
        }
        return [
            "id": JSONValue(feature.id), "name": JSONValue(feature.name), "ok": JSONValue(failed.isEmpty),
            "started": JSONValue(feature.labels.filter(outcome.changed.contains)), "failed": .array(failed),
            "needs_reboot": JSONValue(!notStarted.isEmpty),
        ]
    }

    private static func requireEnabled(_ outcome: StartOutcome) throws {
        guard !outcome.stillDisabled.isEmpty else { return }
        throw ToolFailure("services_still_disabled",
                          "\(outcome.stillDisabled.count) of \(outcome.pending.count) services are still disabled: \(listing(outcome.stillDisabled, outcome.failures))",
                          hint: "call services_status with detail daemons, then services_enable again", retryable: true)
    }

    private static func listing(_ labels: [String], _ reasons: [String: String]) -> String {
        labels.map { label in reasons[label].map { "\(label) (\($0))" } ?? label }.joined(separator: ", ")
    }

    private static func toggleResult(changed: [String], notStarted: [String], stillEnabled: [String], persisted: Bool?) -> JSONValue {
        var result: JSONValue = [
            "changed": JSONValue(changed), "not_started": JSONValue(notStarted), "still_enabled": JSONValue(stillEnabled),
            "already": JSONValue(changed.isEmpty && notStarted.isEmpty),
        ]
        if let persisted { result["persisted"] = JSONValue(persisted) }
        return result
    }

    private struct Application {
        let desired: Set<String>
        let delta: ProfileDelta
        let state: ServiceSnapshot
        let check: ProfileVerification
    }

    private static let retireLimit: Duration = .seconds(10)

    private func apply(_ wanted: ProfileSpec, from before: ServiceSnapshot, with lever: ServiceSwitch, deadline: Deadline) async -> Application {
        let desired = wanted.desired(for: platform, catalog)
        let delta = ProfileDelta(current: before.disabled, desired: desired, managed: catalog.managed)
        var state = before
        if !delta.toDisable.isEmpty, let stopped = try? await lever.stop(delta.toDisable, from: state, deadline: deadline) { state = stopped.snapshot }
        if !delta.toEnable.isEmpty, let started = try? await lever.start(delta.toEnable, assuming: state, deadline: deadline) { state = started.snapshot }
        return Application(desired: desired, delta: delta, state: state, check: catalog.verify(desired: desired, disabled: state.disabled))
    }

    private func probeSharedCache(in tree: SimProcessTree?) async {
        guard sharedCacheUnshared != true, let sharingd = tree?.oldest(named: "sharingd"), sharingd.pid != settledSharingd else { return }
        let settled = Date().timeIntervalSince(sharingd.started) >= SharedCacheProbe.settleSeconds
        let unshared = await SharedCacheProbe(runner: context.runner).isUnshared(pid: sharingd.pid)
        sharedCacheUnshared = unshared == false && !settled ? nil : unshared
        if unshared == false && settled { settledSharingd = sharingd.pid }
    }

    private func summary(_ detail: ServiceDetail, _ state: ServiceSnapshot) -> JSONValue {
        var result = report.header(profile: profile, edited: edited, rung: rung, missing: missing, snapshot: state)
        result["detail"] = JSONValue(detail.rawValue)
        result["rows"] = report.rows(detail, state)
        if detail == .categories { result["memory_note"] = JSONValue(ServiceReport.memoryNote(cacheUnshared: sharedCacheUnshared == true)) }
        if sharedCacheUnshared == true { result["cost_note"] = JSONValue(ServiceReport.costNote) }
        return result
    }

    private func save(_ changed: ProfileSpec) async {
        guard changed != profile else { return }
        profile = changed
        edited = library.differsFromNamesake(changed)
        await context.profiles.saveProfile(changed, for: context.udid)
    }

    private func commit(_ state: ServiceSnapshot, rung reached: ServiceRung, missing labels: [String]) {
        remember(state)
        retireStrays(in: state)
        rung = reached
        missing = labels
    }

    private func settle(_ state: ServiceSnapshot, changed: Bool) {
        remember(state)
        retireStrays(in: state)
        if changed { publish(state) }
    }

    private func retireStrays(in state: ServiceSnapshot) {
        let strays = report.slimmable.filter { state.isOff($0) && state.isRunning($0) && !retiring.contains($0) }
        guard !strays.isEmpty else { return }
        retiring.formUnion(strays)
        Task {
            await launchctl.retire(strays.sorted(), deadline: .after(Self.retireLimit))
            retiring.subtract(strays)
        }
    }

    private func remember(_ state: ServiceSnapshot) {
        if let snapshot, snapshot.taken > state.taken { return }
        snapshot = state
    }

    private func publish(_ state: ServiceSnapshot) {
        context.events.publish(HostEvent(EventName.services, summary(.categories, state)))
    }

    private func lever(deadline: Deadline) async -> ServiceSwitch {
        if let plists { return ServiceSwitch(launchctl: launchctl, plists: plists) }
        let located = await JobPlists.locate(runtime: context.record.runtime, labels: catalog.managed, runner: context.runner,
                                             simctl: { [context] in context.simctl($0) }, deadline: deadline)
        if located.rootKnown { plists = located }
        return ServiceSwitch(launchctl: launchctl, plists: located)
    }

    private func acquire() async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}
