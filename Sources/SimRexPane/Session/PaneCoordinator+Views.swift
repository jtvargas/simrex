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
        case .enter: if board.toggleExpansion() { loadDaemons() }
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

    func loadServices() {
        guard let sim else { return }
        Task { @MainActor in
            do {
                self.board.show(categories: try await sim.call(Self.statusTool))
                if self.board.needsDaemons { self.board.show(daemons: try await sim.call(Self.statusTool, Self.daemonDetail)) }
            } catch {
                self.board.report(ToolFailure(error))
            }
            self.showBoard()
        }
    }

    func loadDaemons() {
        guard let sim else { return }
        Task { @MainActor in
            do {
                self.board.show(daemons: try await sim.call(Self.statusTool, Self.daemonDetail))
            } catch {
                self.board.report(ToolFailure(error))
            }
            self.showBoard()
        }
    }

    func followLogs() {
        logsTask?.cancel()
        guard let sim else { return }
        logsTask = Task { @MainActor in
            while !Task.isCancelled, self.mode == .logs, self.phase == .live {
                let generation = self.tail.generation
                do {
                    let page = try await sim.call("logs_query", self.tail.query)
                    guard !Task.isCancelled else { return }
                    let more = self.tail.append(page, generation: generation)
                    self.draw()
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
        Task { @MainActor in
            var next: ServicesBoard.Toggle? = toggle
            while let current = next {
                let request = self.board.request(for: current)
                self.rex?.report(.working, self.board.title(of: current))
                do {
                    let result = try await sim.call(request.tool, request.arguments)
                    let categories = try await sim.call(Self.statusTool)
                    let daemons = self.board.needsDaemons ? try await sim.call(Self.statusTool, Self.daemonDetail) : nil
                    next = self.board.finish(categories: categories, daemons: daemons, result: result)
                    self.summary?.apply(services: categories)
                    self.flashOnce()
                } catch {
                    next = self.board.fail(ToolFailure(error))
                }
                self.showBoard()
            }
            self.rex?.report(.idle, "\(self.name) ready")
        }
    }

    private func runDoctor() {
        guard let sim else { return }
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
