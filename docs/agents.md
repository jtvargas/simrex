# Agents

SimRex exposes its simulators to AI agents through one MCP server. An agent can start a simulator, read its screen, act on it and delete it.

## Register

```sh
simrex mcp --print-config
```

Prints the lines for Claude Code and Codex with this binary's path and a 10-minute tool timeout (`sim_up` and `app_build_run` can be long). For any other MCP client: the command is `simrex mcp`, the transport is stdio.

## The skill

The repository ships an agent skill, [`skills/simrex`](../skills/simrex/SKILL.md), that teaches an agent the whole workflow: which tool to call when, how to verify each step, what each error means, and how to report. With it installed, "use simrex to check the login screen" is enough.

```sh
scripts/install-skill.sh                  # links it into ~/.claude/skills and ~/.agents/skills
scripts/install-skill.sh <skills folder>  # or into the folder your agent reads
scripts/install-skill.sh --remove
```

The skill works with the MCP tools and, when no MCP server is registered, with the command line (`simrex call <tool> …`), so an agent that can only run shell commands can use it too.

## What the agent does

1. **`sim_up {}`** starts an isolated simulator. Keep `sim`, `generation`, `acquired` and `log_cursor`. Only pass a name or project to intentionally reuse a session.
2. **`ui_describe`** returns the accessibility tree: every element with its label, identifier, value and frame. The agent reads this instead of guessing from pixels.
3. **`ui_tap`** by `id` or `label`, **`ui_type`**, **`ui_swipe`**. Each returns once the screen has settled. **`ui_wait`** waits for an element instead of sleeping.
4. **`services_require ["push", "storekit"]`** starts the background services a test needs. A slim simulator has them off.
5. **`logs_query`** with the cursor returns only the lines since the last call, bounded in size, with a new cursor.
6. **`sim_down`** with the exact `sim` and `generation` cleans up an acquired session. Never remove a reused session without permission. Check `leftovers`.

<img src="media/agent.png" width="797" alt="The output of simrex ui demo describe beside the simulator screen it describes.">

## Tools

| Group | Tools |
|---|---|
| Simulator | `sim_list` `sim_up` `sim_status` `sim_down` |
| App | `app_build_run` `app_install` `app_launch` `app_terminate` `app_list` |
| Screen | `ui_describe` `ui_wait` `ui_tap` `ui_type` `ui_swipe` `ui_button` `ui_screenshot` |
| Logs | `logs_query` `logs_crashes` `logs_export` |
| Services | `services_status` `services_require` `services_enable` `services_disable` `services_doctor` |
| Device | `device_set` `device_push` `device_open_url` |
| Pane | `pane_open` `pane_close` |

`simrex tools` prints every tool with its arguments. Each tool is also a shell command: `simrex call ui_tap sim=demo label=General`.

## Behaviour an agent can count on

- **Errors say what to do next.** A failed call returns a code, a message and a `hint` naming the next tool to call. A tap on a missing element lists what is on screen.
- **Results are bounded.** The accessibility tree, logs, crash reports and build errors are cut to a size a model can read, with a marker and a cursor for more.
- **Order is kept.** Tools that change one simulator run one at a time in the order they arrived, so two agents on one simulator cannot interleave half-finished actions. Reads do not wait behind them.
- **Reasons are visible.** A tool call can carry a `reason`. The person watching the pane sees it under the screen, next to the mark of the touch.
- **Idle simulators are retired.** The MCP server lets go of a simulator 60 seconds after its last call, so a simulator an agent stopped using is retired after its idle window (30 minutes by default) even if the agent's session stays open. The next call reconnects by itself.

## The agent and the pane

In Rex, `pane_open` shows the simulator without taking focus. Human gestures have priority. On `human_control`, wait for the user and inspect again. On `outcome_unknown`, read back the screen or app state before deciding what to do; do not automatically repeat the action.

## Protocol

MCP over stdio. The server accepts the 2026-07-28 revision and the older `initialize` handshake, sends progress for long calls when the client gives a progress token, and honours `notifications/cancelled`.
