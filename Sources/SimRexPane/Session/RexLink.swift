import Foundation
import SimRexCore
import SimRexDisplay
import SimRexRex

@MainActor
final class RexLink {
    static let appBundleID = "com.superlogical.rex"

    private static let restartDelays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4)]
    private static let healthyRun = Duration.seconds(10)

    private let cli: RexCLI
    private let registry: PaneRegistry
    private let resume: RexResume?
    private let attachCommand: [String]
    private let write: (String) -> Void
    private var follower: Task<Void, Never>?
    private var refresher: Task<Void, Never>?
    private var stream: LineStream?
    private var isStale = false
    private var seenSession: String?
    private var followedSession: String?

    init?(home: Home, toolchain: Toolchain, write: @escaping (String) -> Void) {
        guard let environment = RexEnvironment.current(toolchain: toolchain) else { return nil }
        resume = RexResume()
        cli = RexCLI(environment: environment)
        registry = PaneRegistry(home: home)
        attachCommand = [toolchain.selfPath, "attach"]
        self.write = write
    }

    func report(_ state: RexStatus.State, _ message: String) {
        write(RexStatus.report(state, message: message))
    }

    func adopt(udid: String, name: String) async -> ToolFailure? {
        if let resume { write(resume.report(arguments: attachCommand + [udid])) }
        do {
            try registry.register(PaneEntry(block: cli.environment.block, pid: getpid(), udid: udid, name: name))
            try await cli.setLabel(PaneTools.label(for: name))
            return nil
        } catch {
            let cause = ToolFailure(error)
            return ToolFailure(cause.code, "this pane could not be registered with Rex: \(cause.message)",
                               hint: "the screen still works; agents may open a second pane for \(name) because they cannot find this one")
        }
    }

    func follow(_ onPlacement: @escaping @MainActor (PaneDock.Placement) -> Void, onLost: @escaping @MainActor (ToolFailure) -> Void) {
        follower?.cancel()
        follower = Task { @MainActor [weak self] in
            var attempt = 0
            while !Task.isCancelled, let self {
                let started = ContinuousClock.now
                self.followedSession = nil
                if await self.refresh(onPlacement), let stream = try? self.cli.events() {
                    self.stream = stream
                    self.followedSession = self.seenSession
                    for await line in stream.lines where RexLayout.isLayoutEvent(line) {
                        self.refreshSoon(onPlacement)
                    }
                    self.stream = nil
                }
                if Task.isCancelled { return }
                if started.duration(to: .now) >= Self.healthyRun { attempt = 0 }
                guard attempt < Self.restartDelays.count else {
                    onLost(ToolFailure("rex_events_lost", "Rex stopped answering about this pane's layout, so the docked screen cannot follow it",
                                       hint: "quit with q and run simrex attach again once Rex answers `rex whoami`"))
                    return
                }
                try? await Task.sleep(for: Self.restartDelays[attempt])
                attempt += 1
            }
        }
    }

    func clearResume() {
        if let resume { write(resume.clear()) }
    }

    func forget() {
        follower?.cancel()
        follower = nil
        refresher?.cancel()
        refresher = nil
        stream?.stop()
        stream = nil
        registry.unregister(block: cli.environment.block)
    }

    func refreshSoon(_ onPlacement: @escaping @MainActor (PaneDock.Placement) -> Void) {
        isStale = true
        guard refresher == nil else { return }
        refresher = Task { @MainActor [weak self] in
            var retries = Self.restartDelays.makeIterator()
            while let self, self.isStale, !Task.isCancelled {
                self.isStale = false
                if await self.refresh(onPlacement) {
                    retries = Self.restartDelays.makeIterator()
                } else if let delay = retries.next() {
                    self.isStale = true
                    try? await Task.sleep(for: delay)
                }
            }
            self?.refresher = nil
        }
    }

    @discardableResult
    private func refresh(_ onPlacement: @MainActor (PaneDock.Placement) -> Void) async -> Bool {
        guard let view = try? await cli.sessionView(), !Task.isCancelled else { return false }
        seenSession = view["session_id"].stringValue
        if let followedSession, seenSession != followedSession { stream?.stop() }
        guard let placement = RexLayout.placement(of: cli.environment.block, in: view) else {
            onPlacement(PaneDock.Placement(shown: false))
            return true
        }
        onPlacement(PaneDock.Placement(rect: placement.rect, shown: placement.inLayout, isActiveTab: placement.isActiveWindow,
                                       title: placement.windowTitle, otherTitles: placement.otherWindowTitles, titleSuffix: placement.sessionLabel))
        return true
    }
}
