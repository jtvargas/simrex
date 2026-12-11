# Deleting and keeping

By default a SimRex simulator is temporary: it is deleted when you close it or stop using it, and deletion removes every file and process it created. A simulator can also be kept.

## Two policies

| Policy | On `simrex down`, or when idle | Use it for |
|---|---|---|
| `ephemeral` (default) | Shut down, deleted, swept, audited | Test runs, agent sessions, anything you can recreate |
| `keep` (`simrex up <name> --keep`) | Shut down; apps and data stay; the next `simrex up <name>` boots it again | A simulator with a signed-in account or seeded data |

`simrex down <sim> --delete` and `simrex down <sim> --keep` override the policy for one call.

`simrex stop` keeps the current project's data. `simrex delete` removes it. Give either command a name or UDID to choose a simulator explicitly. For cleanup in scripts use the exact `sim` and `generation` from `up --json` and only clean up when `acquired` was true. A subsequent acquisition invalidates the old generation, so `simrex down "$sim" --generation "$generation"` fails safely instead of stopping someone else's session.

An ephemeral simulator that nobody uses is retired by itself: 30 minutes after the last tool call, or 2 minutes after its last pane closes.

## What delete removes

The iOS Simulator scatters files well outside its device folder. Delete removes all of it:

- the device folder (apps, data, caches)
- the per-simulator folders in `/private/var/tmp`, `/private/tmp` and the user temp folder
- the simulator's log folder in `~/Library/Logs/CoreSimulator`
- the launchd socket folders of every boot (three per boot, recorded at boot time)
- crash reports that name the simulator
- `idb`'s lock files for it
- its records, logs, build products and snapshots in `~/.simrex`
- any simulator process that outlived its simulator (found by the simulator's id in the process environment, and killed)

Then it searches all of those places again and prints the result:

```
deleted demo · freed 306 MB · 0 leftovers
```

Anything that could not be removed is listed by path instead of being hidden. Shared files (runtime images, module caches, `CoreSimulator.log`) are never touched.

## Snapshots

```sh
simrex snapshot demo signed-in      # save the simulator's data under a name
simrex restore demo signed-in       # put it back
```

Both shut the simulator down first. A snapshot is a copy-on-write clone, so it takes seconds and little disk space until the data diverges.

## The spare

By default SimRex prepares at most one spare in the background. Set `SIMREX_SPARE_LIMIT=0` before starting a host to disable warmups. `simrex list --all` includes spares; `simrex list --sizes` measures disk use instead of relying on cached figures.

## Collecting what is left

```sh
simrex gc
```

Collects idle simulators, deletes that were interrupted, abandoned spares, and late leftovers of simulators already deleted. It also lists what simulators made by other tools left behind on this Mac, and removes those only with `--foreign`.

## Where things live

Simulators live in a private device set, `~/.simrex/set`, so they do not appear in Xcode's device list and Xcode's simulators do not appear in SimRex.

| Folder in `~/.simrex` | Holds |
|---|---|
| `set/` | The simulators |
| `ledger/` | One record per simulator; `tombstones/` for deleted ones |
| `run/` | Sockets and process files of running hosts |
| `logs/` | Host logs per simulator |
| `snapshots/`, `builds/`, `profiles/` | Snapshots, build products, your service profiles |
| `rex/`, `cache/` | The Rex script, cached measurements |
