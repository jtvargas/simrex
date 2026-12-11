import Foundation
import SimHostKit
import SimRexCore

actor Keyboard {
    private static let keyHold = Duration.milliseconds(6)
    private static let keyGap = Duration.milliseconds(6)
    private static let chordGap = Duration.milliseconds(20)
    private static let pasteSettle = Duration.milliseconds(150)

    private let link: DeviceLink
    private let context: SimContext
    private var tail: Task<Void, any Error>?

    init(link: DeviceLink, context: SimContext) {
        self.link = link
        self.context = context
    }

    func key(usage: UInt32, down: Bool) async throws {
        let link = link
        try await inOrder { try Self.send(usage, down: down, through: link) }
    }

    func type(_ text: String) async throws {
        guard !text.isEmpty else { return }
        let link = link, context = context
        if let strokes = KeyboardLayout.strokes(for: text) {
            try await inOrder { try await Self.press(strokes, through: link) }
        } else {
            try await inOrder { try await Self.paste(text, through: link, context: context) }
        }
    }

    private func inOrder(_ work: @escaping @Sendable () async throws -> Void) async throws {
        let previous = tail
        let task = Task {
            _ = await previous?.result
            try await work()
        }
        tail = task
        try await task.value
    }

    private static func press(_ strokes: [KeyStroke], through link: DeviceLink) async throws {
        for stroke in strokes {
            if stroke.shifted {
                try send(KeyUsage.leftShift, down: true, through: link)
                try? await Task.sleep(for: keyGap)
            }
            try send(stroke.usage, down: true, through: link)
            try? await Task.sleep(for: keyHold)
            try send(stroke.usage, down: false, through: link)
            if stroke.shifted {
                try? await Task.sleep(for: keyGap)
                try send(KeyUsage.leftShift, down: false, through: link)
            }
            try? await Task.sleep(for: keyGap)
        }
    }

    private static func paste(_ text: String, through link: DeviceLink, context: SimContext) async throws {
        do {
            try await context.runner.checked(context.simctl(["pbcopy", context.udid], input: Data(text.utf8)), deadline: .after(.seconds(10)))
        } catch {
            throw ToolFailure("paste_failed", "could not put the text on the simulator's pasteboard: \(ToolFailure(error).message)",
                              hint: "text outside US ASCII is pasted with simctl pbcopy; retry, or send US ASCII text, which is typed key by key", retryable: true)
        }
        try send(KeyUsage.leftCommand, down: true, through: link)
        try? await Task.sleep(for: chordGap)
        try send(KeyUsage.v, down: true, through: link)
        try? await Task.sleep(for: chordGap)
        try send(KeyUsage.v, down: false, through: link)
        try? await Task.sleep(for: chordGap)
        try send(KeyUsage.leftCommand, down: false, through: link)
        try? await Task.sleep(for: pasteSettle)
    }

    private static func send(_ usage: UInt32, down: Bool, through link: DeviceLink) throws {
        guard link.touchscreen.key(usage: usage, down: down) else {
            throw DisplayFailure.refused("the key with HID usage \(usage)")
        }
    }
}
