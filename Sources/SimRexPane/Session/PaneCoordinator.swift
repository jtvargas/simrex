import Foundation
import SimRexCore
import SimRexHost
import SimRexRex

@MainActor
final class PaneCoordinator {
    enum Mode: Equatable {
        case banner
        case screen
        case services
        case logs
        case help
    }

    enum Phase: Equatable {
        case starting
        case live
        case lost
        case leaving
        case failed
    }

    static let farewellHold = Duration.milliseconds(900)
    static let flashHold = Duration.milliseconds(120)
    static let noteHold = Duration.milliseconds(2500)
    static let statusPeriod = Duration.seconds(2)
    static let logPeriod = Duration.milliseconds(500)
    private static let bannerTick = 0.1
    private static let chromeFileName = "pane-chrome.json"

    let options: PaneOptions
    let home: Home
    let dispatcher: ToolDispatcher
    let terminal: PaneTerminal
    let rex: RexLink?

    var mode = Mode.banner
    var phase = Phase.starting
    var banner: Banner
    var summary: SimSummary?
    var board = ServicesBoard()
    var tail = LogTail()
    var controls = DeviceControls()
    var gesture = PointerGesture()
    var notice: PaneNotice?
    var prompt: QuitPrompt?
    var typing = PaneTyping()
    var focusTask: Task<Void, Never>?
    var screenshotTask: Task<Void, Never>?
    var terminalFocused = true
    var isVisible = true
    var quitting = false
    var buildProgress: PaneNotice?
    var buildRevision = 0
    private(set) var controller: String?
    private var controlUntil = ContinuousClock.now
    private var controlTask: Task<Void, Never>?
    var helpOffset = 0
    var heldLandscape: Bool?
    var stopReason: String?
    var sim: SimClient?
    var stage: ScreenStage?
    var inputs: OrderedCalls?
    var commands: OrderedCalls?
    var eventTask: Task<Void, Never>?
    var statusTask: Task<Void, Never>?
    var statusClock: Task<Void, Never>?
    var statusPending = false
    var statusIssue: PaneNotice?
    var servicesTask: Task<Void, Never>?
    var servicesPending = false
    var logsTask: Task<Void, Never>?

    private var size = TerminalSize.fallback
    private var painter = FramePainter()
    private var reader: InputReader?
    private let signals = SignalWatch()
    private var bannerClock: Timer?
    private var noticeTurn = 0
    private var flashTurn = 0
    private let started = ContinuousClock.now

    init(options: PaneOptions, home: Home, toolchain: Toolchain, dispatcher: ToolDispatcher, terminal: PaneTerminal) {
        self.options = options
        self.home = home
        self.dispatcher = dispatcher
        self.terminal = terminal
        rex = RexLink(home: home, toolchain: toolchain) { [terminal] in terminal.write($0) }
        let target = options.up["name"].stringValue ?? options.sim ?? "a new simulator"
        banner = Banner(title: target, line: options.sim == nil ? "Resolving simulator" : "Looking up simulator", started: started)
    }

    var name: String { summary?.name ?? banner.title }

    func start() {
        size = terminal.measure() ?? .fallback
        let reader = InputReader(descriptor: terminal.input, onEvents: { [weak self] in self?.receive($0) },
                                 onClosed: { self.leave(code: 0, clearingResume: false) })
        reader.start()
        self.reader = reader
        signals.on([SIGINT, SIGTERM, SIGHUP]) { _ in self.leave(code: 0, clearingResume: false) }
        signals.on([SIGWINCH]) { [weak self] _ in self?.resized(to: self?.terminal.measure()) }
        signals.on([PaneRegistry.servicesSignal]) { [weak self] _ in self?.toggleServices() }
        rex?.report(.working, "Starting \(banner.title)")
        runBannerClock()
        draw()
        Task { @MainActor in await self.bringUp() }
    }

    func draw() {
        guard isVisible || mode == .banner else { return }
        let bodyRows = max(0, size.rows - Footer.rows)
        let owner = controller.map { "\($0) · " } ?? ""
        var footer = Footer(summary: owner + (summary?.caption(fitting: size.columns - TextColumns.count(owner)) ?? ""),
                            hints: "", notice: notice ?? buildProgress, prompt: prompt)
        let body: [StyledLine]
        switch mode {
        case .banner:
            footer = Footer(summary: "", hints: "")
            body = BannerRenderer.body(banner, width: size.columns)
        case .screen:
            let backdrop = ScreenBackdrop(name: name, unavailable: stage?.unavailable, reportsPixels: size.pixelHeight > 0 && size.pixelWidth > 0,
                                          docked: stage?.isDocked ?? false)
            footer.hints = ScreenRenderer.hints
            footer.typeMode = typing.active
            body = stage?.isInline == true && backdrop.unavailable == nil && backdrop.reportsPixels ? [] : ScreenRenderer.body(backdrop, width: size.columns)
        case .services:
            footer.hints = ServicesRenderer.hints
            body = ServicesRenderer.body(board, height: bodyRows, width: size.columns)
        case .logs:
            footer.hints = LogsRenderer.hints
            body = LogsRenderer.body(tail, height: bodyRows)
        case .help:
            footer.hints = HelpRenderer.hints(height: bodyRows)
            body = HelpRenderer.body(height: bodyRows, from: helpOffset)
        }
        terminal.write(painter.paint(PaneFrame.compose(body: body, footer: footer, size: size), size: size))
    }

    func showControl(_ owner: String) {
        if owner != "You", controller == "You" { return }
        controlUntil = .now + Self.noteHold
        if controller != owner {
            controller = owner
            if owner == "You", notice?.tone == .agent { clearNotice() }
            draw()
        }
        guard controlTask == nil else { return }
        controlTask = Task { @MainActor in
            while self.controlUntil > .now {
                try? await Task.sleep(until: self.controlUntil, clock: .continuous)
            }
            self.controlTask = nil
            self.controller = nil
            self.draw()
        }
    }

    func post(_ notice: PaneNotice, for hold: Duration? = nil) {
        self.notice = notice
        noticeTurn += 1
        draw()
        guard let hold = hold ?? Self.hold(for: notice.tone) else { return }
        after(hold) { [turn = noticeTurn] in
            guard self.noticeTurn == turn else { return }
            self.notice = nil
            self.draw()
        }
    }

    func pin(_ notice: PaneNotice) {
        self.notice = notice
        noticeTurn += 1
        draw()
    }

    func clearNotice() {
        notice = nil
        noticeTurn += 1
    }

    func flashOnce() {
        flashTurn += 1
        after(Self.flashHold) { [turn = flashTurn] in
            guard self.flashTurn == turn else { return }
            self.board.endFlash()
            self.draw()
        }
    }

    func after(_ delay: Duration, _ work: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            work()
        }
    }

    func show(_ next: Mode) {
        guard mode != next else { return }
        if let lifted = gesture.cancel() { perform(lifted) }
        mode = next
        setTyping(false)
        helpOffset = 0
        if next != .screen { stage?.setWanted(false) }
        refreshView()
        draw()
        if next == .screen { stage?.setWanted(true) }
    }

    func scrollHelp(by offset: Int) {
        helpOffset = min(max(0, helpOffset + offset), HelpRenderer.lastOffset(height: max(0, size.rows - Footer.rows)))
    }

    func scrollHelp(pages: Int) {
        scrollHelp(by: pages * max(1, size.rows - Footer.rows))
    }

    private func showPhase(_ text: String) {
        guard phase == .starting, mode == .banner else { return }
        banner.line = "Starting · \(text)"
        rex?.report(.working, "Starting \(banner.title): \(text)")
        draw()
    }

    func toggleServices() {
        guard phase == .live, prompt == nil else { return }
        show(mode == .services ? .screen : .services)
    }

    func resized(to measured: TerminalSize?) {
        guard let measured, measured != size else { return }
        size = measured
        painter.invalidate()
        fitStage()
        draw()
    }

    func fitStage() {
        stage?.resize(size, reservedRows: Footer.rows)
    }

    func showBanner(_ banner: Banner) {
        self.banner = banner
        mode = .banner
        prompt = nil
        setTyping(false)
        clearNotice()
        runBannerClock()
        draw()
    }

    func settleBanner(line: String, notice: PaneNotice? = nil, keys: String = "") {
        banner.line = line
        banner.started = nil
        banner.notice = notice
        banner.keys = keys
        runBannerClock()
        draw()
    }

    func leave(code: Int32, clearingResume: Bool) -> Never {
        if clearingResume { rex?.clearResume() }
        rex?.forget()
        stage?.close()
        reader?.stop()
        signals.cancel()
        terminal.restore()
        exit(code)
    }

    private func bringUp() async {
        do {
            let result = try await acquireOrAttach()
            guard let summary = SimSummary(up: result) else {
                throw ToolFailure("protocol", "sim_up answered without a simulator handle", hint: "run `simrex doctor`, then `simrex attach` again")
            }
            guard phase == .starting else { return }
            await goLive(summary, source: result["source"].stringValue, warning: result["warning"].stringValue)
        } catch {
            guard phase == .starting else { return }
            let failure = ToolFailure(error)
            phase = .failed
            if failure.code == SimRexError.notFound("").code { rex?.clearResume() }
            rex?.report(.error, failure.message)
            settleBanner(line: "Could not start", notice: .failure(failure), keys: "q quit")
        }
    }

    private func acquireOrAttach() async throws -> JSONValue {
        let listing: JSONValue
        if let handle = options.sim, !handle.isEmpty {
            listing = try await dispatcher.call("sim_list", arguments: .emptyObject, reason: nil)
        } else {
            listing = .emptyObject
        }
        switch try PaneTarget(options, listing: listing) {
        case .attach(let existing):
            showPhase("Connecting to \(existing["name"].stringValue ?? banner.title)")
            return existing
        case .start(let arguments):
            return try await ProgressScope.$report.withValue({ [weak self] text in Task { @MainActor in self?.showPhase(text) } }) {
                try await dispatcher.call("sim_up", arguments: arguments, reason: nil)
            }
        }
    }

    private func goLive(_ summary: SimSummary, source: String?, warning: String?) async {
        self.summary = summary
        let client = SimClient(dispatcher: dispatcher, udid: summary.udid)
        sim = client
        inputs = OrderedCalls(client: client) { [weak self] in self?.post(.failure($0)) }
        commands = OrderedCalls(client: client) { [weak self] in self?.post(.failure($0)) }
        let stage = ScreenStage(hostBundleID: rex == nil ? nil : RexLink.appBundleID, chromeFile: home.cache.appendingPathComponent(Self.chromeFileName),
                                write: { [terminal] in terminal.write($0) })
        self.stage = stage
        stage.setFocused(terminalFocused)
        isVisible = stage.isVisible
        fitStage()
        stage.showScreen(udid: summary.udid, deviceSetPath: home.deviceSet.path)
        stage.onChange = { [weak self] in self?.stageChanged() }
        phase = .live
        mode = .screen
        runBannerClock()
        painter.invalidate()
        rex?.report(.idle, "\(summary.name) ready")
        post(warning.map { .info($0) } ?? .success(Self.arrival(source, after: started.duration(to: .now))))
        stage.setWanted(true)
        listen()
        refreshStatus()
        guard let rex else { return }
        rex.follow({ [weak self] in self?.stage?.place($0) }, onLost: { [weak self] in self?.post(.failure($0)) })
        if let problem = await rex.adopt(udid: summary.udid, name: summary.name) { post(.failure(problem)) }
    }

    private func runBannerClock() {
        bannerClock?.invalidate()
        bannerClock = nil
        guard mode == .banner, banner.started != nil else { return }
        let clock = Timer(timeInterval: Self.bannerTick, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.draw() }
        }
        RunLoop.main.add(clock, forMode: .common)
        bannerClock = clock
    }

    private static func hold(for tone: PaneNotice.Tone) -> Duration? {
        switch tone {
        case .info, .success: .seconds(4)
        case .agent: noteHold
        case .error: .seconds(10)
        }
    }

    private static func arrival(_ source: String?, after elapsed: Duration) -> String {
        let seconds = String(format: "%.1f s", elapsed.seconds)
        switch source {
        case "spare": return "Ready in \(seconds) from the warm spare"
        case "cold": return "Ready in \(seconds), started cold; the next one comes from the warm spare"
        default: return "Attached in \(seconds) to the simulator that already exists"
        }
    }
}
