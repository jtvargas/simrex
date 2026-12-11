# How it works

```mermaid
flowchart TB
  you["You in a Rex pane<br>simrex attach"] --> host
  agent["Agent<br>simrex mcp"] --> host
  shell["Shell<br>simrex verb"] --> host
  fleet["Fleet: create, boot, delete, sweep, audit<br>runs in the calling process under a file lock"]
  you -.-> fleet
  agent -.-> fleet
  shell -.-> fleet
  host["Sim host: one process per booted simulator<br>serial tool lane, input lane, events, leases"]
  host --> display["Display and touch<br>SimulatorKit"]
  host --> automation["Automation<br>idb_companion over gRPC"]
  host --> apps["Apps and logs<br>simctl, log stream"]
  host --> services["Services<br>launchd store, launchctl"]
  display --> sim["iOS Simulator, headless<br>private device set in ~/.simrex/set"]
  automation --> sim
  apps --> sim
  services --> sim
```

## The pieces

- **One binary.** `simrex` is the CLI, the MCP server (`simrex mcp`), the pane (`simrex attach`) and the per-simulator host (`simrex host`, started for you).
- **No always-on daemon.** A host starts when its simulator boots and exits when the simulator is retired. Clients find it through a Unix socket in `~/.simrex/run/<UDID>/`.
- **The fleet** creates, boots, deletes and audits simulators. It runs inside whichever process asked (the CLI, the MCP server, the pane), serialised across processes by a file lock and recorded in a ledger, so a crash at any point leaves a state the next command repairs.
- **Engines** live in the host. Each does one job and reports the rung it is on:

| Engine | Job | How |
|---|---|---|
| display | Frames, touch, keys, rotation | Xcode's SimulatorKit, the path Simulator.app itself uses |
| automation | Accessibility tree, tap by label, typing, waits | `idb_companion` over gRPC, with the `idb` command line as fallback |
| apps | Install, launch, build and run, push, URLs, device settings | `simctl`, `xcodebuild` |
| logs | A bounded ring of log lines with cursors; crash reports | `simctl spawn log stream` |
| services | Which Apple services run; switching them live | The simulator's launchd override store and `launchctl` |

## Rules the design keeps

- **One at a time, in order.** Tools that change a simulator run in a single lane per simulator, in arrival order. Reads do not wait in it. Touch input has its own lane, so a finger is never stuck behind a build.
- **Every wait has a deadline.** A call returns a result, an error with a hint, or a timeout. A cancelled call frees its lane at once.
- **Engines start in parallel and tools wait only for the engine they need.** `sim_status` answers before the display is up.
- **Fall back, and say so.** When a fast path breaks (an Xcode update, a crashed companion) the engine drops to a slower rung and `simrex status` shows which.
- **Read back.** After a change, what is reported is what the simulator says, not what was asked.
- **Leave nothing.** Everything a simulator writes outside its folder is recorded when it boots and swept when it is deleted, then audited.

## Why these choices

| Choice | Reason |
|---|---|
| Swift, one SwiftPM package | The display path needs Xcode's private frameworks and AppKit; everything else is subprocess work that any language does equally well |
| A pre-booted spare instead of cloning a template | A clone keeps its source's absolute paths and corrupts it; a second boot of a real device takes 1.3 s |
| A docked window instead of drawing in the terminal | Native resolution and 60 frames a second, with the pane's own text UI underneath for everything else |
| `idb_companion` over gRPC | 17 to 94 ms a call against 250 to 500 ms through its command line |
| A private device set | SimRex's simulators never mix with Xcode's, and deleting is unambiguous |

The full plan, the wire protocol and the measurements behind each decision are in [`PLAN.md`](PLAN.md) and [`research/`](research).

## Source layout

| Target | Role |
|---|---|
| `SimRexCore` | Shared types, ports, wire protocol, subprocess runner, tool catalogue |
| `SimRexLifecycle` | Fleet: ledger, spare, boot, delete, sweep, audit, gc, snapshots |
| `SimRexServices` | Service catalogue, override store, live switching, doctor |
| `SimRexAutomation`, `IdbProto` | Accessibility tools over gRPC |
| `SimRexApps` | App and device tools, log ring, crash reports |
| `SimRexDisplay`, `SimHostKit`, `CSimHost` | Frames, touch, keys, the screen view and its dock |
| `SimRexHost` | The per-simulator host, client connection, dispatcher |
| `SimRexRex`, `SimRexPane` | Rex integration and the pane |
| `SimRexMCP`, `simrex` | MCP server, commands, composition root |

```sh
swift build
swift test
```
