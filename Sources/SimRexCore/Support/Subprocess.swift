import Foundation
import Synchronization

public struct Command: Sendable, CustomStringConvertible {
    public var executable: String
    public var arguments: [String]
    public var environment: [String: String]?
    public var input: Data?

    public init(_ executable: String, _ arguments: [String] = [], environment: [String: String]? = nil, input: Data? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.input = input
    }

    public var description: String {
        ([URL(fileURLWithPath: executable).lastPathComponent] + arguments.prefix(6)).joined(separator: " ")
    }
}

public struct CommandOutput: Sendable {
    public let status: Int32
    public let stdout: Data
    public let stderr: Data

    public var succeeded: Bool { status == 0 }
    public var text: String { String(decoding: stdout, as: UTF8.self) }
    public var errorText: String { String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    public var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

public protocol CommandRunning: Sendable {
    func run(_ command: Command, deadline: Deadline) async throws -> CommandOutput
}

extension CommandRunning {
    @discardableResult
    public func checked(_ command: Command, deadline: Deadline) async throws -> CommandOutput {
        let output = try await run(command, deadline: deadline)
        guard output.succeeded else {
            throw SimRexError.commandFailed(command: command.description, status: output.status, detail: output.errorText.isEmpty ? output.trimmed : output.errorText)
        }
        return output
    }
}

public struct SystemCommandRunner: CommandRunning {
    private let outputLimit: Int

    public init(outputLimit: Int = 512 * 1024 * 1024) {
        self.outputLimit = outputLimit
    }

    public func run(_ command: Command, deadline: Deadline) async throws -> CommandOutput {
        try Task.checkCancellation()
        try deadline.check(command.description)
        let execution = CommandExecution(command, deadline: deadline, outputLimit: outputLimit)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { execution.begin($0) }
        } onCancel: {
            execution.end(.cancelled)
        }
    }
}

private final class CommandExecution: Sendable {
    enum Ending {
        case timedOut
        case cancelled
        case overflowed
    }

    private typealias Waiter = CheckedContinuation<CommandOutput, any Error>

    private struct Progress {
        var waiter: Waiter?
        var output = Data()
        var errors = Data()
        var readers: [any DispatchSourceRead] = []
        var openPipes = 0
        var timer: (any DispatchSourceTimer)?
        var status: Int32?
        var ending: Ending?
    }

    private static let killGrace = DispatchTimeInterval.seconds(2)
    private static let drainGrace = DispatchTimeInterval.seconds(2)
    private static let readChunk = 64 * 1024

    private let command: Command
    private let deadline: Deadline
    private let outputLimit: Int
    private let process = Process()
    private let queue = DispatchQueue(label: "simrex.command")
    private let progress = Mutex(Progress())

    init(_ command: Command, deadline: Deadline, outputLimit: Int) {
        self.command = command
        self.deadline = deadline
        self.outputLimit = outputLimit
    }

    func begin(_ waiter: CheckedContinuation<CommandOutput, any Error>) {
        queue.async { self.launch(waiter) }
    }

    func end(_ ending: Ending) {
        queue.async { self.interrupt(ending) }
    }

    private func launch(_ waiter: Waiter) {
        guard progress.withLock({ $0.ending == nil }) else {
            waiter.resume(throwing: CancellationError())
            return
        }
        let stdout = Pipe(), stderr = Pipe()
        let stdin = command.input.map { _ in Pipe() }
        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        if let environment = command.environment { process.environment = environment }
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = stdin ?? FileHandle.nullDevice
        process.terminationHandler = { [self] finished in
            let status = finished.terminationStatus
            queue.async { self.exited(status) }
        }
        do { try process.run() } catch {
            process.terminationHandler = nil
            waiter.resume(throwing: SimRexError.launchFailed(command: command.description, detail: error.localizedDescription))
            return
        }
        if let stdin, let input = command.input { Self.feed(input, to: stdin.fileHandleForWriting) }
        progress.withLock { progress in
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + deadline.remaining.seconds)
            timer.setEventHandler { self.interrupt(.timedOut) }
            progress.waiter = waiter
            progress.timer = timer
            progress.readers = [reader(of: stdout, isError: false), reader(of: stderr, isError: true)]
            progress.openPipes = progress.readers.count
            timer.resume()
            for reader in progress.readers { reader.resume() }
        }
    }

    private func reader(of pipe: Pipe, isError: Bool) -> any DispatchSourceRead {
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { self.collect(from: descriptor, isError: isError) }
        source.setCancelHandler { withExtendedLifetime(pipe) { self.pipeClosed() } }
        return source
    }

    private func collect(from descriptor: Int32, isError: Bool) {
        let overflowed = progress.withLock { progress -> Bool in
            let more = withUnsafeTemporaryAllocation(byteCount: Self.readChunk, alignment: 1) { buffer -> Bool in
                let count = read(descriptor, buffer.baseAddress, buffer.count)
                guard count > 0, let base = buffer.baseAddress else { return count < 0 && (errno == EINTR || errno == EAGAIN) }
                let bytes = base.assumingMemoryBound(to: UInt8.self)
                if isError { progress.errors.append(bytes, count: count) } else { progress.output.append(bytes, count: count) }
                return true
            }
            if !more { progress.readers[isError ? 1 : 0].cancel() }
            return progress.output.count + progress.errors.count > outputLimit
        }
        if overflowed { interrupt(.overflowed) }
    }

    private func pipeClosed() {
        let drained = progress.withLock { progress -> Bool in
            progress.openPipes -= 1
            return progress.openPipes == 0 && progress.status != nil
        }
        if drained { finish() }
    }

    private func exited(_ status: Int32) {
        let (drained, interrupted) = progress.withLock { progress -> (Bool, Bool) in
            progress.status = status
            return (progress.openPipes == 0, progress.ending != nil)
        }
        if drained {
            finish()
        } else if interrupted {
            abandonReaders()
        } else {
            queue.asyncAfter(deadline: .now() + Self.drainGrace) { self.abandonReaders() }
        }
    }

    private func abandonReaders() {
        progress.withLock { progress in
            for reader in progress.readers { reader.cancel() }
        }
    }

    private func interrupt(_ ending: Ending) {
        let running = progress.withLock { progress -> Bool in
            guard progress.ending == nil, progress.status == nil else { return false }
            progress.ending = ending
            return progress.waiter != nil
        }
        guard running, process.isRunning else { return }
        process.terminate()
        queue.asyncAfter(deadline: .now() + Self.killGrace) { [process] in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    private func finish() {
        let settled = progress.withLock { progress -> (waiter: Waiter, result: Result<CommandOutput, any Error>)? in
            guard let waiter = progress.waiter, let status = progress.status else { return nil }
            defer { progress = Progress(status: status, ending: progress.ending) }
            progress.timer?.cancel()
            switch progress.ending {
            case .cancelled: return (waiter, .failure(CancellationError()))
            case .timedOut: return (waiter, .failure(SimRexError.timedOut(command.description)))
            case .overflowed:
                return (waiter, .failure(SimRexError.unavailable(
                    "\(command.description) printed more than \(outputLimit / 1_048_576) MiB and was stopped; its output was discarded")))
            case nil: return (waiter, .success(CommandOutput(status: status, stdout: progress.output, stderr: progress.errors)))
            }
        }
        guard let settled else { return }
        process.terminationHandler = nil
        settled.waiter.resume(with: settled.result)
    }

    private static func feed(_ input: Data, to handle: FileHandle) {
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        DispatchQueue(label: "simrex.command.input").async {
            try? handle.write(contentsOf: input)
            try? handle.close()
        }
    }
}

public struct LineSequence: AsyncSequence, Sendable {
    public typealias Element = String

    public struct Iterator: AsyncIteratorProtocol {
        fileprivate let feed: LineFeed
        private var batch: [String] = []
        private var position = 0

        fileprivate init(feed: LineFeed) {
            self.feed = feed
        }

        public mutating func next() async -> String? {
            await next(isolation: nil)
        }

        public mutating func next(isolation actor: isolated (any Actor)? = #isolation) async -> String? {
            if position == batch.count {
                guard let more = await feed.next() else { return nil }
                batch = more
                position = 0
            }
            defer { position += 1 }
            return batch[position]
        }
    }

    fileprivate let feed: LineFeed

    public func makeAsyncIterator() -> Iterator {
        Iterator(feed: feed)
    }
}

public final class LineStream: Sendable {
    private static let patience = DispatchTimeInterval.seconds(2)

    public let lines: LineSequence
    private let process: Process

    fileprivate init(process: Process, feed: LineFeed) {
        self.process = process
        lines = LineSequence(feed: feed)
    }

    public var isRunning: Bool { process.isRunning }
    public var processIdentifier: Int32 { process.processIdentifier }
    public var droppedLines: Int { lines.feed.dropped.load(ordering: .relaxed) }

    public func stop() {
        guard process.isRunning else { return }
        process.interrupt()
        let process = process
        let queue = DispatchQueue.global()
        queue.asyncAfter(deadline: .now() + Self.patience) {
            guard process.isRunning else { return }
            process.terminate()
            queue.asyncAfter(deadline: .now() + Self.patience) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }
}

private final class LineFeed: Sendable {
    private typealias Waiter = CheckedContinuation<[String]?, Never>

    private struct State {
        var partial = Data()
        var ready: [String] = []
        var readyBytes = 0
        var waiter: Waiter?
        var finished = false

        mutating func take() -> [String] {
            defer {
                ready = []
                readyBytes = 0
            }
            return ready
        }

        mutating func split(_ bytes: UnsafePointer<UInt8>, count: Int) {
            var start = 0
            while let found = memchr(bytes + start, LineFeed.newline, count - start) {
                let end = UnsafeRawPointer(bytes).distance(to: UnsafeRawPointer(found))
                if partial.isEmpty {
                    ready.append(String(decoding: UnsafeBufferPointer(start: bytes + start, count: end - start), as: UTF8.self))
                    readyBytes += end - start
                } else {
                    partial.append(bytes + start, count: end - start)
                    flushPartial()
                }
                start = end + 1
            }
            if start < count { partial.append(bytes + start, count: count - start) }
        }

        mutating func flushPartial() {
            ready.append(String(decoding: partial, as: UTF8.self))
            readyBytes += partial.count
            partial.removeAll(keepingCapacity: true)
        }

        mutating func dropOldest(downTo limit: Int) -> Int {
            var dropped = 0
            while readyBytes > limit, dropped < ready.count - 1 {
                readyBytes -= ready[dropped].utf8.count
                dropped += 1
            }
            ready.removeFirst(dropped)
            return dropped
        }
    }

    private static let newline: Int32 = 0x0A
    private static let readChunk = 64 * 1024

    let dropped = Atomic<Int>(0)
    private let capacity: Int
    private let state = Mutex(State())

    init(capacity: Int) {
        self.capacity = capacity
    }

    func read(from descriptor: Int32) -> Bool {
        withUnsafeTemporaryAllocation(byteCount: Self.readChunk, alignment: 1) { buffer in
            let count = Darwin.read(descriptor, buffer.baseAddress, buffer.count)
            guard count > 0, let base = buffer.baseAddress else { return count < 0 && (errno == EINTR || errno == EAGAIN) }
            deliver { $0.split(base.assumingMemoryBound(to: UInt8.self), count: count) }
            return true
        }
    }

    func finish() {
        deliver { state in
            if !state.partial.isEmpty { state.flushPartial() }
            state.finished = true
        }
    }

    func next() async -> [String]? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (waiter: Waiter) in
                let answer: [String]?? = state.withLock { state in
                    if !state.ready.isEmpty { return .some(state.take()) }
                    if state.finished || Task.isCancelled { return .some(nil) }
                    state.waiter?.resume(returning: nil)
                    state.waiter = waiter
                    return nil
                }
                if let answer { waiter.resume(returning: answer) }
            }
        } onCancel: {
            state.withLock { state -> Waiter? in
                defer { state.waiter = nil }
                return state.waiter
            }?.resume(returning: nil)
        }
    }

    private func deliver(_ change: (inout State) -> Void) {
        let handover = state.withLock { state -> (waiter: Waiter, lines: [String]?)? in
            change(&state)
            let overflow = state.dropOldest(downTo: capacity)
            if overflow > 0 { dropped.add(overflow, ordering: .relaxed) }
            guard let waiter = state.waiter, state.finished || !state.ready.isEmpty else { return nil }
            state.waiter = nil
            return (waiter, state.ready.isEmpty ? nil : state.take())
        }
        handover?.waiter.resume(returning: handover?.lines)
    }
}

public protocol CommandStreaming: Sendable {
    func stream(_ command: Command) throws -> LineStream
}

public struct SystemCommandStreamer: CommandStreaming {
    private static let bufferedBytes = 8 * 1024 * 1024

    public init() {}

    public func stream(_ command: Command) throws -> LineStream {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        if let environment = command.environment { process.environment = environment }
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch {
            throw SimRexError.launchFailed(command: command.description, detail: error.localizedDescription)
        }
        let feed = LineFeed(capacity: Self.bufferedBytes)
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: DispatchQueue(label: "simrex.stream"))
        source.setEventHandler { if !feed.read(from: descriptor) { source.cancel() } }
        source.setCancelHandler { withExtendedLifetime(pipe) { feed.finish() } }
        source.resume()
        return LineStream(process: process, feed: feed)
    }
}
