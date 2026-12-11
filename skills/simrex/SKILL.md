---
name: simrex
description: 'Drives iOS simulators through SimRex. Starts a slim simulator, builds and runs an Xcode scheme in it, reads the screen as an accessibility tree, taps and types by id or label, switches Apple services (push, StoreKit, iCloud) on live, reads app logs and crash reports, and deletes the simulator with no leftovers. Use when the user says "use simrex", or asks to run, test, verify, debug, screenshot or demo an iOS app in a simulator, reproduce a UI bug, send a test push, open a deep link, or check app logs. Works through the simrex MCP tools or the simrex command line.'
---

# SimRex

SimRex runs iOS simulators that you start, read, act on and delete through tools. You read the screen as an accessibility tree, act on elements by id or label, and confirm every result by reading it back. The person watching sees the simulator live in a terminal pane with the reason for each of your actions.

## Choose the interface

1. **MCP tools** named `sim_up`, `ui_tap`, …: use them. The prefix depends on the client (`mcp__simrex__sim_up`, `mcp__simrex_sim_up`). The examples here show arguments as JSON; where a client exposes tools as shell commands the same arguments are flags, and `<tool> --help` gives the exact form.
2. **Otherwise the command line**, which runs the same tools and prints the same results:
   ```sh
   simrex call <tool> key=value … --json
   ```
   Details and quoting rules: [references/cli.md](references/cli.md).
3. **`simrex` is not installed** (`command -v simrex` prints nothing): stop and tell the user to run `scripts/install.sh` in the SimRex repository, then `simrex doctor`. Do not fall back to `xcrun simctl` or Simulator.app.

SimRex simulators live in a private device set. `xcrun simctl`, `xcodebuild -destination` and Xcode's Run button cannot see them, so use SimRex for everything, including builds.

## The loop

Work through these in order. Copy the list into your plan for any task longer than a few calls.

```
- [ ] 1. Simulator: sim_list, then sim_up
- [ ] 2. Show it: pane_open
- [ ] 3. App: app_build_run, or app_install + app_launch
- [ ] 4. Services the test needs: services_require
- [ ] 5. Observe, act, verify (repeat)
- [ ] 6. Evidence: logs_query, logs_crashes, ui_screenshot
- [ ] 7. Finish: sim_down, report
```

**1. Simulator.** Call `sim_list` first and reuse a simulator the user named or one that already serves this project. Otherwise `sim_up {"name": "<task-or-project>"}`. Keep two values from the result: `sim` (the handle every other tool takes) and `log_cursor`. `sim_up` takes a few seconds from the spare and up to 25 s cold; if `starting` lists engines, the first tool that needs one waits for it.

**2. Show it.** Call `pane_open {"sim": …}` once so the user can watch. If it fails because you are not running inside Rex (`not_in_rex`), carry on without a pane; do not run `simrex attach` yourself.

**3. App.** `app_build_run {"sim": …, "scheme": "<Scheme>", "directory": "<project folder>"}` builds, installs and launches; allow minutes. A failed build returns the compiler's errors with file and line: fix the code and call it again. For an existing `.app` use `app_install` then `app_launch`. For an app that is already there, including Apple's (Settings is `com.apple.Preferences`), find the bundle id with `app_list {"sim": …, "include_system": true}` and `app_launch` it. `app_launch` returns once the app is in front. If its `settled` is `timeout`, the app was not in front within 10 s: `ui_wait` for one of its elements before acting.

**4. Services.** A slim simulator has Apple's background services off. Before testing push, purchases, universal links, iCloud, HealthKit, Siri, Spotlight and the like, call `services_require {"sim": …, "features": ["push", "storekit"]}` and check every entry has `ok: true`. That proves the service is running; the recipes show how to prove a feature end to end (for push, a banner arriving).

**5. Observe, act, verify.**
- Observe: `ui_describe`. It lists what is on screen with `type`, `id`, `label`, `value` and `frame` in points. An empty list, `app: null` or a `note` means the app is not in front yet: `ui_wait` for an element you expect, then read again. Web content (Safari, web views) is only listed with `{"deep": true, "filter": "all"}`.
- Act: `ui_tap`, `ui_type`, `ui_swipe`, `ui_button`, always with a `reason`.
- Verify: `ui_wait` for the element the action should produce, then `ui_describe` again. An action that returned without an error is not proof; the screen is.

**6. Evidence.** `logs_query {"sim": …, "cursor": <log_cursor>}` returns the launched app's lines since the cursor, oldest first; pass each `next_cursor` to the next call. For the newest lines instead, omit the cursor and pass a `limit`. `logs_crashes` lists crash reports. Take a `ui_screenshot` only for what the tree cannot say (layout, colour, images).

**7. Finish.** `sim_down {"sim": …}` deletes an ephemeral simulator and returns `leftovers`; its pane needs no separate closing. An empty `leftovers` and a `sim_list` without the simulator are the confirmation that nothing remains. Leave it running only if the user asked to keep looking at it, and say so.

## Rules

- **Select by `id`, then exact `label`, then `value`; points are the last resort.** Matching is a case-sensitive substring, and a row often carries its value inside the label (`"Model Name, iPhone 18 Pro"`). On `ambiguous`, the error lists the candidates: pick one by its `id` or full label.
- **Never sleep.** `ui_wait` with a selector waits for an element; with no selector it waits until the screen is quiet.
- **Read `settled` on every action.** `quiet`: the screen stopped changing. `timeout`: still changing, so call `ui_wait` with no selector, then go on. `unknown`: could not be measured. In every case the proof of the result is a `ui_wait` for the element you expect.
- **Only what is on screen is listed**, and an element at the edge may be partly outside it (a frame with a negative `y`, or one ending past the screen height): scroll it fully into view before tapping. To scroll down, `ui_swipe` upward, for example `from [200, 600]` `to [200, 250]`, then `ui_describe` again. A list keeps moving after the finger lifts, so read where things are instead of computing it. Stop when two reads in a row are identical.
- **Coordinates are screen points**, origin top-left, the same units as `frame` and `screen`. From a screenshot, divide pixel coordinates by its `scale`. If your client does not hand you the image, save one with the screenshot command in [references/cli.md](references/cli.md) and open the file.
- **Typing:** pass `into` to name the field; when a button and a field share a label, `into` picks the field. Read `field.value` in the result; `altered: true` means iOS changed the text (capitalisation, correction).
- **System alerts and banners are part of the screen.** `modal` is set while an alert is up; answer it with `ui_tap` on its button label. A notification banner is listed first with `overlay: true`.
- **Give a `reason`** of a few words on every tool that accepts one. It is shown under the simulator to the person watching.
- **Follow the hint.** A failure carries `code`, `message` and `hint`; the hint names the next call. Do it once, unless it asks for something outside your task or on the do-not-run list in [references/cli.md](references/cli.md). If the same call fails the same way twice, stop and report, do not loop. Common codes: [references/errors.md](references/errors.md).
- **Respect bounds.** `truncated: true` (tree), `more: true` with `next_cursor` (logs) and `cut: true` (long text, crash reports) mean there is more: narrow the query (`match`, `process`, `contains`, `level`) or page with the cursor.
- **One simulator per task, and only yours.** `sim_down` stops a simulator for every client. Do not stop or reconfigure a simulator you did not start unless the user asked.
- **Keep data only on request.** `sim_up {"policy": "keep"}` makes a simulator that survives `sim_down` with its apps and data; the default is deleted.
- **Do not share the About screen.** Settings › General › About in a simulator shows the host Mac's real serial number and disk size. Do not put it in a screenshot or quote those values in a report.

## Tools at a glance

| Group | Tools |
|---|---|
| Simulator | `sim_list` `sim_up` `sim_status` `sim_down` |
| App | `app_build_run` `app_install` `app_launch` `app_terminate` `app_list` |
| Screen | `ui_describe` `ui_wait` `ui_tap` `ui_type` `ui_swipe` `ui_button` `ui_screenshot` |
| Logs | `logs_query` `logs_crashes` `logs_export` |
| Services | `services_status` `services_require` `services_enable` `services_disable` `services_doctor` |
| Device | `device_set` `device_push` `device_open_url` |
| Pane | `pane_open` `pane_close` |

Arguments and result fields of each: [references/tools.md](references/tools.md).

## Report to the user

End with what a reader needs to trust the result:

1. What you did, in the order it happened, by screen and control name.
2. The evidence: the element or value you read back, the log line, the crash report name, or the screenshot.
3. Anything that failed, with the error's message, and what you tried.
4. The simulator's state: deleted with `0 leftovers`, or still running under which name.

## More

- Worked examples (login flow, push, deep link, permissions, dark mode, crash, saved state): [references/recipes.md](references/recipes.md)
- Every tool with arguments and results: [references/tools.md](references/tools.md)
- Using the command line instead of MCP: [references/cli.md](references/cli.md)
- Error codes and what to do: [references/errors.md](references/errors.md)
