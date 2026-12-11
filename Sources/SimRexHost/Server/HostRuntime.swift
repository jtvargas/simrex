import Foundation
import SimRexCore

public final class HostRuntime: Sendable {
    private let context: SimContext
    private let engines: [any HostEngine]
    private let lifecycle: any HostLifecycle
    private let hub: HostEventHub
    private let options: HostOptions

    public convenience init(context: SimContext, engines: [any HostEngine], lifecycle: any HostLifecycle, eventHub: HostEventHub) {
        self.init(context: context, engines: engines, lifecycle: lifecycle, eventHub: eventHub, options: .standard)
    }

    init(context: SimContext, engines: [any HostEngine], lifecycle: any HostLifecycle, eventHub: HostEventHub, options: HostOptions) {
        self.context = context
        self.engines = engines
        self.lifecycle = lifecycle
        self.hub = eventHub
        self.options = options
    }

    public func run() async throws {
        let udid = context.udid
        guard await lifecycle.isSimulatorBooted(udid: udid) else {
            throw HostFailure.notRunning(context.record.name, detail: "it is shut down, so there is nothing for a host to serve")
        }
        let endpoint = try await HostEndpoint.claim(home: context.home, udid: udid, patience: options.claimPatience)
        let (signals, intake) = AsyncStream.makeStream(of: HostSignal.self)
        let post: HostSignal.Post = { intake.yield($0) }
        let names = engines.map(\.name)
        let roster = EngineRoster(names: names)
        let readiness = EngineReadiness(names: names)
        let ingress = HostIngress(options)
        let supervisor = EngineSupervisor(engines: engines, roster: roster, readiness: readiness, events: hub,
                                          startLimit: options.engineStart, stopLimit: options.engineStop)
        let loop = HostLoop(HostLoop.Parts(
            record: context.record, lifecycle: lifecycle, hub: hub, options: options, table: MethodTable(engines: engines), roster: roster,
            readiness: readiness, ingress: ingress, reporter: StatusReporter(engines: engines, roster: roster, limit: options.engineStatus),
            clientObservers: engines.compactMap { $0 as? any ClientObserving }, post: post))
        hub.observe { event in
            guard event.name == EventName.engine else { return }
            roster.record(event.data)
            post(.engineChanged)
        }
        let listener = SocketListener(descriptor: endpoint.listening) { descriptor in
            if let connection = ingress.accept(descriptor) { post(.accepted(connection)) }
        }
        let signalWatch = options.watchesSignals ? SignalWatch { post(.stop(.signal)) } : nil
        let bootWatch = BootWatch.start(udid: udid, lifecycle: lifecycle, every: options.bootPoll, misses: options.bootMisses) {
            post(.stop(.simulatorShutdown))
        }
        let startup = Task {
            await supervisor.startAll()
            post(.enginesSettled)
        }

        let reason = await loop.serve(signals)

        hub.publish(HostEvent(EventName.stopping, ["reason": .string(reason.rawValue)]))
        listener.close()
        bootWatch.cancel()
        startup.cancel()
        await loop.windDown()
        readiness.release()
        await supervisor.stopAll()
        endpoint.release()
        await loop.disconnectAll()
        intake.finish()
        signalWatch?.cancel()
        if reason == .idle {
            await lifecycle.retire(udid: udid, policy: await loop.policy, generation: await loop.retirementGeneration, deadline: .after(options.retirement))
        }
        await loop.finishRefill(cancelling: reason == .signal)
    }
}
