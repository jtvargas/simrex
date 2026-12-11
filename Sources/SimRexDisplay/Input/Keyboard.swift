import Foundation
import SimHostKit
import SimRexCore

actor Keyboard {
    private static let keyGap = Duration.milliseconds(6)
    private static let chordGap = Duration.milliseconds(20)
    private static let pasteSettle = Duration.milliseconds(150)

    private enum Action {
        case key(UInt32, down: Bool)
        case text(String, paste: Bool)
    }

    private struct Request {
        let id: Int
        let client: Int
        let action: Action
        let reply: CheckedContinuation<Void, any Error>
    }

    private let send: @Sendable (UInt32, Bool) throws -> Void
    private let copy: @Sendable (String) async throws -> Void
    private var nextID = 0
    private var active: (id: Int, client: Int, task: Task<Void, Never>)?
    private var waiting: [Request] = []
    private var held: [(usage: UInt32, client: Int)] = []
    private var stopped = false

    init(link: DeviceLink, context: SimContext) {
        self.init(send: { usage, down in
            guard link.touchscreen.key(usage: usage, down: down) else {
                throw DisplayFailure.refused("the key with HID usage \(usage)")
            }
        }, copy: { text in
            try await context.runner.checked(context.simctl(["pbcopy", context.udid], input: Data(text.utf8)), deadline: .after(.seconds(10)))
        })
    }

    init(send: @escaping @Sendable (UInt32, Bool) throws -> Void, copy: @escaping @Sendable (String) async throws -> Void) {
        self.send = send
        self.copy = copy
    }

    func key(usage: UInt32, down: Bool, by client: Int) async throws {
        do {
            try await enqueue(.key(usage, down: down), by: client)
        } catch is CancellationError {
            if !down { releaseKeys(of: client) }
            throw CancellationError()
        }
    }

    func type(_ text: String, paste: Bool = false, by client: Int) async throws {
        guard !text.isEmpty else { return }
        try await enqueue(.text(text, paste: paste), by: client)
    }

    func release(client: Int) {
        cancel { _, owner in owner == client }
        releaseKeys(of: client)
    }

    func stop() async {
        stopped = true
        cancel { _, _ in true }
        await active?.task.value
        while let key = held.popLast() { try? send(key.usage, false) }
    }

    private func enqueue(_ action: Action, by client: Int) async throws {
        guard !stopped else { throw CancellationError() }
        nextID += 1
        let id = nextID
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { reply in
                let request = Request(id: id, client: client, action: action, reply: reply)
                if active == nil { start(request) } else { waiting.append(request) }
            }
        } onCancel: {
            Task { await self.cancel { request, _ in request == id } }
        }
    }

    private func cancel(where matches: (Int, Int) -> Bool) {
        if let active, matches(active.id, active.client) { active.task.cancel() }
        waiting.removeAll { request in
            guard matches(request.id, request.client) else { return false }
            request.reply.resume(throwing: CancellationError())
            return true
        }
    }

    private func start(_ request: Request) {
        let task = Task {
            do {
                try Task.checkCancellation()
                switch request.action {
                case .key(let usage, let down):
                    try set(usage, down: down, by: request.client)
                case .text(let text, let paste):
                    if !paste, let strokes = KeyboardLayout.strokes(for: text) {
                        for stroke in strokes {
                            try await press(stroke.usage, modifier: stroke.shifted ? KeyUsage.leftShift : nil,
                                            gap: Self.keyGap, by: request.client)
                            try await Task.sleep(for: Self.keyGap)
                        }
                    } else {
                        try await pasteText(text, by: request.client)
                    }
                }
                request.reply.resume()
            } catch {
                releaseKeys(of: request.client)
                request.reply.resume(throwing: error)
            }
            active = nil
            if !waiting.isEmpty { start(waiting.removeFirst()) }
        }
        active = (request.id, request.client, task)
    }

    private func press(_ usage: UInt32, modifier: UInt32?, gap: Duration, by client: Int) async throws {
        if let modifier {
            try set(modifier, down: true, by: client)
            try await Task.sleep(for: gap)
        }
        try set(usage, down: true, by: client)
        try await Task.sleep(for: gap)
        try set(usage, down: false, by: client)
        if let modifier {
            try await Task.sleep(for: gap)
            try set(modifier, down: false, by: client)
        }
    }

    private func pasteText(_ text: String, by client: Int) async throws {
        do {
            try await copy(text)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ToolFailure("paste_failed", "could not put the text on the simulator's pasteboard: \(ToolFailure(error).message)",
                              hint: "retry the paste, or type US ASCII text without paste mode", retryable: true)
        }
        try await press(KeyUsage.v, modifier: KeyUsage.leftCommand, gap: Self.chordGap, by: client)
        try await Task.sleep(for: Self.pasteSettle)
    }

    private func set(_ usage: UInt32, down: Bool, by client: Int) throws {
        try Task.checkCancellation()
        try send(usage, down)
        if down {
            if !held.contains(where: { $0.usage == usage && $0.client == client }) { held.append((usage, client)) }
        } else {
            held.removeAll { $0.usage == usage && $0.client == client }
        }
    }

    private func releaseKeys(of client: Int) {
        for index in held.indices.reversed() where held[index].client == client {
            try? send(held.remove(at: index).usage, false)
        }
    }
}
