# Errors

A failed call returns `code`, `message` and `hint`. Through MCP it is a tool result with `isError: true`; on the command line it is the message and a `hint:` or `next:` line, with exit status 1.

The hint always names the next step. Do that step once. If the same call then fails the same way, stop and report the message to the user.

## Screen

| Code | What happened | Do this |
|---|---|---|
| `element_not_found` | No element matched within the timeout. The message lists what is on screen | Read that list. The target may need a `ui_swipe` to scroll into view, a different label, or an earlier step that did not happen |
| `ambiguous` | Several elements matched. The message lists each with type, id, label and frame | Call again with that element's `id`, its exact full label, or as a last resort its frame's centre as `x`, `y` |
| `element_off_screen` | The element exists but is outside the screen | `ui_swipe` toward it, then `ui_describe` |
| `element_moving` | The element moved between being found and being pressed | `ui_wait` with no selector, then repeat |
| `no_focused_field` | Text was sent but no field has focus | Call `ui_type` with `into` naming the field |
| `no_frontmost_app` | No app answered for the screen within the wait | `ui_wait` for an element of the app, or `app_launch` it |
| `app_not_responding` | The app did not answer an accessibility request | `ui_wait` with no selector; if it repeats, check `logs_query` at level `error` and `logs_crashes` |
| `app_went_away` | The app exited during the action | `logs_crashes`, then report the crash |
| `invalid` | An argument is wrong. The message names it, the expected type or the allowed values | Fix the argument. A point outside the screen means pixels were passed where points are expected |

## Simulator and host

| Code | What happened | Do this |
|---|---|---|
| `sim_not_found` | No simulator has that name or id. The hint lists the ones that exist | Use a listed name, or `sim_up` |
| `sim_not_booted` | The simulator is shut down | `sim_up` with the same name |
| `connection_lost` | The simulator's host stopped during the call. The message says whether the call may have been applied | `sim_status`, then `ui_describe` to see what changed, before repeating a call that changes something |
| `engine_down` | One engine (display, automation, logs, services) is not available | `sim_status` shows which and why. Tools that do not need it still work |
| `busy` | Too many calls in flight from this client | Wait for results before sending more |
| `timed_out` | The call ran past its deadline | Read the hint; a long build needs a longer client timeout |
| `cancelled` | The call was cancelled by the client | Nothing; repeat it if still wanted |
| `home_unusable` | SimRex cannot write its home folder | Report to the user; it needs a writable `SIMREX_HOME` |

## Apps and builds

| Code | What happened | Do this |
|---|---|---|
| `build_failed` | The scheme did not compile. Errors come with file and line | Fix the first error, build again |
| `install_failed` | The bundle is not a simulator build, or is damaged | Build for the simulator with `app_build_run` |
| `app_not_installed` | No app has that bundle id | `app_list` |
| `launch_failed` | The app did not start | `logs_crashes` |

## Services and device

| Code | What happened | Do this |
|---|---|---|
| `unknown_service` | Not a feature, category or managed label. The hint lists valid ids | Use a listed id |
| `services_not_applied` | Some daemons did not start or stop. The result names them | `services_doctor` for the feature; a `needs_reboot` entry needs `sim_down` with `keep` and `sim_up` |
| `push_not_allowed` | The app is not installed or may not notify | Trigger the app's own permission prompt, answer it with `ui_tap` on `Allow`, then send again |
| `push_failed` | The payload was rejected | Check it has an `aps` object |

## Pane

| Code | What happened | Do this |
|---|---|---|
| `not_in_rex` | The caller is not running inside Rex | Continue without a pane |
| `rex_split_failed`, `rex_failed` | Rex refused the request | Continue without a pane and mention it in the report |
