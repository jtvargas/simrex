# Recipes

Each recipe is a sequence of tool calls as JSON arguments. `S` stands for the `sim` handle from `sim_up`. Replace bundle ids, schemes and labels with the app's own; read them from `ui_describe`, never guess.

## Contents

- [Build, run and confirm the first screen](#build-run-and-confirm-the-first-screen)
- [Fill a form and submit](#fill-a-form-and-submit)
- [Scroll to an element](#scroll-to-an-element)
- [Answer a permission alert](#answer-a-permission-alert)
- [Send a push notification](#send-a-push-notification)
- [Open a deep link or universal link](#open-a-deep-link-or-universal-link)
- [Read a web page](#read-a-web-page)
- [Check dark mode and large text](#check-dark-mode-and-large-text)
- [Investigate a crash](#investigate-a-crash)
- [Watch logs around one action](#watch-logs-around-one-action)
- [Start from a saved state](#start-from-a-saved-state)
- [Launch with arguments or environment](#launch-with-arguments-or-environment)

## Build, run and confirm the first screen

```
sim_up        {"name": "myapp"}
pane_open     {"sim": S}
app_build_run {"sim": S, "scheme": "MyApp", "directory": "/path/to/project", "reason": "build and launch"}
ui_wait       {"sim": S, "label": "Welcome", "timeout_ms": 10000}
ui_describe   {"sim": S}
```

`found: true` plus the expected elements in the tree is the confirmation. If `app_build_run` returns errors, fix the first one and call it again; the simulator stays up between builds.

## Fill a form and submit

```
ui_describe {"sim": S}
ui_type     {"sim": S, "text": "test@example.com", "into": {"id": "login.email"}, "reason": "enter email"}
ui_type     {"sim": S, "text": "hunter2", "into": {"id": "login.password"}, "key": "return", "reason": "enter password"}
ui_wait     {"sim": S, "label": "Home", "timeout_ms": 10000}
```

After each `ui_type`, compare `field.value` with what you sent. `altered: true` means iOS capitalised or corrected it; if the exact text matters, say so in your report instead of assuming it was entered as sent.

## Scroll to an element

```
ui_describe {"sim": S, "match": "Privacy"}
ui_swipe    {"sim": S, "from": [200, 650], "to": [200, 250], "reason": "scroll down"}
ui_describe {"sim": S, "match": "Privacy"}
```

Repeat the swipe and the read until the element appears or two reads in a row return the same elements (the end of the list). Then `ui_tap` it.

## Answer a permission alert

```
ui_describe {"sim": S}
```

When `modal` is set, the alert's buttons are in `elements`. Tap by the exact label:

```
ui_tap {"sim": S, "label": "Allow While Using App", "reason": "allow location"}
```

`Allow` alone is often ambiguous (`Allow Once`, `Don’t Allow`); the `ambiguous` error lists the full labels. To set a permission without the alert, where iOS supports it:

```
device_set {"sim": S, "permissions": [{"bundle_id": "com.me.myapp", "service": "photos", "action": "grant"}]}
```

## Send a push notification

```
services_require {"sim": S, "features": ["push"], "reason": "test push"}
```

The app must have asked for notification permission and been allowed: trigger its prompt and answer it as above. Then:

```
device_push {"sim": S, "bundle_id": "com.me.myapp", "payload": {"aps": {"alert": {"title": "Order shipped", "body": "Arrives Friday"}, "sound": "default"}}}
ui_wait     {"sim": S, "label": "Order shipped", "timeout_ms": 5000}
ui_describe {"sim": S}
```

The banner is the first element, with `overlay: true`. Tap its label to open the app from it. `push_not_allowed` means the permission step did not happen.

To prove push works before your own app can receive one, send it to Settings, which is allowed to notify: `"bundle_id": "com.apple.Preferences"`. The banner's label then starts with `SETTINGS`.

## Open a deep link or universal link

```
services_require {"sim": S, "features": ["universal-links"]}     (universal links only)
device_open_url  {"sim": S, "url": "myapp://orders/42"}
ui_wait          {"sim": S, "label": "Order 42", "timeout_ms": 8000}
```

If an alert appears first, `modal` is set in `ui_describe`: tap its confirming button, then wait again.

## Read a web page

```
device_open_url {"sim": S, "url": "https://example.com"}
ui_wait         {"sim": S}
ui_describe     {"sim": S, "deep": true, "filter": "all"}
```

A plain `ui_describe` shows only Safari's own controls. The deep read lists the page: the page title is the label of the web content element, text is `StaticText`, links are `Link`. Many unlabeled containers come with it; use `match` to narrow (`{"deep": true, "filter": "all", "match": "Learn"}`). A plain web page needs no `services_require`.

## Check dark mode and large text

```
device_set    {"sim": S, "appearance": "dark", "text_size": "accessibility-large"}
ui_wait       {"sim": S}
ui_screenshot {"sim": S, "max_width": 804, "reason": "dark mode, large text"}
ui_describe   {"sim": S}
```

The tree shows whether labels are still present; the screenshot shows clipping and contrast. Put the settings back when done (`{"appearance": "light", "text_size": "large"}`), unless the simulator is about to be deleted.

## Investigate a crash

```
logs_query   {"sim": S, "cursor": <cursor from before the action>, "level": "error"}
logs_crashes {"sim": S}
logs_crashes {"sim": S, "name": "<file name from the list>"}
```

Report the exception type, the crashing thread's top frames from the report, and the last error lines before it. `cut: true` means the report was shortened; raise `max_bytes` only if the part you need is missing.

## Watch logs around one action

```
sim_status {"sim": S}                                  → keep log_cursor as C
ui_tap     {"sim": S, "id": "checkout.pay", "reason": "pay"}
ui_wait    {"sim": S}
logs_query {"sim": S, "cursor": C, "contains": "payment"}
```

While `more` is true, call again with the new `next_cursor`. The default is the launched app's own lines; add `"process": []` for every process, or name one (`"process": ["apsd"]`).

## Start from a saved state

For a signed-in account or seeded data that should survive between runs, use a kept simulator:

```
sim_up {"name": "myapp-signed-in", "policy": "keep"}
```

Set it up once, then `sim_down {"sim": S}` shuts it down with its data. Later runs call the same `sim_up` and continue from there. To return to a known state after a test changed it, the command line has snapshots (they shut the simulator down first):

```sh
simrex snapshot myapp-signed-in clean
simrex restore  myapp-signed-in clean
```

## Launch with arguments or environment

```
app_launch {"sim": S, "bundle_id": "com.me.myapp", "args": ["-UITests", "1"], "env": {"API_BASE": "http://localhost:8080"}, "relaunch": true}
```

Without `relaunch`, an app that is already running is brought forward and the result says `already: true` with a `note` that the arguments were not applied.
