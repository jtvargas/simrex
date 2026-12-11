import Foundation
import SimRexCore
import Synchronization

final class FrameChannel: Sendable {
    private static let readChunk = 64 * 1024
    private static let readsPerWake = 16
    private static let retainedCapacity = 64 * 1024

    private struct Wiring {
        let reader: any DispatchSourceRead
        let writer: any DispatchSourceWrite
        var pending = Data()
        var sent = 0
        var readerActive = false
        var writerActive = false
        var openSources = 2
        var closeReason: String?
    }

    private enum Flush {
        case drained
        case blocked
        case failed(String)
    }

    private let descriptor: Int32
    private let wiring: Mutex<Wiring>
    private let assembler: Mutex<FrameAssembler>
    private let refusal: Data?
    private let onFrame: @Sendable (WireFrame, Int) -> Data?
    private let onClose: @Sendable (String) -> Void

    init(descriptor: Int32, ingress: HostIngress? = nil, refusal: Data? = nil,
         onFrame: @escaping @Sendable (WireFrame, Int) -> Data?, onClose: @escaping @Sendable (String) -> Void) {
        let queue = DispatchQueue(label: "simrex.host.channel")
        assembler = Mutex(FrameAssembler(ingress: ingress))
        self.descriptor = descriptor
        self.refusal = refusal
        self.onFrame = onFrame
        self.onClose = onClose
        wiring = Mutex(Wiring(reader: DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue),
                              writer: DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: queue)))
        wiring.withLock { wiring in
            wiring.reader.setEventHandler { self.drainInbound() }
            wiring.reader.setCancelHandler { self.sourceCancelled() }
            wiring.writer.setEventHandler { self.drainOutbound() }
            wiring.writer.setCancelHandler { self.sourceCancelled() }
        }
    }

    func activate() {
        wiring.withLock { wiring in
            guard !wiring.readerActive, wiring.closeReason == nil else { return }
            wiring.readerActive = true
            wiring.reader.resume()
        }
    }

    @discardableResult
    func send(_ line: Data, backlogLimit: Int) -> Bool {
        let failure = wiring.withLock { wiring -> String? in
            if let reason = wiring.closeReason { return reason }
            let backlog = wiring.pending.count - wiring.sent
            guard backlog == 0 || backlog + line.count <= backlogLimit else { return "the peer fell behind with \(backlog) bytes unread" }
            if wiring.sent >= Self.retainedCapacity, wiring.sent >= backlog {
                wiring.pending.removeSubrange(0..<wiring.sent)
                wiring.sent = 0
            }
            wiring.pending.append(line)
            guard !wiring.writerActive else { return nil }
            switch flush(&wiring) {
            case .drained: return nil
            case .blocked:
                wiring.writerActive = true
                wiring.writer.resume()
                return nil
            case .failed(let reason): return reason
            }
        }
        guard let failure else { return true }
        close(reason: failure)
        return false
    }

    func close(reason: String = "closed by this side") {
        wiring.withLock { wiring in
            guard wiring.closeReason == nil else { return }
            wiring.closeReason = reason
            shutdown(descriptor, SHUT_RDWR)
            if !wiring.readerActive { wiring.reader.resume() }
            if !wiring.writerActive { wiring.writer.resume() }
            wiring.reader.cancel()
            wiring.writer.cancel()
        }
    }

    private func drainInbound() {
        var ending: String?
        var rejection: Data?
        assembler.withLock { assembler in
            withUnsafeTemporaryAllocation(byteCount: Self.readChunk, alignment: 1) { scratch in
                for _ in 0..<Self.readsPerWake {
                    let count = read(descriptor, scratch.baseAddress, scratch.count)
                    if count > 0 {
                        do {
                            try assembler.feed(UnsafeRawBufferPointer(rebasing: scratch[..<count])) { line in
                                if let reply = onFrame(try WireFrame.parse(line), line.count) {
                                    send(reply, backlogLimit: HostWire.replyBacklog)
                                }
                            }
                        } catch let failure as ToolFailure {
                            ending = failure.message
                            rejection = ResponseLine.encode(.failure(failure), request: HostWire.handshakeRequest, revision: 0)
                            return
                        } catch {
                            ending = "the peer sent a frame that is not valid"
                            rejection = refusal
                            return
                        }
                    } else if count == 0 {
                        ending = "the peer closed it"
                        return
                    } else if errno != EINTR {
                        if errno != EAGAIN && errno != EWOULDBLOCK { ending = UnixSocket.describe(errno) }
                        return
                    }
                }
            }
        }
        if let rejection { send(rejection, backlogLimit: HostWire.replyBacklog) }
        if let ending { close(reason: ending) }
    }

    private func drainOutbound() {
        let failure = wiring.withLock { wiring -> String? in
            guard wiring.writerActive, wiring.closeReason == nil else { return nil }
            switch flush(&wiring) {
            case .drained:
                wiring.writerActive = false
                wiring.writer.suspend()
                return nil
            case .blocked: return nil
            case .failed(let reason): return reason
            }
        }
        if let failure { close(reason: failure) }
    }

    private func flush(_ wiring: inout Wiring) -> Flush {
        while wiring.sent < wiring.pending.count {
            let offset = wiring.sent
            let written = wiring.pending.withUnsafeBytes { bytes in
                write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
            }
            if written > 0 {
                wiring.sent += written
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                return .blocked
            } else if errno != EINTR {
                return .failed(UnixSocket.describe(errno))
            }
        }
        wiring.pending.removeAll(keepingCapacity: wiring.pending.count <= Self.retainedCapacity)
        wiring.sent = 0
        return .drained
    }

    private func sourceCancelled() {
        let reason = wiring.withLock { wiring -> String? in
            wiring.openSources -= 1
            return wiring.openSources == 0 ? wiring.closeReason : nil
        }
        guard let reason else { return }
        assembler.withLock { $0.discard() }
        Darwin.close(descriptor)
        onClose(reason)
    }
}
