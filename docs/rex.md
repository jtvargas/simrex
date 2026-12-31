# The Rex pane

`simrex attach <sim>` turns a Rex pane into a simulator: the live screen, its services and its logs.

<img src="media/rex-session.png" width="799" alt="A Rex window with three panes: a shell with simrex commands, the simulator's logs, and the SimRex pane with the live simulator screen.">

## The screen

Run `simrex` to use this project's simulator in the current pane. With inline graphics the screen is part of the Rex window, including in Mission Control. Hidden tabs pause screen updates. If the terminal cannot accept inline frames, SimRex falls back to a native overlay. `SIMREX_RENDERER=native simrex` forces that mode; Mission Control treats the overlay as a separate window.

| Input | What it does |
|---|---|
| Click, drag | Touch and swipe |
| Scroll | Scroll |
| Option-drag | Pinch |
| `i` | Type manually if a focused text field is not detected. In type mode, keys and pastes go to the simulator; `ctrl+g` returns to pane controls |
| `s` | Save a PNG of the simulator screen to your Desktop. The pane shows the saved path |
| `Shift+S` | Copy the simulator screen to the Mac clipboard as an image, without saving a file |
| `h` `k` `r` | Home, lock, rotate |
| `d` `+` `-` | Dark or light, larger or smaller text |
| `?` | Help |
| `q` | Quit. If nothing else is using the simulator you choose: delete, keep, or leave running |

Screenshots include only the simulator screen, without touch indicators or pane controls. In type mode, press `ctrl+g` first to use these shortcuts.

When an agent touches the simulator, an orange mark shows where, and the last line of the pane shows the reason the agent gave.

The first click on a pane that does not have focus gives it focus, as in any Rex pane.

When macOS lets Rex read window titles, switching to another Rex session also pauses the screen. Inline graphics work without Screen Recording permission; without it SimRex can still detect inactive tabs and zoomed-out panes within the session.

## Services view (`v`)

<img src="media/services.png" width="799" alt="The services view: 16 categories with state, cost and what stops working when off; one category switched on and expanded to its daemons.">

Every category of Apple background services, whether it is on, what it costs and what stops working without it. The state shown is read back from the simulator.

| Key | Action |
|---|---|
| arrows | Move |
| `space` | Switch the row on or off now, in the running simulator |
| `enter` | Show the row's daemons |
| `s` | Save the row's state to the simulator's profile, so it survives a reboot |
| `d` | Check which features cannot work with what is on |
| `S` | Turn everything on |
| `esc` | Back to the screen |

## Logs view (`l`)

<img src="media/logs.png" width="799" alt="The logs view: live log lines with time, process and message, one error in red.">

Live log lines from the simulator. `e` shows errors only, `f` only the app launched through SimRex, `esc` goes back.

## Keys in any pane

After `simrex rex install`:

| Key | Action |
|---|---|
| `ctrl+p` `s` | Pick a simulator and open it beside this pane |
| `ctrl+p` `b` | Open this project's simulator beside this pane |
| `ctrl+p` `v` | Toggle the services view of the SimRex pane |
| `ctrl+p` `ctrl+p` | Send a real `ctrl+p` |

`simrex rex install` writes `~/.simrex/rex/simrex.lua` and adds one `dofile` line to `~/.config/rex/init.lua`. `simrex rex uninstall` removes both.

## Agents and the pane

An agent running inside Rex can call `pane_open` to show its simulator beside its own pane without taking focus, and `pane_close` when it is done. One simulator has one pane: a second `pane_open` returns the existing one.

## If the screen is not where the pane is

Only the native fallback measures the Rex window. Rest the pointer on the pane for a moment to update its placement. More in [Troubleshooting](troubleshooting.md).
