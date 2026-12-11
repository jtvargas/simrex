import CSimHost
import Darwin
import Foundation

final class KittyImage: @unchecked Sendable {
    static let id = 735197
    static let query = "\u{1B}_Gi=\(id),s=1,v=1,a=q,t=d,f=24;AAAA\u{1B}\\"
    static let delete = "\u{1B}_Ga=d,d=I,i=\(id),q=2\u{1B}\\"
    private static let byteLimit = 32 * 1024 * 1024

    let placement: InlinePlacement
    let pixels: UnsafeMutableRawPointer
    private let name: String
    private let bytes: Int

    init?(_ placement: InlinePlacement) {
        let bytes = placement.x.pixels * placement.y.pixels * 4
        guard bytes <= Self.byteLimit else { return nil }
        let name = "/simrex-" + String(UInt64.random(in: .min ... .max), radix: 16)
        let fd = SHCreateSharedMemory(name)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard ftruncate(fd, off_t(bytes)) == 0,
              let address = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), address != MAP_FAILED else {
            shm_unlink(name)
            return nil
        }
        self.placement = placement
        self.name = name
        self.bytes = bytes
        pixels = address
    }

    deinit {
        munmap(pixels, bytes)
        unlink()
    }

    func unlink() {
        shm_unlink(name)
    }

    var command: String {
        let x = placement.x, y = placement.y
        let data = Data(name.utf8).base64EncodedString()
        return "\u{1B}[?2026h\u{1B}7\u{1B}[\(y.margin + 1);\(x.margin + 1)H"
            + "\u{1B}_Ga=T,f=32,t=s,i=\(Self.id),s=\(x.pixels),v=\(y.pixels),c=\(x.cells),r=\(y.cells),C=1,q=0;\(data)\u{1B}\\"
            + "\u{1B}8\u{1B}[?2026l"
    }
}
