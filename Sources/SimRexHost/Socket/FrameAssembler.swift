import Foundation
import SimRexCore

struct FrameAssembler {
    private static let newline: Int32 = 0x0A

    private var partial = Data()

    mutating func feed(_ chunk: UnsafeRawBufferPointer, onLine: (Data) throws -> Void) throws {
        guard let base = chunk.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        var start = 0
        while let found = memchr(base + start, Self.newline, chunk.count - start) {
            let end = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(found))
            if !partial.isEmpty {
                partial.append(base + start, count: end - start)
                let line = partial
                partial = Data()
                try onLine(line)
            } else if end > start {
                try onLine(Data(bytes: base + start, count: end - start))
            }
            start = end + 1
        }
        guard start < chunk.count else { return }
        partial.append(base + start, count: chunk.count - start)
        if partial.count > LineFramer.maximumLineBytes {
            partial = Data()
            throw SimRexError.invalid("frame exceeds \(LineFramer.maximumLineBytes) bytes")
        }
    }
}
