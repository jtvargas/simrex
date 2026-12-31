# SimRex

Run iOS simulators from the terminal: a command-line tool, an MCP server for AI agents, and a live view of the simulator inside a [Rex](https://www.superlogical.com/rex) pane.

<p align="center">
  <a href="docs/media/simrex-demo.mp4"><img src="docs/media/simrex-demo.webp" width="720" alt="Screen recording of a Rex window with three panes: a shell, the simulator's logs, and the simulator itself. Commands in the shell start the simulator, tap through Settings by label, start two services and delete the simulator."></a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/version-0.2.1-blue?style=flat-square" alt="Version 0.2.1">
  <img src="https://img.shields.io/badge/macOS-15%2B%20·%20Apple%20silicon-black?style=flat-square" alt="macOS 15 or newer on Apple silicon">
  <img src="https://img.shields.io/badge/Xcode-27-1575F9?style=flat-square" alt="Xcode 27">
  <img src="https://img.shields.io/badge/Swift-6-F05138?style=flat-square" alt="Swift 6">
  <img src="https://img.shields.io/badge/MCP-29%20tools-6E56CF?style=flat-square" alt="MCP server with 29 tools">
</p>

Start a simulator, run your app and verify a tap without leaving the terminal. SimRex uses Apple's iOS runtime with a smaller set of background services. Use `simrex up --profile stock` when you need Apple's defaults.

[Install](#install) · [Quick start](#quick-start) · [SimRex vs Device Hub](#simrex-vs-device-hub) · [Try the example app](#try-the-example-app)

## What it does

- **Prepares one spare by default.** SimRex boots it once, then shuts it down until the next compatible request. Set `SIMREX_SPARE_LIMIT=0` to disable spares.
- **Starts slim.** Services such as Siri, Spotlight, iCloud and widgets are off by default. Enable the ones your app needs while the simulator runs, for example with `simrex enable push`.
- **Shows the simulator in a Rex pane.** Run `simrex` to open the project's simulator. Click, drag, scroll, or type into a focused field. Press `ctrl+g` to return to pane controls. Press `s` to save a screenshot to your Desktop or `Shift+S` to copy it to the clipboard.
- **Gives agents 29 tools over MCP.** Read the screen as an accessibility tree, tap and type by id or label, wait for an element, build and run an Xcode scheme, read logs from a cursor, send a push, open a URL. The same tools are available as shell commands.
- **Deletes completely.** `simrex down` removes the simulator's folder, its files in temp and log folders, its crash reports and any process it left running, then lists anything that remains.

[Getting started](docs/getting-started.md) · [The Rex pane](docs/rex.md) · [Agents](docs/agents.md) · [Services](docs/services.md) · [Deleting and keeping](docs/lifecycle.md) · [How it works](docs/architecture.md) · [Troubleshooting](docs/troubleshooting.md)

## SimRex vs Device Hub

With the same Trail app open, SimRex ran **92 simulator processes instead of 366**. Its simulator processes had an **81% smaller combined memory footprint**. Apple's stock simulator used less CPU in the same short sample.

Use **SimRex** for terminal workflows, scripted UI checks and running multiple isolated simulators. Choose **Device Hub** when you want Xcode's device list and the full set of Apple services without configuring them.

| What we measured | SimRex 0.2.1 · slim | Device Hub 27.3 · stock | Difference with SimRex |
|---|---:|---:|---:|
| Trail · processes | 92 | 366 | 75% fewer |
| Trail · memory footprint | 3.14 GiB | 16.32 GiB | 81% lower |
| Trail · threads | 227 | 856 | 73% fewer |
| Trail · CPU time per 1 s sample | 16.75 ms | 11.47 ms | 46% higher |
| Trail · context switches per sample | 151 | 230 | 34% fewer |
| Trail · interrupt wakeups per sample | 36 | 59 | 39% fewer |
| Device data on disk after launching Trail | 280 MiB | 2,485 MiB | 89% less |
| Home Screen · processes | 87 | 295 | 71% fewer |
| Home Screen · memory footprint | 2.74 GiB | 13.46 GiB | 80% lower |
| Settings · processes | 89 | 315 | 72% fewer |
| Settings · memory footprint | 3.00 GiB | 14.50 GiB | 79% lower |

**Scope:** Two fresh iPhone 18 Pro simulators on iOS 27.2 (24B8117), Apple M5 Pro, 64 GB, macOS 27.2.1, Xcode 27.3. These are simulator process trees, **not total Mac RAM or viewer performance**. SimRex flagged [possible reduced cache sharing](docs/troubleshooting.md#a-shared-cache-warning-or-unexpectedly-high-memory-use), which can inflate memory use. Short samples vary; don't extrapolate these numbers to battery life or other Macs.

### Command timings

For automation, we compared the SimRex CLI with `xcrun simctl` targeting the stock device shown in Device Hub. These are **not** timings of clicks in Device Hub.

| Task | SimRex | `xcrun simctl` |
|---|---:|---:|
| Check whether the device is running | 14.8 ms | 96.0 ms |
| Save a 1206 × 2622 PNG | 101.5 ms | 383.0 ms |
| List installed apps (40 on each) | 251.0 ms | 97.9 ms |
| List devices (1 private vs 15 in Xcode) | 12.9 ms | 98.9 ms |

SimRex also reports engine health in `status` and running state in the app list. The device lists differ in size, so the last row measures these two setups, not equal inventories.

<details>
<summary>Method, raw samples and benchmark commands</summary>

We opened the Home Screen, Settings and then Trail on both devices. Device Hub displayed the default-set simulator. SimRex used a separate device set, the default slim profile (173 services off) and no spare. Both viewers showed Trail; the Rex pane could be hidden during the earlier samples.

- [Resource sampler](scripts/measure-simulators.swift): medians of three paired one-second intervals per screen. Counts and summed `ri_phys_footprint` include `launchd_sim` and descendants, excluding host tools, viewers and shared CoreSimulator services. CPU, context switches and wakeups use processes present at both ends of an interval. The disk row is one `du -sk` reading of each device's `data` directory, excluding runtimes and build products.
- [Workflow runner](scripts/compare-workflows.py): one warmup, then five alternating pairs per command. Medians include CLI startup, not output validation. The runner checks device state, the Trail bundle and native PNG dimensions.
- [Raw samples and environment](docs/research/device-hub-0.2.1.json). Differences use unrounded values from one run on one Mac.

To sample your own pair, install and launch Trail on both simulators, keep both in portrait, and run from the SimRex checkout. Set `SLIM` and `STOCK` to their respective UDIDs and `SIMREX_HOME` to the directory containing your SimRex device set.

```sh
swiftc -O Sources/SimRexServices/Engine/SimProcessTree.swift scripts/measure-simulators.swift -o /tmp/measure-simulators
/tmp/measure-simulators "$SLIM" "$STOCK"
SIMREX_HOME="${SIMREX_HOME:-$HOME/.simrex}" python3 scripts/compare-workflows.py --binary "$(command -v simrex)" "$SLIM" "$STOCK"
```

</details>

## Try the example app

<img src="docs/media/trail.webp" width="880" alt="Trail running in SimRex on an iPhone 18 Pro. Tapping Start hike by label changes the Lake Agnes screen to show End hike.">

The screenshot shows the actual simulator after the tap. The commands alongside it show how to verify the new button label without hard-coding screen coordinates.

Download and unzip [Trail's source and artwork](https://github.com/jtvargas/simrex/releases/download/v0.2.1/Trail-Example.zip). After [installing SimRex](#install), run this inside `Trail-Example`. If `simrex list` already shows a simulator named `Trail`, use a new name throughout.

```sh
sh build.sh
simrex up Trail
simrex app Trail install ./Trail.app
simrex app Trail launch com.simrex.Trail
simrex inspect --sim Trail
simrex tap "Start hike" --sim Trail
simrex ui Trail wait --label "End hike"
```

To watch in Rex, run `simrex attach Trail` in a second pane before tapping. When finished, `simrex down Trail` deletes the example simulator and its data.

## Use cases

**An agent checks its own change.** After editing code, the agent builds the app, opens the screen it changed and reads the result, while you watch in the pane next to it.

```sh
simrex up feature-x
simrex app feature-x run MyApp
simrex ui feature-x tap --label "Settings"
simrex ui feature-x wait --label "Notifications"     # exit status 1 if it never appears
simrex ui feature-x describe                         # elements with label, id, value, frame
```

**Reproduce a bug and collect the evidence.** Follow the reported steps by label, then read what the app logged and whether it crashed.

```sh
simrex ui demo tap --label "Checkout"
simrex logs demo --level error
simrex crashes demo
```

**Test push notifications, deep links or purchases.** Start the service the feature needs, then trigger it. No reboot and no extra tools.

```sh
simrex services demo require push
simrex call device_push sim=demo bundle_id=com.me.myapp --args '{"payload":{"aps":{"alert":"Order shipped"}}}'
simrex open demo "myapp://orders/42"
```

**Run several simulators side by side.** One per branch, per agent or per test run. Each has its own name, its own log cursor and its own order of operations, and none of them appear in Xcode's device list.

```sh
simrex up branch-a && simrex up branch-b
simrex list
```

**Script a smoke test.** Every command returns an exit status and can print JSON, so a shell script or a CI step can start a simulator, run the app, check a screen and clean up.

```sh
session=$(simrex up --json) || exit 1
sim=$(jq -er '.sim' <<<"$session") || exit 1
generation=$(jq -er 'select(.acquired) | .generation' <<<"$session") || exit 1
simrex app "$sim" run MyApp && simrex ui "$sim" wait --label Welcome --timeout-ms 15000
status=$?
simrex down "$sim" --generation "$generation" || exit 1
exit "$status"
```

**Keep a prepared simulator.** A signed-in account or seeded data survives between sessions, and a snapshot returns it to a known state.

```sh
simrex up staging --keep
simrex snapshot staging signed-in
simrex restore staging signed-in
```

**Check appearance variants.** Switch dark mode or text size and save a screenshot for each.

```sh
simrex call device_set sim=demo appearance=dark text_size=accessibility-large
simrex ui demo screenshot --out dark-large.png --format png
```

## Install

On an Apple silicon Mac running macOS 15 or newer, open Xcode 27 and install an iOS Simulator runtime under **Settings → Components**. Then use [Homebrew](https://brew.sh) to install `idb` and its companion:

```sh
brew tap meta/fb && brew trust meta/fb && brew install meta/fb/idb

git clone https://github.com/jtvargas/simrex.git
cd simrex
scripts/install.sh                 # build and install ~/.local/bin/simrex
export PATH="$HOME/.local/bin:$PATH"
simrex --version
```

The first build takes a few minutes. If `~/.local/bin` isn't already on your `PATH`, add the `export` line to `~/.zshrc` for future terminals. SimRex stores its simulators and state in `~/.simrex`.

### Rex shortcuts (optional)

For a live pane, open [Rex](https://www.superlogical.com/rex) 1.0 or newer. `simrex run` and `simrex attach` work without shortcuts. To enable the [keyboard shortcuts](docs/rex.md#keys-in-any-pane), run these commands in Rex:

```sh
simrex rex install        # add the SimRex actions, check the config and reload Rex
simrex rex status         # confirm the integration is installed
```

Press `Ctrl+P` then `B` to open the project's simulator beside your shell. `simrex rex uninstall` removes the integration without uninstalling SimRex.

Run `simrex doctor` to check your setup. If you only use the CLI or MCP, you can ignore the `rex integration` warning.

## Quick start

```sh
# From your Xcode project
simrex run                # pick a scheme if needed, build, launch and open beside the shell in Rex
simrex inspect            # see the controls on screen
simrex tap Login          # tap by label
simrex screenshot         # save an image
simrex enable push        # start and check push services
simrex logs               # follow until Ctrl-C in a terminal
simrex stop               # shut down but keep the data
simrex delete             # permanently remove it
```

To see just the simulator, run `simrex` in a Rex pane. `simrex run --headless` skips the pane; `--fresh` creates another simulator. If several belong to this project, `simrex list` shows their handles. Pass `--sim <handle>` to `run`, `tap`, `inspect`, `screenshot` and `enable`, or a positional handle to `logs`, `stop` and `delete`. Existing `up`, `attach`, `ui`, `app` and `down` commands still work.

For an agent, run these from the cloned SimRex repository:

```sh
simrex mcp --print-config     # print registration commands for Claude Code and Codex
scripts/install-skill.sh      # link the skill into ~/.claude/skills and ~/.agents/skills
```

With the skill installed, a request such as "use simrex to open the login screen and check the error message" is enough. Details: [Getting started](docs/getting-started.md) and [Agents](docs/agents.md).

## Screens

<img src="docs/media/rex-session.png" width="820" alt="A Rex window with three panes: a shell with simrex commands, the simulator's logs, and the SimRex pane showing the live simulator screen.">

The simulator in a Rex pane, beside the shell that drives it and its logs. → [The Rex pane](docs/rex.md)

<img src="docs/media/agent.png" width="820" alt="The output of simrex ui demo describe, listing each element with label, id and frame, beside the simulator screen it describes.">

`simrex ui <sim> describe` (the `ui_describe` tool) lists the elements on screen; an agent reads this instead of a screenshot. The image is one screenshot with the empty middle of the window cropped out. → [Agents](docs/agents.md)

<img src="docs/media/services.png" width="820" alt="The services view of the pane: categories of Apple services with state, memory cost and what stops working when off.">

The services view: each category's state, approximate memory cost and what stops working without it. → [Services](docs/services.md)

<img src="docs/media/delete.png" width="820" alt="Shell output of simrex down demo: deleted demo, the bytes freed and 0 leftovers; then simrex list printing no simulators.">

`simrex down` deletes the simulator and reports what it freed and what remains. → [Deleting and keeping](docs/lifecycle.md)

## How it works

- **One binary** contains the CLI, the MCP server, the pane and a host process that is started per booted simulator. There is no always-on daemon.
- **The host** runs the simulator's engines: display and touch (Xcode's SimulatorKit), accessibility (`idb_companion` over gRPC), apps and logs (`simctl`), services (launchd).
- **Clients** (a shell, the pane, an agent) talk to the host over a local socket. Calls that change a simulator run one at a time in arrival order; reads and touch input do not wait behind them.
- **Each engine has a fallback path.** If the fast path fails, the engine switches to a slower one and `simrex status` shows which is in use.
- **Simulators live in a private device set** (`~/.simrex/set`), separate from Xcode's.

More in [How it works](docs/architecture.md); the design notes and measurements are in [`docs/PLAN.md`](docs/PLAN.md) and [`docs/research`](docs/research).

## Documentation

| Goal | Page |
|---|---|
| Install and run the first simulator | [Getting started](docs/getting-started.md) |
| Use the pane: touch, type, keys, views | [The Rex pane](docs/rex.md) |
| Connect Claude Code, Codex or another MCP client; install the skill | [Agents](docs/agents.md) |
| Choose which Apple services run | [Services](docs/services.md) |
| Keep, snapshot, delete and collect simulators | [Deleting and keeping](docs/lifecycle.md) |
| Design and source layout | [How it works](docs/architecture.md) · [`PLAN.md`](docs/PLAN.md) |
| Problems and known limits | [Troubleshooting](docs/troubleshooting.md) · `simrex doctor` |

`simrex --help` lists every command; `simrex tools` lists every tool with its arguments.

## Status

Display, touch and service control use undocumented Xcode interfaces (the ones Simulator.app uses), so an Xcode update can break them. Known limits are listed in [Troubleshooting](docs/troubleshooting.md#known-limits).

## Development

```sh
swift build
swift test
scripts/check-latency.py demo --binary .build/release/simrex --clients 2
```

Use a running test simulator for the optional latency check. It fails if the 95th percentile of 20 `list` or `status` calls is 100 ms or more. Run with `DEVELOPER_DIR` pointing to each Xcode installation you support; also check `doctor --sim` and live input after changing Xcode.

Source layout: [How it works](docs/architecture.md#source-layout).

## Licence

Original SimRex code is [MIT licensed](LICENSE). Third-party components retain their own licences.

## Credits

SimRex uses the service catalogue of [simslim](https://github.com/MobAI-App/simslim), display and touch code from [simhost](https://github.com/InsaneArts/simhost), the pane approach of [duorex](https://github.com/InsaneArts/duorex), and [idb](https://github.com/meta/idb). Licences and notices: `simrex licenses` or [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
