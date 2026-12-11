# Getting started

From nothing to a simulator in a Rex pane that you and an agent can both drive.

## Requirements

| Need | Why | Get it |
|---|---|---|
| Apple silicon Mac, macOS 15 or newer | The display and touch path uses Xcode's simulator frameworks | |
| Xcode 27 with an iOS simulator runtime | The simulators themselves. iOS 18.5 or newer keeps services off across boots | Xcode → Settings → Components |
| `idb_companion` | Reading the screen through accessibility, tapping by label | `brew tap meta/fb && brew trust meta/fb && brew install meta/fb/idb` |
| Rex 1.0 or newer | The pane. Everything else works in any shell | [superlogical.com/rex](https://www.superlogical.com/rex) |

## 1. Install

```sh
git clone https://github.com/jtvargas/simrex.git
cd simrex
scripts/install.sh
export PATH="$HOME/.local/bin:$PATH"
simrex --version
```

The script builds a release binary and installs it at `~/.local/bin/simrex` by default. The first build compiles the gRPC stack and takes a few minutes. If `~/.local/bin` isn't already on your `PATH`, add the `export` line to `~/.zshrc` for future terminals. For a different location, use `PREFIX=/usr/local scripts/install.sh` and put `/usr/local/bin` on your `PATH` instead.

The installer signs locally and verifies the binary before replacing a previous installation. Set `SIMREX_SIGN_IDENTITY` to a signing identity to request a timestamped hardened-runtime signature. This does not notarize or publish the binary.

Set `SIMREX_HOME` to move the default `~/.simrex` data directory.

## 2. Check the Mac

```sh
simrex doctor
```

Each `warn` or `fail` includes a suggested fix. The `rex integration` warning only concerns optional keyboard shortcuts. To enable them, run `simrex rex install` in Rex, then `simrex rex status` to confirm.

## 3. Start a simulator

In an Xcode project, `simrex run` starts a simulator for the project and launches the app. Pick a scheme once or specify `--scheme MyApp`. Use `--project MyApp.xcodeproj` or `--workspace MyApp.xcworkspace` to select a container. `--device "iPhone 18 Pro"` selects a model, `--fresh` requests a separate simulator, and `--headless` skips opening a neighboring Rex pane. Use `simrex inspect`, `simrex tap Login`, `simrex logs` and `simrex screenshot` from the same project.

To work without a project, give the simulator a name:

```sh
simrex up demo
```

The first `up` creates and boots a simulator (about 12 seconds) and then prepares a spare in the background, so the next `up` is quick. The simulator is slim: Apple's background services are off until you ask for them.

```sh
simrex status demo      # engines, services, screen, who is connected
simrex list             # every simulator SimRex manages
```

## 4. See it in Rex

In a Rex pane:

```sh
simrex attach demo
```

The simulator appears inside the pane. Click, drag and scroll to interact. Press `?` for help, `v` for services, `l` for logs, or `q` to quit.

With the optional [Rex shortcuts](rex.md#keys-in-any-pane), press `Ctrl+P` then `S` to pick a simulator or `Ctrl+P` then `B` to open the project's simulator beside the current pane.

## 5. Give it to an agent

```sh
simrex mcp --print-config
```

This prints the exact registration lines for Claude Code and Codex with this binary's path. After registering, ask the agent to "start a simulator and open Settings": it calls `sim_up`, reads the screen with `ui_describe`, and acts. Details in [Agents](agents.md).

## 6. Run your app

```sh
simrex app demo run MyScheme        # from your project folder: build, install, launch
simrex logs demo --follow           # the app's log lines
simrex services demo require push   # start what a feature needs, live
```

Build products stay inside `~/.simrex`, not in `DerivedData`.

## 7. Finish

```sh
simrex down demo
```

An ephemeral simulator (the default) is shut down, deleted and swept, and the command prints what it freed and `0 leftovers`. A simulator started with `simrex up demo --keep` is shut down with its apps and data in place. See [Deleting and keeping](lifecycle.md).

## Uninstall

```sh
simrex rex uninstall
for s in $(simrex list --all --json | jq -r '.sims[].sim'); do simrex down "$s" --delete; done
rm -rf ~/.simrex ~/.local/bin/simrex
```
