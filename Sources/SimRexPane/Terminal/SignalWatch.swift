import Darwin
import Dispatch

@MainActor
final class SignalWatch {
    private var sources: [any DispatchSourceSignal] = []

    func on(_ signals: [Int32], _ handler: @escaping (Int32) -> Void) {
        for number in signals {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { handler(number) }
            }
            source.resume()
            sources.append(source)
        }
    }

    func cancel() {
        for source in sources { source.cancel() }
        sources = []
    }
}
