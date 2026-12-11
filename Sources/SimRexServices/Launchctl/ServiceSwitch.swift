import Foundation
import SimRexCore

struct ServiceSnapshot: Sendable {
    var disabled: Set<String>
    var jobs: LaunchdJobs
    var dormant: Set<String> = []
    var taken: ContinuousClock.Instant = .now

    func isOff(_ label: String) -> Bool { disabled.contains(label) }
    func isLoaded(_ label: String) -> Bool { jobs.loaded.contains(label) }
    func isDormant(_ label: String) -> Bool { dormant.contains(label) }
    func isRunning(_ label: String) -> Bool { jobs.pids[label] != nil }
}

struct StartOutcome: Sendable {
    var pending: [String] = []
    var stillDisabled: [String] = []
    var notStarted: [String] = []
    var failures: [String: String] = [:]
    var snapshot: ServiceSnapshot

    var changed: [String] {
        let unchanged = Set(stillDisabled).union(notStarted)
        return pending.filter { !unchanged.contains($0) }
    }
}

struct StopOutcome: Sendable {
    var pending: [String] = []
    var notDisabled: [String] = []
    var changed: [String] = []
    var failures: [String: String] = [:]
    var snapshot: ServiceSnapshot
}

struct ServiceSwitch: Sendable {
    static let readReserve: Duration = .seconds(10)

    let launchctl: LaunchctlClient
    let plists: JobPlists

    func snapshot(deadline: Deadline) async throws -> ServiceSnapshot {
        let began = ContinuousClock.now
        async let disabled = launchctl.disabled(deadline: deadline)
        async let jobs = launchctl.jobs(deadline: deadline)
        let (off, loaded) = (try await disabled, try await jobs)
        let dormant = plists.labels.filter { !off.contains($0) && !loaded.loaded.contains($0) }
        return ServiceSnapshot(disabled: off, jobs: loaded, dormant: Set(dormant), taken: began)
    }

    func start(_ labels: [String], assuming hint: ServiceSnapshot? = nil, deadline: Deadline) async throws -> StartOutcome {
        let paths = plists.resolve(labels)
        let loadable = { (label: String) in paths[label] != nil || !plists.rootKnown }
        let isDown = { (state: ServiceSnapshot, label: String) in state.isOff(label) || (!state.isLoaded(label) && loadable(label)) }

        var state: ServiceSnapshot
        var confirmed = false
        if let hint, labels.contains(where: { isDown(hint, $0) }) { state = hint } else {
            state = try await snapshot(deadline: deadline)
            confirmed = true
        }
        let planned = labels.filter { isDown(state, $0) }
        guard !planned.isEmpty else { return StartOutcome(snapshot: state) }

        let work = Self.working(within: deadline)
        let batch = planned.compactMap { paths[$0] }
        if !batch.isEmpty { await launchctl.load(plists: batch, deadline: work) }
        if !batch.isEmpty || !confirmed { state = try await snapshot(deadline: deadline) }

        let toEnable = labels.filter(state.isOff)
        let failures = await launchctl.transition(toEnable, deadline: work) { label in
            try await launchctl.enable(label, deadline: work)
        }
        let unloaded = labels.filter { paths[$0] != nil && !state.isLoaded($0) && failures[$0] == nil }
        await launchctl.bootstrap(plists: unloaded.compactMap { paths[$0] }, deadline: work)
        if !toEnable.isEmpty || !unloaded.isEmpty { state = try await snapshot(deadline: deadline) }

        let touched = Set(planned).union(toEnable).union(unloaded)
        return StartOutcome(
            pending: labels.filter(touched.contains),
            stillDisabled: labels.filter(state.isOff),
            notStarted: labels.filter { !state.isOff($0) && !state.isLoaded($0) && loadable($0) },
            failures: failures, snapshot: state)
    }

    func stop(_ labels: [String], from known: ServiceSnapshot? = nil, deadline: Deadline) async throws -> StopOutcome {
        var state = if let known { known } else { try await snapshot(deadline: deadline) }
        let paths = plists.resolve(labels)
        let lingers = { (state: ServiceSnapshot, label: String) in
            state.isLoaded(label) && (paths[label] != nil || state.isRunning(label) || !plists.rootKnown)
        }
        let wasOn = Set(labels.filter { !state.isOff($0) })
        let pending = labels.filter { !state.isOff($0) || lingers(state, $0) }
        guard !pending.isEmpty else { return StopOutcome(snapshot: state) }

        let work = Self.working(within: deadline)
        let batch = pending.compactMap { paths[$0] }.sorted()
        if !batch.isEmpty {
            await launchctl.unload(plists: batch, deadline: work)
            state = try await snapshot(deadline: deadline)
        }
        let rest = pending.filter { !state.isOff($0) || lingers(state, $0) }
        let failures = await launchctl.transition(rest, deadline: work) { label in
            try await launchctl.disable(label, deadline: work)
            try await launchctl.bootout(label, deadline: work)
        }
        if !rest.isEmpty { state = try await snapshot(deadline: deadline) }

        return StopOutcome(pending: pending, notDisabled: labels.filter { !state.isOff($0) },
                           changed: labels.filter { wasOn.contains($0) && state.isOff($0) }, failures: failures, snapshot: state)
    }

    private static func working(within deadline: Deadline) -> Deadline {
        Deadline(instant: deadline.instant - min(readReserve, deadline.remaining / 4))
    }
}
