# Using the command line

When the MCP tools are not available, every tool is reachable through `simrex call`. Names, arguments and results are the same as in [tools.md](tools.md).

## Calling a tool

```sh
simrex call <tool> key=value … --json
```

- A value that parses as JSON is sent as JSON: `limit=5`, `relaunch=true`, `'features=["push","storekit"]'`, `'from=[200,600]'`.
- Anything else is sent as text: `label=General`, `reason="open General"`.
- Nested objects go in `--args` as one JSON object; `key=value` pairs are applied on top:
  ```sh
  simrex call device_set sim=demo --args '{"location":{"lat":37.33,"lon":-122.01}}'
  simrex call ui_type sim=demo text=hello --args '{"into":{"label":"Email"}}'
  ```
- Always pass `--json` and parse the result. Without it the output is formatted for people.

## Results and failures

- Success: the result as JSON on standard output, exit status 0.
- Failure: a plain message and a `hint:` or `next:` line, exit status 1. It is not JSON, even with `--json`, and the error code is not printed: recognise the failure by its message. Hints name commands instead of tools (`simrex up demo` for `sim_up`).
- Wrong usage: exit status 2 with the command's usage line.

```sh
if out=$(simrex call ui_tap sim=demo label=General reason="open General" --json 2>&1); then
  echo "$out" | jq -r .settled
else
  echo "$out"        # message and hint
fi
```

## A whole session

```sh
simrex call sim_up name=demo --json                      # keep .sim and .log_cursor
simrex call pane_open sim=demo --json
simrex call app_build_run sim=demo scheme=MyApp directory="$PWD" --json
simrex call ui_describe sim=demo --json
simrex call ui_tap sim=demo id=login.button reason="open sign in" --json
simrex call ui_wait sim=demo label=Email --json
simrex call logs_query sim=demo cursor="$CURSOR" --json  # then use .next_cursor
simrex call sim_down sim=demo --json
```

## Screenshots

`simrex call ui_screenshot` returns the image as base64 inside JSON. Write a file instead and read that (`demo` is the simulator's name or handle):

```sh
simrex ui demo screenshot --out /tmp/demo.png --format png --max-width 804
```

## Commands that have no tool

| Command | Use |
|---|---|
| `simrex tools` | Every tool with its arguments |
| `simrex doctor`, `simrex doctor --sim <sim>` | Check the Mac, or one simulator's engines |
| `simrex snapshot <sim> <name>` / `simrex restore <sim> <name>` | Save and put back a simulator's data. Both shut it down first |
| `simrex gc` | Collect abandoned simulators and leftovers |
| `simrex list --json` | Same as `sim_list` |

## Do not run

These stay off limits even when a hint mentions one.

- `simrex attach`: it is the interactive pane and needs a terminal. Use `pane_open` so it opens beside you.
- `simrex logs <sim> --follow`: it never returns. Use `logs_query` with a cursor.
- `simrex gc --foreign`: it deletes leftovers of simulators SimRex did not create. Only when the user asks.
- `simrex rex install` / `uninstall`: they edit the user's Rex configuration.
