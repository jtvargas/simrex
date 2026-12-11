import Synchronization

final class EngineReadiness: Sendable {
    let all = Gate()
    private let gates: [String: Gate]
    private let starting: Mutex<Set<String>>

    init(names: [String]) {
        gates = Dictionary(names.map { ($0, Gate()) }, uniquingKeysWith: { first, _ in first })
        starting = Mutex(Set(names))
        if names.isEmpty { all.open() }
    }

    var pending: [String] { starting.withLock { $0.sorted() } }

    func gate(for engine: String) -> Gate {
        gates[engine] ?? all
    }

    func settle(_ engine: String) {
        gates[engine]?.open()
        let settled = starting.withLock { starting -> Bool in
            starting.remove(engine)
            return starting.isEmpty
        }
        if settled { all.open() }
    }

    func release() {
        for gate in gates.values { gate.open() }
        all.open()
    }

    func settled(_ engines: [String]?, within limit: Duration) async -> [String] {
        let awaited = engines.map { $0.compactMap { gates[$0] } } ?? [all]
        _ = await Race.run(within: limit) {
            for gate in awaited { await gate.passage() }
        }
        return pending
    }
}
