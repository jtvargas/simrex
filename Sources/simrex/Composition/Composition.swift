import Foundation
import SimRexApps
import SimRexAutomation
import SimRexCore
import SimRexDisplay
import SimRexHost
import SimRexLifecycle
import SimRexRex
import SimRexServices

struct Client: Sendable {
    let home: Home
    let toolchain: Toolchain
    let runner: any CommandRunning
    let fleet: Fleet
    let hosts: any HostControlling
    let resolve: SimResolver
    let dispatcher: ToolDispatcher
    let tools: any ToolDispatching

    var rexInstaller: RexInstaller { RexInstaller(home: home, toolchain: toolchain, runner: runner) }
}

enum Composition {
    private struct Ground: Sendable {
        let home: Home
        let toolchain: Toolchain
        let runner: SystemCommandRunner

        static func resolve(_ environment: [String: String]) async throws -> Ground {
            let runner = SystemCommandRunner()
            return Ground(home: Home.resolve(environment: environment), toolchain: try await Toolchain.resolve(runner: runner, environment: environment), runner: runner)
        }

        func fleet(hosts: any HostControlling) -> Fleet {
            Fleet(home: home, toolchain: toolchain, runner: runner, services: ServiceSeeder(home: home, toolchain: toolchain, runner: runner), hosts: hosts)
        }
    }

    static func client(_ kind: ClientKind, environment: [String: String] = ProcessInfo.processInfo.environment,
                       directory: String = FileManager.default.currentDirectoryPath, subscribe: [String] = []) async throws -> Client {
        let ground = try await Ground.resolve(environment)
        let launcher = HostLauncher(home: ground.home, toolchain: ground.toolchain)
        let fleet = ground.fleet(hosts: launcher)
        let resolve = SimResolver(fleet: fleet)
        let panes = PaneTools(home: ground.home, toolchain: ground.toolchain, runner: ground.runner, resolve: { try await resolve($0) })
        let hello = ClientHello(name: ClientName.resolve(kind, environment: environment), kind: kind, subscribe: kind == .pane ? ["*"] : subscribe)
        let dispatcher = ToolDispatcher(home: ground.home, client: hello, fleet: fleet.handlers(), local: panes.handlers(), resolve: { try await resolve($0) },
                                        launcher: launcher, idleRelease: kind == .mcp ? ToolDispatcher.agentIdleRelease : nil)
        return Client(home: ground.home, toolchain: ground.toolchain, runner: ground.runner, fleet: fleet, hosts: launcher, resolve: resolve,
                      dispatcher: dispatcher, tools: CallerContext(dispatcher: dispatcher, directory: directory))
    }

    static func withClient<Value>(_ kind: ClientKind = .cli, subscribe: [String] = [], _ body: (Client) async throws -> Value) async throws -> Value {
        let client = try await client(kind, subscribe: subscribe)
        do {
            let value = try await body(client)
            await client.dispatcher.close()
            return value
        } catch {
            await client.dispatcher.close()
            throw error
        }
    }

    static func host(udid: String, environment: [String: String] = ProcessInfo.processInfo.environment) async throws -> HostRuntime {
        let ground = try await Ground.resolve(environment)
        let fleet = ground.fleet(hosts: StandingHost())
        let hub = HostEventHub()
        let context = SimContext(record: try await fleet.resolve(udid), home: ground.home, toolchain: ground.toolchain, runner: ground.runner,
                                 streamer: SystemCommandStreamer(), events: hub, footprint: fleet, profiles: fleet)
        let runner = ground.runner
        let display = makeInputEngine(context)
        let automation = makeAutomationEngine(context, input: display)
        let engines: [any HostEngine] = [display, try makeServicesEngine(context), automation]
            + makeAppEngines(context, input: display, frontmost: automation,
                             suggestFeatures: { await EntitlementAdvisor.suggestedFeatures(appPath: $0, runner: runner) })
        let lifecycle = FleetLifecycle(fleet: fleet, boot: BootProbe(toolchain: ground.toolchain, runner: ground.runner, setPath: ground.home.deviceSet.path))
        return HostRuntime(context: context, engines: engines, lifecycle: lifecycle, eventHub: hub)
    }
}
