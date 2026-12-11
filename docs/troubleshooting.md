# Troubleshooting

Start with `simrex doctor`. It checks Xcode, the iOS runtime, `idb_companion`, Rex, the home folder and every running host, and prints the fix beside each line that is not `ok`. `simrex doctor --sim <sim>` adds that simulator's engines and display.

## The screen is not in the pane

| What you see | Why | What to do |
|---|---|---|
| The pane shows text, no screen | The pane's tab is not the one on screen, or the pane is zoomed out | Switch to its tab. The screen hides on purpose when its pane is not visible |
| The screen appears separately in Mission Control | The terminal rejected inline graphics or the native overlay was requested | Unset `SIMREX_RENDERER` and reopen the pane in a local Rex client with graphics support |
| The native overlay is misplaced | The fallback measures the Rex window | Rest the pointer on the pane. Run `SIMREX_RENDERER=native simrex doctor` to check window access |
| The screen never appears | The display or terminal may not support live frames | Run `simrex doctor --sim <name>`. Try `SIMREX_RENDERER=native simrex attach <name>` or use `simrex screenshot` |
| A click does nothing | The pane did not have focus; the first click gives it focus | Click again |

The live screen exists only on the Mac that runs the simulator. A remote Rex client sees the pane's text views.

## A tool says an engine is on a slower rung

Each engine falls back instead of failing, and `simrex status <sim>` shows the rung it is on.

| Engine | Rungs, fastest first |
|---|---|
| automation | gRPC to `idb_companion` → the `idb` command line |
| display | SimulatorKit frames and touch → screenshots through `simctl` |
| logs | live `log stream` → `log show` on demand |
| services | the launchd override store → live switching only |

A slower rung after an Xcode update usually means an undocumented interface changed. Everything keeps working, more slowly.

## A feature does not work in the simulator

A slim simulator has most Apple services off. `simrex services <sim> doctor` lists what cannot work right now; `simrex services <sim> require <feature>` starts what a feature needs. See [Services](services.md).

## Leftover files or simulators

`simrex gc` collects interrupted deletes, simulators whose host died, abandoned spares and late leftovers. It prints what it removed and what it found that belongs to other tools.

## Starting over

```sh
for s in $(simrex list --all --json | jq -r '.sims[].sim'); do simrex down "$s" --delete; done
simrex gc
```

## Known limits

- Display, touch and the service store use undocumented Xcode interfaces. An Xcode update can break them; SimRex falls to a slower rung and says so.
- Xcode's Run button cannot target these simulators, because they live in a private device set. Use `simrex app <sim> run <scheme>`.
- Typed text goes through a US keyboard layout; other text is pasted.
- `SIMREX_HOME` must be short enough for a Unix socket path (about 60 characters).
- Verified on one Mac: Apple M5 Pro, macOS 27.2.1, Xcode 27.2, iOS 27.2, iPhone 18 Pro, Rex 1.0.1, a 2560 × 1440 display at 1×. A Retina display and other devices are untested.
- On macOS builds with the simulator shared-cache defect, simulator memory is about four times higher for stock and slim alike. `simrex doctor --sim <sim>` reports it, and the services view shows a note.
- The iOS Simulator reports the host Mac's real serial number and disk size in Settings › General › About. Keep that screen out of screenshots, recordings and logs you share.
