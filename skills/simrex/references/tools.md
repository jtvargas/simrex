# Tool reference

Every tool, its arguments and the fields of its result that matter. Results may carry more fields than listed; rely on the ones here. `*` marks a required argument. `sim` is always the handle from `sim_up` or `sim_list` (a name or a UDID). `reason` is accepted wherever listed and is shown to the person watching.

## Contents

- [Simulator](#simulator): `sim_list` `sim_up` `sim_status` `sim_down`
- [App](#app): `app_build_run` `app_install` `app_launch` `app_terminate` `app_list`
- [Screen](#screen): `ui_describe` `ui_wait` `ui_tap` `ui_type` `ui_swipe` `ui_button` `ui_screenshot`
- [Logs](#logs): `logs_query` `logs_crashes` `logs_export`
- [Services](#services): `services_status` `services_require` `services_enable` `services_disable` `services_doctor`
- [Device](#device): `device_set` `device_push` `device_open_url`
- [Pane](#pane): `pane_open` `pane_close`

## Simulator

### sim_list
`spares` includes spare simulators; `sizes` measures disk use. Returns `sims` with `sim`, `name`, `project`, `device`, `os`, `state`, `policy`, `idle_minutes`, `last_used` and cached `size_bytes` when available. `problems` appears when a record is damaged.

### sim_up
Omit `name` and `project` for isolation. A name or absolute project path requests reuse. Save `acquired` and `generation` for cleanup.

| Argument | Meaning |
|---|---|
| `name` | Name to give it. Reused if it exists |
| `device` | Model, for example `"iPhone 18 Pro"` (default) |
| `os` | Runtime, for example `"iOS 27.2"` (default: newest installed) |
| `profile` | `"slim"` (default), `"stock"`, or a saved profile name |
| `requires` | Features that must work from boot, for example `["push", "storekit"]` |
| `policy` | `ephemeral` (default, deleted when closed or idle) or `keep` |
| `idle_minutes` | Idle minutes before the policy applies (default 30) |

Returns `sim`, `name`, `log_cursor`, `state`, `source` (`spare`, `cold`, `existing`), `boot_ms`, `policy`, `services` (`profile`, `disabled`, `managed`, `processes`), and `starting`: engines still coming up. A `warning` appears when a request could not be applied as asked.

### sim_status
`sim*`. Returns `state` (`running`, `starting`, `degraded`), `clients`, `log_cursor`, `idle_minutes`, and `engines`: for each of `apps`, `automation`, `display`, `logs`, `services` its `state`, `rung` and details. `display.screen` is the size in points.

### sim_down
`sim*`, `generation`, `policy` (`delete` or `keep`; default: the simulator's own). For automatic cleanup pass the exact UDID and generation from an acquired session. Returns `already`, `policy`, `freed_bytes`, `leftovers` (empty when clean).

## App

### app_build_run
Builds a scheme for the simulator, installs and launches it. Build products stay inside SimRex's home, not in DerivedData.

| Argument | Meaning |
|---|---|
| `sim*`, `scheme*` | |
| `directory` | Folder to look in (default: the caller's working directory) |
| `project` / `workspace` | Path, when the folder has more than one |
| `configuration` | Default `Debug` |
| `reason` | |

Returns `bundle_id`, `pid`, `build_ms`. A failed build returns up to 20 compiler errors with `file`, `line`, `message`, and says how many there were in total.

### app_install
`sim*`, `path*` (a `.app` built for the simulator). Returns `bundle_id` and `suggested_features`: services its entitlements need. Pass those to `services_require`.

### app_launch
`sim*`, `bundle_id*`, `args` (array), `env` (object), `relaunch` (boolean), `reason`. Returns `pid`, `log_focus`, `readiness` and `settled`. As with `app_build_run`, only `ready` confirms foreground. `already: true` means `args`/`env` were not applied; use `relaunch: true` for a deliberate restart.

### app_terminate
`sim*`, `bundle_id*`. Succeeds if it is not running (`already: true`).

### app_list
`sim*`, `include_system` (boolean). Returns `apps` and whether each is running.

## Screen

### ui_describe
Reads the accessibility tree of the frontmost app.

| Argument | Meaning |
|---|---|
| `sim*` | |
| `filter` | `interactable` (default) or `all` |
| `match`, `match_key` | Only elements whose `label` (default), `id` or `value` contains `match` |
| `max_elements` | Default 150 |
| `deep` | Slower, deeper read: needed for web content and container rows |

Returns `app` (`label`, `pid`), `screen` (`width`, `height` in points, `scale`), `elements`, `modal`, `truncated`. Each element has `type`, `frame` `[x, y, width, height]`, and when present `id`, `label`, `value`, `selected: true`, `overlay: true` (a system banner, listed first), `cut: true` (text over 240 characters).

### ui_wait
`sim*`, one of `id` / `label` / `value`, `timeout_ms` (default 5000, at most 28000).
- With a selector: returns `found` and `waited_ms`; when not found, also `seen` (labels on screen). Not finding is a result, not an error.
- With no selector: waits until the screen is quiet; returns `quiet`, `settled`, `waited_ms`.

### ui_tap
`sim*`, one of `id` / `label` / `value`, or `x` and `y`; `hold_ms` for a long press; `timeout_ms` to wait for the element (default 3000); `reason`. Returns `tapped` (`by`, `type`, `id`, `label`, `frame`) and `settled`.

### ui_type
`sim*`, `text`, `into` (`{id}`, `{label}`, `{value}` or `{x, y}`: the field to tap first), `key` (`return`, `delete`, `tab`, `escape`: pressed after the text), `reason`. Returns `typed`, `method` (`keys` or `paste`), `settled`, and with `into` by id, label or value: `field` (what it holds now) and `altered: true` when iOS changed the text.

### ui_swipe
`sim*`, `from*` `[x, y]`, `to*` `[x, y]`, `duration_ms` (default 300), `reason`. `from` must be on screen; an off-screen `to` is clamped and returned as `ended_at`. Returns `swiped`, `settled`. Swiping up (larger y to smaller y) scrolls down.

### ui_button
`sim*`, `button*` (`home`, `lock`, `volume_up`, `volume_down`, `action`), `reason`.

### ui_screenshot
`sim*`, `format` (`jpeg` default, `png`), `max_width` in pixels (default 402), `reason`. Returns an image with `width`, `height` in pixels and `scale`: image pixels per screen point. Divide image coordinates by `scale` to get points.

## Logs

### logs_query

| Argument | Meaning |
|---|---|
| `sim*` | |
| `cursor` | `log_cursor` from `sim_up`, or `next_cursor` from the last call |
| `since_ms` | Instead of a cursor: lines from the last N milliseconds |
| `process` | Array of process names. Default: apps launched through SimRex. `[]` means every process |
| `level` | Minimum: `debug`, `info`, `default` (default), `error`, `fault` |
| `contains`, `subsystem` | Text and subsystem filters |
| `limit` | Default 100, at most 500 |
| `max_bytes` | Size of the whole result (default 16000, at most 48000) |

Returns `lines` (each with `t`, `lvl`, `proc`, `pid`, `sub`, `cat`, `msg`), `next_cursor`, `more`, `processes` (the filter used), `dropped` (lines that left the buffer before you read them), `reset` (true when the cursor was from an earlier boot), `stream.lost_lines`.

### logs_crashes
`sim*`, `process`, `since` (ISO 8601), or `name` to read one report; `max_bytes` (default 16000). Lists `crashes`; reading one returns its body with `cut: true` when shortened.

### logs_export
`sim*`, `level`, `since_ms`. Writes buffered lines to a file and returns its `path`.

## Services

Feature ids: `push`, `storekit`, `app-store`, `universal-links`, `spotlight`, `files-recents`, `siri`, `icloud`, `keychain-sync`, `contacts`, `calendar`, `reminders`, `mail`, `photos`, `health`, `homekit`, `imessage`, `widgets`, `wallet`, `maps`, `weather`, `news`, `game-center`, `find-my`, `mdm`, `app-clips`, `screen-time`.

Category ids: `widgets`, `siri`, `search`, `icloud`, `store`, `pim`, `web`, `family`, `health`, `photos`, `apps`, `messaging`, `connectivity`, `telemetry`, `mdm`, `other`. Prefix with `feature:` or `category:` when an id is both.

### services_status
`sim*`, `detail` (`categories` default, `features`, `daemons`). Returns `profile`, `profile_edited`, `disabled`, `managed`, and `rows` with `id`, `name`, `state` (`on`, `off`, `partial`), `downside`.

### services_require
`sim*`, `features*`, `persist` (save to the simulator's profile), `reason`. Starts what the features need, now, and checks them. Returns `ok` and per feature `ok`, `started`, `failed`, `needs_reboot`.

### services_enable / services_disable
`sim*`, `features` and/or `labels` (launchd labels), `persist`, `reason`. Returns what `changed`; `disable` reports daemons that stay on because another enabled category shares them.

### services_doctor
`sim*`, `features` (default: all). Changes nothing. Returns `ok` and per feature `ok`, `disabled`, and the `categories` to switch on.

## Device

### device_set
`sim*` and any of:

| Field | Value |
|---|---|
| `appearance` | `light` or `dark` |
| `text_size` | `extra-small` … `extra-extra-extra-large`, `accessibility-medium` … `accessibility-extra-extra-extra-large` |
| `orientation` | `portrait`, `landscape_left`, `landscape_right`, `portrait_upside_down` |
| `location` | `{"lat": 37.33, "lon": -122.01}` |
| `status_bar` | `{"time": "9:41", "battery_level": 100}` or `{"clear": true}` |
| `permissions` | `[{"bundle_id": "…", "service": "photos", "action": "grant"}]`; action is `grant`, `revoke` or `reset`; service is a simctl privacy service (`photos`, `camera`, `location`, `contacts`, `all`, …) |

Only the fields passed are changed. Returns `applied`.

### device_push
`sim*`, `bundle_id*`, `payload*` (an APNs payload with an `aps` object). Needs the `push` feature. Returns `sent` and `verify`: how to confirm it arrived. Notification permission cannot be granted through `device_set`; the app must ask and the alert must be answered.

### device_open_url
`sim*`, `url*`: a web page, a universal link or a custom scheme.

## Pane

### pane_open
`sim*`, `split` (`right` default, `down`), `focus` (default false). Opens a Rex pane showing the simulator beside the caller's pane, or returns the existing one (`reused: true`). Fails with `not_in_rex` outside Rex.

### pane_close
`sim*`. Closes that pane; the simulator keeps running.
