import SimRexCore

extension PaneCoordinator {
    private static let statusTool = "services_status"
    private static let daemonDetail: JSONValue = ["detail": "daemons"]

    func pressInServices(_ key: TerminalKey) {
        if board.findings != nil {
            if key == .escape || key == .character("d") {
                board.dismissFindings()
                clearNotice()
            }
            return
        }
        switch key {
        case .up: board.move(by: -1)
        case .down: board.move(by: 1)
        case .pageUp, .home: board.move(by: -board.rows.count)
        case .pageDown, .end: board.move(by: board.rows.count)
        case .enter: if board.toggleExpansion() { loadServices() }
        case .character(" "): apply(board.toggleSelected())
        case .character("s"): apply(board.persistSelected())
        case .character("S"): apply(board.enableEverything())
        case .character("d"): runDoctor()
        case .escape, .character("v"): show(.screen)
        default: break
        }
        showBoard()
    }

    func showBoard() {
        guard let found = board.takeNotice() else { return draw() }
        let notice = PaneNotice(message: found.message, hint: found.hint, tone: found.isError ? .error : .info)
        if board.findings == nil { post(notice) } else { pin(notice) }
    }

    func pressInLogs(_ key: TerminalKey) {
        switch key {
        case .character("e"):
            tail.toggleErrors()
            followLogs()
        case .character("f"):
            guard tail.toggleApp(focus: summary?.logFocus ?? []) else {
                post(.info("No app has been launched through SimRex yet, so there is nothing to narrow to",
                           hint: "launch one with `simrex app launch` or the app_launch tool, then press f"))
                return
            }
            followLogs()
        case .escape, .character("l"): show(.screen)
        default: break
        }
    }

    func refreshView() {
        logsTask?.cancel()
        logsTask = nil
        servicesTask?.cancel()
        servicesTask = nil
        servicesPending = false
        guard isVisible, phase == .live else { return }
        switch mode {
        case .logs: followLogs()
        case .services: loadServices()
        default: break
        }
    }

    private func serviceSnapshot(_ sim: SimClient) async throws -> (JSONValue, JSONValue?) {
        guard board.needsDaemons else { return (try await sim.call(Self.statusTool), nil) }
        // The host shares an in-flight launchctl observation across concurrent readers.
        async let categories = sim.call(Self.statusTool)
        async let daemons = sim.call(Self.statusTool, Self.daemonDetail)
        return try await (categories, daemons)
    }

    func loadServices() {
        guard isVisible, phase == .live, mode == .services, board.inFlight == nil, let sim else { return }
        if servicesTask != nil {
            servicesPending = true
            return
        }
        servicesTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            self.servicesPending = false
            do {
                let (categories, daemons) = try await self.serviceSnapshot(sim)
                guard !Task.isCancelled else { return }
                self.board.show(categories: categories)
                self.summary?.apply(services: categories)
                if let daemons { self.board.show(daemons: daemons) }
            } catch {
                guard !Task.isCancelled else { return }
                self.board.report(ToolFailure(error))
            }
            self.servicesTask = nil
            self.showBoard()
            if self.servicesPending {
                self.servicesPending = false
                self.loadServices()
            }
        }
    }

    func followLogs() {
        logsTask?.cancel()
        guard isVisible, phase == .live, mode == .logs, let sim else { return }
        logsTask = Task { @MainActor in
            while !Task.isCancelled, self.isVisible, self.mode == .logs, self.phase == .live {
                let generation = self.tail.generation
                do {
                    let page = try await sim.call("logs_query", self.tail.query)
                    guard !Task.isCancelled else { return }
                    let previousStream = self.tail.streamAlive
                    let previousDropped = self.tail.dropped
                    let more = self.tail.append(page, generation: generation)
                    if page["lines"].arrayValue?.isEmpty == false || page["reset"].boolValue == true ||
                        previousStream != self.tail.streamAlive || previousDropped != self.tail.dropped {
                        self.draw()
                    }
                    if more { continue }
                } catch {
                    guard !Task.isCancelled else { return }
                    self.post(.failure(error))
                }
                try? await Task.sleep(for: Self.logPeriod)
            }
        }
    }

    private func apply(_ toggle: ServicesBoard.Toggle?) {
        guard let toggle, let sim else { return }
        servicesTask?.cancel()
        servicesTask = nil
        servicesPending = false
        Task { @MainActor in
            var next: ServicesBoard.Toggle? = toggle
            while let current = next {
                let request = self.board.request(for: current)
                self.rex?.report(.working, self.board.title(of: current))
                do {
                    let result = try await sim.call(request.tool, request.arguments)
                    let (categories, daemons) = try await self.serviceSnapshot(sim)
                    next = self.board.finish(categories: categories, daemons: daemons, result: result)
                    self.summary?.apply(services: categories)
                    self.flashOnce()
                } catch {
                    next = self.board.fail(ToolFailure(error))
                }
                self.showBoard()
            }
            self.rex?.report(.idle, "\(self.name) ready")
            self.refreshStatus()
        }
    }

    private func runDoctor() {
        guard let sim else { return }
        post(.info("Checking which features are available…"))
        Task { @MainActor in
            do {
                self.board.show(doctor: try await sim.call("services_doctor"))
            } catch {
                self.board.report(ToolFailure(error))
            }
            self.showBoard()
        }
    }
}
