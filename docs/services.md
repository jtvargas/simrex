# Services

A stock iOS Simulator starts about 290 processes. Most of them are Apple's background services: Siri, Spotlight indexing, iCloud, widgets, Health, News, analytics. An app under test rarely needs them. SimRex starts the simulator without them and lets you switch each one on while it runs.

## Profiles

A profile says which services stay on.

| Profile | What it does |
|---|---|
| `slim` (default) | Turns off 173 launchd services in 16 categories |
| `stock` | Leaves the simulator as Apple ships it |
| a file in `~/.simrex/profiles/<name>.json` | Your own: `{"except": ["search"], "keep": ["com.apple.apsd"]}` keeps one category and one service on. The format is simslim's |

```sh
simrex up demo                      # slim
simrex up demo --profile stock
simrex up demo --profile mine
```

The profile is written into the simulator before it boots, so the services never start. Nothing is killed after the fact.

## Seeing what is on

```sh
simrex services demo status
```

Each category with its state (`on`, `off`, or `6/14 off`), its approximate memory cost and what stops working without it. The state is read back from the running simulator, never assumed from what was asked.

## Switching while it runs

```sh
simrex services demo require push storekit     # by feature: starts what the feature needs
simrex services demo on search                 # by category
simrex services demo off search
```

`simrex enable push storekit` runs `require` for the project. Add `--persist` to save the change across boots. `require` and `doctor` prefer features; `on` and `off` need an explicit scope when names overlap, e.g. `feature:icloud` or `category:icloud`.

`status --detail daemons` distinguishes disabled, enabled but not loaded, loaded and running. A loaded on-demand service may have no PID. `require` checks readiness, not end-to-end delivery. A failed live load can require a reboot; failed checks exit nonzero.

## What cannot work right now

```sh
simrex services demo doctor
```

Lists the features that will fail with the current set of services and the category to switch on for each. When an app is installed, SimRex reads its entitlements and suggests the features it needs.

## In the pane

Press `v` in the SimRex pane for the same table, live. `space` switches the selected row, `enter` shows its daemons, `s` saves it. See [The Rex pane](rex.md).

## What is never switched off

SpringBoard, the display and input daemons, accessibility, the test and debugging daemons, logging, and everything the simulator needs to boot and to be driven. The catalogue of what can be switched off comes from [simslim](https://github.com/MobAI-App/simslim).
