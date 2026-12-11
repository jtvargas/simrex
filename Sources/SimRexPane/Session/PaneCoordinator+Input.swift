import SimRexCore

extension PaneCoordinator {
    private static let quitKeys: Set<TerminalKey> = [.character("q"), .control("c")]

    func receive(_ events: [TerminalEvent]) {
        var typed: [TerminalKey] = []
        var changed = false
        for event in events {
            if case .key(let key) = event, isTyping, key != TypeModeMap.leaveKey {
                typed.append(key)
                continue
            }
            type(typed)
            typed = []
            if case .pointer(let report) = event {
                point(report)
                continue
            }
            changed = true
            switch event {
            case .key(let key): press(key)
            case .paste(let text): paste(text)
            case .focus(let focused): if !focused, let lifted = gesture.cancel() { perform(lifted) }
            case .resize(let size): resized(to: size)
            case .pointer: break
            }
        }
        type(typed)
        if changed { draw() }
    }

    func perform(_ action: PointerGesture.Action) {
        switch action {
        case .touch(let phase, let point):
            inputs?.submit(HostMethod.inputTouch, ["phase": .string(phase.rawValue), "x": .number(point.x), "y": .number(point.y)], merges: phase == .move)
        case .pinch(let phase, let first, let second):
            inputs?.submit(HostMethod.inputPinch, ["phase": .string(phase.rawValue), "x1": .number(first.x), "y1": .number(first.y),
                                                   "x2": .number(second.x), "y2": .number(second.y)], merges: phase == .move)
        case .scroll(let point, let lines):
            inputs?.submit(HostMethod.inputScroll, ["x": .number(point.x), "y": .number(point.y), "lines": .number(lines)])
        }
    }

    private var isTyping: Bool {
        typeMode && mode == .screen && phase == .live && prompt == nil
    }

    private func press(_ key: TerminalKey) {
        if let prompt {
            if let answer = prompt.answer(to: key) { settle(answer) }
            return
        }
        switch phase {
        case .starting:
            if Self.quitKeys.contains(key) { leave(code: 0, clearingResume: true) }
        case .failed:
            if Self.quitKeys.contains(key) || key == .escape { leave(code: 1, clearingResume: true) }
        case .lost:
            if Self.quitKeys.contains(key) { leave(code: 0, clearingResume: true) }
        case .leaving:
            break
        case .live:
            if Self.quitKeys.contains(key) { askToQuit() } else { pressLive(key) }
        }
    }

    private func pressLive(_ key: TerminalKey) {
        switch mode {
        case .screen: pressOnScreen(key)
        case .services: pressInServices(key)
        case .logs: pressInLogs(key)
        case .help:
            switch key {
            case .up: scrollHelp(by: -1)
            case .down: scrollHelp(by: 1)
            case .pageUp: scrollHelp(pages: -1)
            case .pageDown: scrollHelp(pages: 1)
            default: show(.screen)
            }
        case .banner: break
        }
    }

    private func pressOnScreen(_ key: TerminalKey) {
        switch key {
        case TypeModeMap.leaveKey: typeMode = false
        case .character("h"): pressButton(.home)
        case .character("k"): pressButton(.lock)
        case .character("r"): rotate()
        case .character("d"): set(controls.flipAppearance())
        case .character("+"), .character("="): stepTextSize(by: 1)
        case .character("-"): stepTextSize(by: -1)
        case .character("i"):
            typeMode = true
            clearNotice()
        case .character("v"): show(.services)
        case .character("l"): show(.logs)
        case .character("?"): show(.help)
        default: break
        }
    }

    private func paste(_ text: String) {
        guard !text.isEmpty else { return }
        guard isTyping else {
            if phase == .live, mode == .screen { post(.info("Pasted text was not sent", hint: "press i for type mode, then paste again")) }
            return
        }
        inputs?.submit(HostMethod.inputText, ["text": .string(text)])
    }

    private func type(_ keys: [TerminalKey]) {
        for stroke in TypeModeMap.keystrokes(for: keys) {
            switch stroke {
            case .text(let text):
                inputs?.submit(HostMethod.inputText, ["text": .string(text)])
            case .usage(let usage):
                key(usage, down: true)
                key(usage, down: false)
            case .chord(let modifier, let usage):
                key(modifier, down: true)
                key(usage, down: true)
                key(usage, down: false)
                key(modifier, down: false)
            }
        }
    }

    private func key(_ usage: UInt32, down: Bool) {
        inputs?.submit(HostMethod.inputKey, ["usage": JSONValue(Int(usage)), "down": .bool(down)])
    }

    private func point(_ report: PointerReport) {
        guard let stage else { return }
        stage.pointerSeen(report)
        guard phase == .live, mode == .screen, prompt == nil else { return }
        let place = stage.locate(report)
        if let action = gesture.handle(report.kind, option: report.option, inside: place.inside, nearest: place.nearest) { perform(action) }
    }

    private func pressButton(_ button: HardwareButton) {
        commands?.submit(HostMethod.inputButton, ["button": .string(button.rawValue)])
    }

    private func rotate() {
        let landscape = heldLandscape ?? (stage.map { $0.orientation != .portrait } ?? false)
        heldLandscape = !landscape
        let turned = landscape ? DeviceOrientation.portrait : .landscapeLeft
        commands?.submit(HostMethod.inputRotate, ["orientation": .string(turned.rawValue)]) { [weak self] outcome in
            switch outcome {
            case .success(let result): if let note = result["note"].stringValue { self?.post(.info(note)) }
            case .failure(let failure): self?.post(.failure(failure))
            }
        }
    }

    private func stepTextSize(by offset: Int) {
        guard let change = controls.stepTextSize(by: offset) else {
            post(.info(offset > 0 ? "Text is already at the largest size" : "Text is already at the smallest size"))
            return
        }
        set(change)
    }

    private func set(_ change: JSONValue) {
        commands?.submit("device_set", change) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .success(let result): self.post(.info(self.controls.confirm(result)))
            case .failure(let failure): self.post(.failure(failure))
            }
        }
    }
}
