import Darwin
import Dispatch
import SimRexDisplay

@MainActor
final class InputReader {
    private static let chunk = 65_536
    private static let loneEscapeWait = 0.04
    private static let openPasteWait = 1.0

    private let descriptor: Int32
    private let onEvents: ([TerminalEvent]) -> Void
    private let onClosed: () -> Void
    private var decoder = InputDecoder()
    private var buffer = [UInt8](repeating: 0, count: InputReader.chunk)
    private var source: (any DispatchSourceRead)?
    private var flushTurn = 0

    init(descriptor: Int32, onEvents: @escaping ([TerminalEvent]) -> Void, onClosed: @escaping () -> Void) {
        self.descriptor = descriptor
        self.onEvents = onEvents
        self.onClosed = onClosed
    }

    func start() {
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.readAvailable() }
        }
        source.resume()
        self.source = source
    }

    func stop() {
        source?.cancel()
        source = nil
    }

    private func readAvailable() {
        let count = read(descriptor, &buffer, buffer.count)
        guard count > 0 else {
            if count == 0 || (errno != EINTR && errno != EAGAIN) {
                stop()
                onClosed()
            }
            return
        }
        let events = decoder.feed(buffer[..<count])
        flushTurn += 1
        if decoder.isWaiting {
            let wait = decoder.hasPartialGraphicsReply ? InlineScreen.replyTimeout : Self.loneEscapeWait
            scheduleFlush(turn: flushTurn, after: wait)
        }
        if decoder.isPasting { scheduleFlush(turn: flushTurn, after: Self.openPasteWait) }
        if !events.isEmpty { onEvents(events) }
    }

    private func scheduleFlush(turn: Int, after wait: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.flushTurn == turn else { return }
                let events = self.decoder.isPasting ? self.decoder.endPaste() : self.decoder.flush()
                if !events.isEmpty { self.onEvents(events) }
            }
        }
    }
}
