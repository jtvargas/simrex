import Foundation
import Synchronization

final class SignalWatch: Sendable {
    private static let watched = [SIGTERM, SIGINT]

    private let sources: Mutex<[any DispatchSourceSignal]>

    init(onSignal: @escaping @Sendable () -> Void) {
        sources = Mutex(Self.watched.map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { onSignal() }
            source.resume()
            return source
        })
    }

    func cancel() {
        sources.withLock { sources in
            for source in sources { source.cancel() }
            sources = []
        }
        for number in Self.watched { signal(number, SIG_DFL) }
    }
}

enum BootWatch {
    static func start(udid: String, lifecycle: any HostLifecycle, every interval: Duration, misses allowed: Int,
                      onShutdown: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        Task {
            var misses = 0
            while misses < allowed {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                misses = await lifecycle.isSimulatorBooted(udid: udid) ? 0 : misses + 1
            }
            onShutdown()
        }
    }
}
