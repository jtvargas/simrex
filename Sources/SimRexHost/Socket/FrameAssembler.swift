import Foundation
import SimRexCore

struct FrameAssembler {
    private static let newline: Int32 = 0x0A

    private var partial = Data()
    private let ingress: HostIngress?

    init(ingress: HostIngress? = nil) {
        self.ingress = ingress
    }

    mutating func discard() {
        if !partial.isEmpty { ingress?.releasePartial(partial.count) }
        partial = Data()
    }

    mutating func feed(_ chunk: UnsafeRawBufferPointer, onLine: (Data) throws -> Void) throws {
        guard let base = chunk.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        var start = 0
        while let found = memchr(base + start, Self.newline, chunk.count - start) {
            let end = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(found))
            if !partial.isEmpty {
                try append(base + start, count: end - start)
                defer { discard() }
                try onLine(partial)
            } else if end > start {
                try onLine(Data(bytes: base + start, count: end - start))
            }
            start = end + 1
        }
        guard start < chunk.count else { return }
        try append(base + start, count: chunk.count - start)
    }

    private mutating func append(_ bytes: UnsafePointer<UInt8>, count: Int) throws {
        guard partial.count + count <= LineFramer.maximumLineBytes else {
            throw SimRexError.invalid("frame exceeds \(LineFramer.maximumLineBytes) bytes")
        }
        try ingress?.retainPartial(count)
        partial.append(bytes, count: count)
    }
}
