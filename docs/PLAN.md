# SimRex implementation plan

This is the contract every module is built against. Research with measured evidence is in `docs/research/plan-*.md`; read your slice before writing code. Where this file and the research disagree, this file wins.

## What changed from the feasibility study

| Study said | Experiments on this Mac showed | Plan |
|---|---|---|
| Clone a booted-once template for fast boot | A clone keeps the source's absolute paths and writes into it; deleting the source leaves ghost folders | No cloning. Keep one **warm spare**: a real device that has booted once and is shut down. Second boot is 1.3 s |
| Slim boots faster | First boot is 10 to 20 s slim or stock; the win is memory (12.8 GiB → 2.7 GiB) and processes (287 → 85) | Slim for memory; spare for speed |
| Archive by cloning to a second set | Clone hops break paths | Keep in place; snapshot and restore `data/` with `cp -cR` |
| Two leftover locations | Six: device folder, `/private/var/tmp/…SimDevice.<UDID>`, `~/Library/Logs/CoreSimulator/<UDID>`, three `/private/var/tmp/com.apple.launchd.*` socket folders per boot, `/private/tmp/…SimDevice.<UDID>`, crash reports carrying the UDID, plus idb lock files | Ledger records all of them; sockets are captured with `lsof` at every boot |
| simhost as a dependency | It cannot see a private device set | Vendored at `2b00094` with an 11-line patch |
| idb CLI | 250 to 500 ms per call | gRPC straight to `idb_companion` (17 to 94 ms); CLI is the fallback rung |
| MCP SDK | Official Swift SDK lags the 2026-07-28 revision | Hand-written dual-era stdio server |

## Processes

```
you ── Rex pane ── simrex attach <sim> ─┐                      ┌─ display engine   SimulatorKit HID (vendored SimHostKit)
agent ── simrex mcp (stdio) ────────────┼─ Unix socket, NDJSON ─┤─ automation       idb_companion over gRPC, CLI fallback
shell ── simrex <verb> ─────────────────┘   <home>/run/<UDID>/  ├─ apps + logs      simctl, log stream → ring buffer
                                             host.sock          └─ services         launchd override store + launchctl
                         client side                 simrex host <UDID>  (one per booted simulator, exits when idle)
   Fleet (ledger, create, spare, boot, delete, sweep, audit) runs in whichever process needs it, under a file lock
```

- **Fleet scope** (`sim_list`, `sim_up`, `sim_down`, `gc`, `doctor`) runs in the calling process. Ledger mutations hold `FileLock(home.lockFile)`; never hold it across a boot or a subprocess that can take seconds, except the ledger write itself.
- **Sim scope** (every other tool) is a request to that simulator's host. The host method name and params are exactly the tool name and arguments in `ToolCatalog`, so MCP and the CLI are pass-throughs.
- **The pane** reads frames itself with `Screens` (zero copy) and sends input to the host as `input_*` requests; it hears other clients' input as `input` events and draws marks.
- **Home** is `~/.simrex` (`SIMREX_HOME` overrides). Nothing is written elsewhere except what Apple's and idb's tools write on their own, and every such path goes into the ledger.

## Modules and what each exports

`SimRexCore` is written and frozen: read `Sources/SimRexCore`. Do not edit it or `Package.swift`; if you need something added, put it in your module and say so in your report.

| Target (language mode) | Owner | Must export |
|---|---|---|
| `SimRexLifecycle` (6) | Lifecycle | `public actor Fleet: FootprintRecording` — `init(home: Home, toolchain: Toolchain, runner: any CommandRunning, services: any ServiceProvisioning, hosts: any HostControlling)`; `list(includeSpares: Bool) async throws -> [SimRecord]`; `resolve(_ handle: String) async throws -> SimRecord`; `up(_ request: UpRequest, deadline: Deadline) async throws -> UpResult`; `down(_ handle: String, policy: DownPolicy?, deadline: Deadline) async throws -> DownResult`; `touch(_ udid: String) async`; `gc(deadline: Deadline) async throws -> GCReport`; `snapshot`/`restore`; `refillSpare(like: SimRecord) async`; `doctor() async -> JSONValue`; `handlers() -> [String: ToolHandler]` for `sim_list`, `sim_up`, `sim_down` |
| `SimRexServices` (6) | Services | `ServiceCatalog.load()`; `public struct ServiceSeeder: ServiceProvisioning` — `init(home: Home, toolchain: Toolchain, runner: any CommandRunning)`; `public func makeServicesEngine(_ context: SimContext) throws -> any HostEngine` (name `services`, the five `services_*` tools); `EntitlementAdvisor.suggestedFeatures(appPath: String, runner:) async -> [String]` |
| `IdbProto`, `SimRexAutomation` (5) | Automation | `public func makeAutomationEngine(_ context: SimContext, input: (any InputInjecting)?) -> any HostEngine` (name `automation`, the seven `ui_*` tools) |
| `SimRexApps` (6) | Apps | `public func makeAppEngines(_ context: SimContext, input: (any InputInjecting)?, suggestFeatures: @escaping @Sendable (String) async -> [String]) -> [any HostEngine]` (names `apps`: `app_*`, `device_*`; `logs`: `logs_*`) |
| `CSimHost`, `SimHostKit`, `SimRexDisplay` (5) | Display | `public func makeInputEngine(_ context: SimContext) -> any HostEngine & InputInjecting` (name `display`, the `input_*` methods in `HostMethod`); `@MainActor public final class SimScreenView: NSView`; `@MainActor public final class PaneDock`; `DisplayProbe` |
| `SimRexHost` (6) | Host | `HostRuntime` (server), `HostConnection` (client), `HostLauncher: HostControlling`, `ToolDispatcher: ToolDispatching`, `protocol HostLifecycle` |
| `SimRexMCP` (6) | MCP | `public struct MCPServer` — `init(dispatcher: any ToolDispatching, tools: [ToolSpec])`, `run() async` |
| `SimRexRex`, `SimRexPane` | Pane (second wave) | Rex CLI wrapper, `simrex.lua`, `pane_open`/`pane_close` handlers; the TUI |
| `simrex` | CLI (second wave) | Commands and the composition root |

Every engine follows `HostEngine`: `start()` after boot (may throw; the host then reports the engine as down and keeps serving the others), `stop()` before shutdown (must not throw, must finish in 5 s), `handlers()` keyed by tool or method name, `status()` a small JSON object merged into `sim_status` under the engine's name.

Handlers decode arguments with `call.decode(Params.self)` into private `Decodable` structs using explicit `CodingKeys` for snake_case, and return a `JSONValue`. Failures an agent can act on are thrown as `ToolFailure(code, message, hint:, retryable:)`: the hint names the next call to make.

### Wire (`Sources/SimRexCore/Wire/Wire.swift`)
Newline-delimited `WireFrame` JSON over `home.hostSocket(udid)`. Client sends `hello`, host answers `welcome`, then `request`/`response` pairs matched by `id`, and `event` frames for the names in `hello.subscribe` (`"*"` for all). A response carries the host's `revision`, a counter that increases on every state change, so a client can tell whether what it shows is stale.

Result conventions: `ui_screenshot` returns `{"image": {"data": <base64>, "mime": "image/jpeg"}, "width", "height", "scale"}`; the MCP layer turns `image` into an image content block. `sim_up` returns Fleet's fields (`sim`, `name`, `device`, `os`, `state`, `boot_ms`, `source`, `policy`) and the dispatcher merges `services`, `screen` and `log_cursor` from `sim_status`.

Coordinates: tools take **points** in the upright interface, top-left origin (the space accessibility frames use). `InputInjecting` takes `UnitPoint` 0…1 in that same upright interface space; the display engine alone converts to framebuffer space using the current interface orientation.

## Behaviour rules every module follows

| Principle | Rule |
|---|---|
| Linearizability | The host runs state-changing tools one at a time per simulator, in arrival order, on one serial executor; reads see the last committed state and return its `revision`. Touch and key input has its own ordered queue so a slow service toggle never delays a finger. Ledger writes are atomic renames under the home lock |
| Deadlock freedom | No lock is held across an `await`. Lock order is home lock, then nothing. Actors never call back into the actor that called them. Every subprocess has a deadline and its pipes are drained concurrently |
| Liveness | Every request has a timeout (`ToolSpec.timeout`, or the request's own) and always gets exactly one response. Long-lived children (companion, log stream) are supervised: restart with backoff 0.5, 1, 2, 4 s, then report the engine degraded; never spin |
| Graceful degradation | Each engine names the rung it is on in `status()` and falls down a ladder instead of failing: display SimulatorKit → idb HID; automation gRPC → `idb --companion`; logs stream → `log show` backfill; services store → live `unload -w` → stock. A down engine fails only its own tools, with a hint |
| Vacuous truth | Asking for a state that already holds succeeds: `sim_down` on a missing simulator, `services_require []`, `app_terminate` of a stopped app, `gc` with nothing to collect, `pane_close` with no pane. Say so in the result (`"already": true`), never error |
| Optimistic UI | The pane shows a toggle as pending the instant the key is pressed, then replaces it with the host's read-back; on failure it reverts and prints why |
| Perceived latency | Anything over 150 ms reports progress: `sim_up` phases go to the pane and Rex status (OSC 7501); the spare makes the common case about 2 s |
| Coyote time | Late is forgiven: a simulator with no client and no call is retired only after its idle window (default 30 min; 2 min after its pane closes); a drag that leaves the screen edge keeps its finger down, clamped; a tap on an element that is still animating waits for it; a toggle pressed during another toggle is queued, not refused |
| Hitstop and impact frame | State changes are held long enough to be seen: an agent's touch mark stays at full strength for 60 ms before fading; a confirmed toggle flashes its row once; the delete audit line stays up before the pane exits |
| Progressive disclosure | Default output is the short form (categories, interactable elements, summary lines); detail is asked for (`detail: daemons`, `deep: true`, `--json`, enter on a row) |
| Information scent | Every row and every error says what it costs or what to do next: memory saved, what stops working, the tool to call. Tool descriptions say when to use the tool |
| SOLID | Engines depend on `SimRexCore` ports only, never on each other; cross-engine needs go through a port (`InputInjecting`, `ServiceProvisioning`, `FootprintRecording`, `EventSink`). One type, one reason to change. New tools are added by a spec plus a handler, without touching the host |

## Code rules
- Swift 6.2, macOS 15. No comments in code. No placeholder or stub left behind: delete `Placeholder.swift` in your target.
- Names say what things do; small types; `private` by default; value types unless identity is needed.
- Run tools by absolute path from `Toolchain`; always through `CommandRunning` with a `Deadline`; never a shell string.
- Tests only for logic where a silent bug is plausible and a consumer would see it (profile delta, store merge, ring cursor, geometry, wire). Swift Testing, in `Tests/SimRexTests/<Module>Tests.swift`. No tests of wiring, defaults or source text.
- Build only your own target: `swift build --target <Target> --scratch-path /tmp/simrex-build/<Target>`. Never plain `swift build`, never `swift test` for the whole package (the integrator does that once).
- To exercise code against a real simulator, make a throwaway package under `/tmp/simrex-dev-<module>/` that depends on this one by path (product `SimRexKit`) and use `SIMREX_HOME=/tmp/simrex-dev-<module>/home`. Clean up every simulator and path you create; never touch the default device set or `~/.simrex`.

## Order
1. Wave 1, in parallel: Lifecycle, Services, Automation, Apps, Display, Host, MCP.
2. Wave 2: Pane (with `SimRexRex`), CLI and composition root.
3. Integration: full build, the test suite once, then end to end on a real simulator: `sim_up` → app → `ui_*` → `services_require` → `logs_query` → `sim_down` with an empty audit; then the pane in Rex; then the MCP server driven as an agent.

## Events (`HostEvent`, published through `EventSink`)
| Name | Data | Published by |
|---|---|---|
| `input` | `{"kind": "touch", "phase": "down"|"move"|"up", "x", "y", "client", "client_kind"}` or `{"kind": "tap", "x", "y", "client", "client_kind"}`; `x`, `y` are `UnitPoint` in the upright interface. `origin` is the sender's client id, and the host does not echo an event to its origin | display engine for raw touches; automation engine when it taps an element (centre of its frame) |
| `note` | `{"text": <reason>, "tool", "client", "client_kind"}` | the host, for every request that carries a `reason` |
| `services` | the short `services_status` summary | services engine after every change |
| `orientation` | `{"orientation": <DeviceOrientation>}` (the interface orientation) | display engine |
| `engine` | `{"engine", "state": "up"|"degraded"|"down", "rung", "detail"}` | the host and any engine whose rung changes |
| `lease` | `{"clients", "idle_deadline"}` | the host |
| `stopping` | `{"reason": "requested"|"idle"|"simulator_shutdown"|"signal"}` | the host, before it closes |

## Leases, idle and the spare
- `SimRecord.idleSeconds` (default 1800) is the idle window. Any request renews it (`lastUsedAt`). While a client is connected the simulator is never retired.
- When the last client disconnects, the host waits out the window (120 s if that last client was a pane), then stops its engines and calls `HostLifecycle.retire(udid:policy:)`: `ephemeral` → shutdown, delete, sweep, audit; `keep` → shutdown.
- `Fleet.up` never refills the spare itself (a one-shot CLI would exit mid-warm-up). The host calls `HostLifecycle.refillSpare(like:)` once its engines are up.
- Live service changes last until shutdown; the seeder re-applies `record.profile` before every boot. `persist: true` saves the changed profile through `ProfileRecording`.

## Added by the reliability audit

Found by breaking the first version on purpose; each item was reproduced before the fix and re-run after it.

- **Engines start in parallel and a tool waits only for the engine it needs.** `sim_up` returns `starting` with the engines still coming up; `sim_status` reports `start_ms` per engine.
- **Cancellation reaches the host.** `host_cancel` frees the serial lane at once; fleet calls (`sim_up`, `sim_down`) run to completion and only their reply is dropped, so a cancelled start never leaves a simulator without a host.
- **A retry never repeats a change.** After a lost connection the dispatcher repeats only tools that are safe to repeat or were never written.
- **Per-client cap.** More than 512 requests in flight from one client get a retryable `busy` reply.
- **Settling is read from frames.** After an action a tool returns once no frame has arrived for 150 ms (limit 1.5 s); the quiescence stream is the fallback when the display engine is down. `host_settle` exposes it to other engines.
- **Logs keep two lanes.** Launched apps and everything else share one sequence but are evicted separately, so a chatty daemon cannot push the app's lines out of the ring. `logs_query` defaults to the launched apps and reports `stream.lost_lines`.
- **Start-up phases.** `ProgressScope.report` (a task-local) carries the fleet's phases to MCP progress notifications, the CLI ticker and the pane.
- **Processes are part of the footprint.** Delete, `up` and `gc` find simulator processes by `SIMULATOR_UDID` in their environment and kill those whose `launchd_sim` is gone. `down` is serialised per simulator with a `deleting:<pid>` mark.
- **`sim_list` reads `device.plist`** for state and caches sizes, repairs a booted simulator that lost its host, and reports damaged ledger records under `problems` instead of hiding or deleting them.
- **The dock** is paced (60 Hz only while something moves), receives no frames while hidden, and decides whether its tab is displayed from the Rex window title with the session's active window as fallback.
- **An agent's hold lapses.** The MCP server's connection to a host is released 60 s after its last call (`ToolDispatcher.agentIdleRelease`), so the idle window runs while an agent session sits open. The pane keeps its connection for as long as it is attached.
- **`app_launch` waits for the app to be in front.** The automation engine reports the frontmost app through `FrontmostReporting`; the apps engine waits for the launched pid (limit 10 s) and then for the frames to stop.
