import Foundation

enum PidFile {
    private static let capacity = 32

    static func read(_ descriptor: Int32) -> Int32? {
        withUnsafeTemporaryAllocation(byteCount: capacity, alignment: 1) { buffer in
            let count = pread(descriptor, buffer.baseAddress, capacity, 0)
            guard count > 0 else { return nil }
            let text = String(decoding: UnsafeRawBufferPointer(rebasing: buffer[..<count]), as: UTF8.self)
            return Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    static func write(_ pid: Int32, to descriptor: Int32) -> Bool {
        let text = Array("\(pid)\n".utf8)
        return ftruncate(descriptor, 0) == 0 && pwrite(descriptor, text, text.count, 0) == text.count
    }

    static func isCurrent(_ descriptor: Int32, at url: URL) -> Bool {
        var held = stat()
        var named = stat()
        guard fstat(descriptor, &held) == 0, stat(url.path, &named) == 0 else { return false }
        return held.st_ino == named.st_ino && held.st_dev == named.st_dev
    }
}
