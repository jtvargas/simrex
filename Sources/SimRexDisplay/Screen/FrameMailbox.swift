import Foundation
import SimHostKit

final class FrameMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var newest: Frame?

    func put(_ frame: Frame) -> Bool {
        lock.withLock {
            let wasEmpty = newest == nil
            newest = frame
            return wasEmpty
        }
    }

    func take() -> Frame? {
        lock.withLock {
            defer { newest = nil }
            return newest
        }
    }
}
