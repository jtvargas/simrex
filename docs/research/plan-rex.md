# plan-rex: what SimRex needs from Rex 1.0.1

Observed 2026-12-10 on this Mac: CLI and server `rex 1.0.1` (commit fd6318a, API revision 31, server started by Rex.app), Mac app `Rex 1.0.0 (2275)`. Experiments ran in a private session `simrex-spike` that no app displayed. The "appendix" letters below refer to verbatim output and reference programs that are not published. Anything not observed is marked `[INFERENCE]`.

## Decisions

1. **Identity comes from `REX_BLOCK` only.** A pane gets `REX_BLOCK`, `REX_SERVER`, `REX_BIN_DIR`, `OSC7577_TOKEN`, `TERM_PROGRAM=rex`; there is no `REX_SESSION` (appendix A). Resolve the session and window from the block at start and again after every `session_view_changed` that no longer contains the block (a tab can move to another session and the block keeps its ID). Call Rex as `"$REX_BIN_DIR/rex"`, never bare `rex`.
2. **Track layout over one control WebSocket per pane; keep the `rex events` subprocess as the fallback.** The server documents its own protocol at `GET /llms.txt` on the Unix socket in `REX_SERVER`. Measured over a persistent connection: `session_view_changed` arrives 0.13 ms after the change, `session.view` takes 0.43 ms; each `rex` CLI call costs 10 to 40 ms. A hand-written Swift client was tested (appendix O). `NWProtocolWebSocket` on a Unix endpoint does not work.
3. **Rectangle and "tab showing" come from `session.view`; two things do not.** The view gives the pane's rect as a fraction of the window's pane area, the active window, zoom and floating layers. It does not say which session Rex.app is showing, nor where the app window is on screen. Those come from the window server (duorex compares the Rex window title's suffix with the session label). Block `owner` is not a visibility signal: blocks in hidden tabs keep their owner.
4. **Pane terminal setup:** alternate screen, pointer in pixels (1003 + 1006 + 1016), focus events (1004), bracketed paste (2004), in-band size reports (2048), Kitty keyboard flags, synchronized output (2026). All were accepted by the server's emulator, and pixel pointer, focus, paste, resize and keys were delivered to a test program.
5. **Status: OSC 7501 with the states `idle`, `working`, `blocked`, `done`, `error`.** There is no `failed` state; an unknown state makes Rex ignore the whole report. Send `app=simrex` and `msg` in every report because a report replaces its record.
6. **Resume: OSC 7577 reporting `[<absolute simrex path>, "attach", <id>]`, plus a trust rule that `simrex.lua` sets.** The record was accepted from a binary named `simrex` (`untrusted_reason: "no_rule"` until the rule is loaded). `<id>` must fit `rex.match.name` (no spaces), so attach by slug or UDID, never by display name. `attach` must be safe to run again: boot if shut down, exit cleanly if the simulator is gone.
7. **Agent opens the pane with `rex split --focus=false` and finds an existing pane by label `simrex:<id>`,** backed by the sim host's own registry of `{block_id, pid}` because a person can rename a pane. The pane sets its own label at start so panes started by hand are found too.
8. **Install: one Lua file plus one line in `init.lua`.** `~/.config/rex/` does not exist on this Mac (`rex config check` prints `exists: no`). Keep `simrex.lua` inside SimRex home and load it with `dofile`, so the only thing outside SimRex home is that one line. Never restart the server; `rex config reload` is enough.
9. **Kitty graphics: supported and forwarded; keep the docked window as the local display and add Kitty as the remote/fallback rung.** Evidence in Measured. The server-side path sustains 30 fps at the simulator's native size. What the app draws was not seen by anyone, and one frame at native size is about 1.6 MB on the wire, too much for a phone on a tailnet at 30 fps.
10. **Block plugins: do not build on them.** The flags exist and the running server was started without `--block-dir`. Nothing describes the plugin's side of the protocol.

## Exact interfaces

### Who am I (pane or agent side)
```sh
"$REX_BIN_DIR/rex" block inspect "$REX_BLOCK" --json   # .session_id  .block.window_id  .block.label  .block.placement ("placed"|"detached"); exit 1 if stale
"$REX_BIN_DIR/rex" whoami --json                        # .session_id .window_id .block_id .endpoint .rex_version .api_revision
```
Every `-s` accepts a full block ID as the session: `rex api call -s "$REX_BLOCK" session.view`. Over the WebSocket, before attaching: `target.resolve {"kinds":["block"],"queries":["<REX_BLOCK>"],"context":{"block_id":"<REX_BLOCK>"}}` returns `{"results":[{"query":"…","status":"resolved","target":{"kind":"block","session_id":"session:…","window_id":"window:…","block_id":"block:…","label":"simrex:OTHER","where":"window 1"}}]}`.

### Layout: `rex api call -s <session> session.view`
```json
{"revision":5,"session_id":"session:…","label":"simrex-spike","active_window_id":"window:…f2f",
 "windows":[{"window_id":"window:…f2f","label":"Window 93989f2f","focused_block_id":"block:…a23",
   "tiled_zoomed_block_id":"block:…859","zoomed_block_id":"block:…859",
   "layers":[{"layer_id":"layer:…","kind":"tiled","bounds":[0,0,1,1],
     "layout":{"rect":[0,0,1,1],"split":{"split_id":"split:…","direction":"horizontal","ratio":0.65,
       "before":{"rect":[0,0,0.65,1],"block_id":"block:…a23"},
       "after":{"rect":[0.65,0,0.35,1],"split":{"split_id":"split:…","direction":"vertical","ratio":0.7,
         "before":{"rect":[0.65,0,0.35,0.7],"block_id":"block:…859"},
         "after":{"rect":[0.65,0.7,0.35,0.30000000000000004],"block_id":"block:…f29"}}}}},
     "blocks":[{"block_id":"block:…a23","label":"shell","creator_name":"com.superlogical.terminal","flavor":"com.superlogical.terminal.shell","host_id":"f00b…","owner":"client:…"}]}]}]}
```
`rect` and `bounds` are `[x, y, w, h]` fractions of the window's pane area. The two zoom keys are absent when nothing is zoomed; zoom never changes a `rect`. Layers are listed back to front; `kind` is `tiled` or `floating`; a layer may have `"state":"minimized"`. Algorithm (same as duorex `RexHost.placement`):
- `rect` = leaf rect of my block inside its layer, mapped through the layer `bounds`; if `zoomed_block_id` or `tiled_zoomed_block_id` is my block, `rect` = layer bounds.
- `shown` = my window is `active_window_id`, and no other block is zoomed, and no later layer's `bounds` intersects `rect` (skip minimized layers), and the app is showing my session `[window server, not Rex]`.
- Pane size in pixels: `TIOCGWINSZ` `ws_xpixel`/`ws_ypixel`, or the mode 2048 report. Screen origin is not available from Rex.

### Events: `rex events -s <session> --json` (one JSON object per line; the WebSocket sends the same objects inside `{"type":"event","seq":N,"payload":…}`)
```json
{"type":"session_event","payload":{"session_id":"session:…","event":{"type":"session_view_changed","payload":{"revision":6}}}}
{"type":"session_event","payload":{"session_id":"session:…","event":{"type":"active_window_changed","payload":{"window_id":"window:…"}}}}
{"type":"session_event","payload":{"session_id":"session:…","event":{"type":"window_created","payload":{"window_id":"window:…","label":"Second"}}}}
{"type":"session_event","payload":{"session_id":"session:…","event":{"type":"window_closed","payload":{"window_id":"window:…"}}}}
{"type":"session_event","payload":{"session_id":"session:…","event":{"type":"block_created","payload":{"block_id":"block:…"}}}}
{"type":"session_event","payload":{"session_id":"session:…","event":{"type":"block_closed","payload":{"block_id":"block:…"}}}}
{"type":"session_event","payload":{"session_id":"session:…","event":{"type":"block_owner_changed","payload":{"block_id":"block:…","owner":"client:…","reason":"create"}}}}
{"type":"session_event","payload":{"session_id":"session:…","event":{"type":"block_event","payload":{"block_id":"block:…","creator_name":"com.superlogical.terminal","name":"size_changed","payload":{"columns":100,"rows":30,"cell_width_px":9,"cell_height_px":18,"owner":"client:…","principal":{"kind":"peer","transport":"unix","display":"uid 501","uid":501,"gid":20,"pid":4625}}}}}}
{"type":"session_destroyed","payload":{"session_id":"session:…"}}
```
What each action produced: split → `block_created`, `block_owner_changed`, `session_view_changed`; close pane → `session_view_changed`, `block_closed`; zoom on or off → `session_view_changed` only; switch tab → `active_window_changed` then `session_view_changed`; move a border (`session.resize_pane`) → `session_view_changed` only; relabel → `session_view_changed`. Rule: on any `session_view_changed` with a revision above the one held, read `session.view` again. The pane's own pixel size change arrives in-band (below), not as a session event for the program.

`session.resize_pane` request: `{"session_id":"session:…","direction":"horizontal","before_block_id":"block:…","after_block_id":"block:…","ratio":0.5}` → `{"revision":6}`. `ratio` is the share of the `before` side. `rex block call -s S -b B size` → `{"columns":237,"rows":63,"cell_width_px":10,"cell_height_px":20,"owner":"client:…","desired":[{"client_id":"client:…","columns":237,"rows":63,"updated_at":"…"}]}` (a displayed pane; a never-displayed one reports `80, 24, 8, 16, owner null`).

### Control WebSocket (preferred transport)
Connect an `AF_UNIX` stream socket to the percent-decoded path of `REX_SERVER`, `GET /api/control HTTP/1.1` with `Sec-WebSocket-Protocol: rex.control.v1`, then text frames:
```json
{"type":"hello","api_revision":31,"client":{"kind":"other","platform":"macos","name":"simrex","version":"0.1.0"}}
{"type":"welcome","protocol":"rex.control.v1","limits":{"max_message_bytes":1048576},"client":{"id":"client:…","reconnect_token":"…"},"api_revision":31,"api_server_revision":31}
{"type":"request","id":"1","method":"session.attach","payload":{"session_id":"session:…"}}
{"type":"response","id":"1","seq":0,"payload":{"client_id":"client:…","view":{ …same object as session.view… }}}
{"type":"event","seq":2,"payload":{"type":"session_event","payload":{"session_id":"session:…","event":{"type":"session_view_changed","payload":{"revision":105}}}}}
```
Hello within 5 s and under 512 bytes. A session method before `session.attach` fails with `{"code":"conflict","message":"stream is not attached to session …","status":409}`. Block methods: method `com.superlogical.terminal.size`, payload `{"session_id","block_id","args":{}}`. The server pings every 120 s; answer with pong. Full text: `curl -s --unix-socket "$HOME/Library/Application Support/rex/server.sock" http://rex/llms.txt` (6,241 lines), JSON schemas at `/api/help`.

### Terminal setup and what comes back
```
enter: ESC[?1049h ESC[?25l ESC[?1003h ESC[?1006h ESC[?1016h ESC[?1004h ESC[?2004h ESC[?2048h ESC[>1u
leave: ESC[<u ESC[?2048l ESC[?2004l ESC[?1004l ESC[?1016l ESC[?1006l ESC[?1003l ESC[?25h ESC[?1049l
frame: ESC[?2026h … ESC[?2026l
```
| Input | Bytes the program reads |
| --- | --- |
| press / drag / release, left button, pixel (143,77) → (150,80) | `ESC[<0;143;77M` `ESC[<32;150;80M` `ESC[<0;150;80m` |
| motion with no button at pixel (161,99); wheel down there | `ESC[<35;161;99M`; `ESC[<65;161;99M` |
| focus in / out | `ESC[I` / `ESC[O` |
| paste | `ESC[200~pasted ESC[201~` |
| size report (on enabling 2048, then on each resize, with `SIGWINCH`) | `ESC[48;40;100;800;1000t` = rows; cols; height px; width px |
| ctrl+a, shift+enter, escape with Kitty keyboard flags 1 | `ESC[97;5u` `ESC[13;2u` `ESC[27u` |

Queries and replies: Kitty graphics `ESC_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA ESC\ ESC[c` → `ESC_Gi=31;OK ESC\ ESC[?62;22c`. DA1 `ESC[?62;22c` has no `4`, so no sixel. `ESC[14t` → `ESC[4;384;640t` (height; width). `ESC[16t` → `ESC[6;16;8t`. `TIOCGWINSZ` → `rows 24 cols 80 xpixel 640 ypixel 384`. DECRQM `ESC[?N$p` → `ESC[?N;2$y` (known, reset) for 1000, 1002, 1003, 1004, 1006, 1016, 1049, 2004, 2026, 2031, 2048, and `;1$y` after setting. `ESC[?u` → `ESC[?0u`. `ESC[>0q` → `ESC P>|rex 1.0.1 ESC\`. `ESC]7501;? ESC\` → `ESC]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth ESC\`. OSC 10 and 11 colour queries got no reply in the undisplayed session.

### OSC 7501 status (bytes; `ESC` = 0x1B, terminator `ESC \`; `msg` and `title` are base64 of one line of UTF-8)
```
idle     ESC]7501;state=idle:app=simrex:msg=aVBob25lIDE4IFBybyByZWFkeQ== ESC\                                  # iPhone 18 Pro ready
working  ESC]7501;state=working:app=simrex:progress=40:msg=Qm9vdGluZyBpUGhvbmUgMTggUHJv ESC\                   # Booting iPhone 18 Pro, 40 %
blocked  ESC]7501;state=blocked:kind=permission:app=simrex:msg=RXJhc2UgYWxsIGRhdGEgb24gaVBob25lIDE4IFBybz8= ESC\  # Erase all data on iPhone 18 Pro?
done     ESC]7501;state=done:app=simrex:msg=RGVsZXRlZCwgMCBsZWZ0b3ZlcnM= ESC\                                  # Deleted, 0 leftovers
error    ESC]7501;state=error:app=simrex:msg=Qm9vdCBmYWlsZWQ6IGxhdW5jaGRfc2ltIGV4aXRlZA== ESC\                 # Boot failed: launchd_sim exited
child    ESC]7501;state=working:app=simrex:id=services/storekit:title=U3RvcmVLaXQ=:progress=10:msg=U3RhcnRpbmcgNyBkYWVtb25z ESC\
clear    ESC]7501;state=clear:id=services/storekit ESC\      all records: ESC]7501;state=clear ESC\
```
Shell: `printf '\033]7501;state=working:app=simrex:progress=40:msg=%s\033\\' "$(printf '%s' 'Booting iPhone 18 Pro' | base64 | tr -d '\n')"`. Keys: `state` (required), `id` (segments `[A-Za-z0-9_.+-]{1,32}` joined by `/`), `kind` = `permission|question|auth` (blocked only), `progress` 0 to 100 (working or blocked only; absent = indeterminate), `app`, `title`, `msg` (≤ 2048 bytes decoded, no control characters). Whole sequence ≤ 4096 bytes. Rex reports it back as `program_status` → `{"records":[{"state":"working","progress":40,"app":"simrex","effective_app":"simrex","msg":"Booting iPhone 18 Pro","updated_at":"…","owner":{"pid":17446,"name":"simrex"}}]}` and as block events `program_status_changed {id, record, reason:"report"}` / `program_status_removed {ids, reason:"clear"}`. SimRex mapping: boot, install, service change → `working`; ready → `idle`; needs a keypress or approval → `blocked`; delete finished or agent task finished → `done`; boot or host failure → `error`.

### OSC 7577 resume
```
body = "pid=<pid>:time=<unix seconds>:argv=<b64(arg0)>,<b64(arg1)>,…"          (optional ":cwd=<b64(abs dir)>")
mac  = lowercase hex of SHA-256( body + ":" + $OSC7577_TOKEN )
send   ESC]7577;<body>:mac=<mac> ESC\
clear  ESC]7577;pid=<pid>:time=<now>:clear=1:mac=<mac of that body> ESC\
```
Worked example with token `dummy-token-replace-me`, argv `/Users/me/.local/bin/simrex`, `attach`, `demo-18pro`:
```
ESC]7577;pid=4242:time=1796947200:argv=L1VzZXJzL21lLy5sb2NhbC9iaW4vc2ltcmV4,YXR0YWNo,ZGVtby0xOHBybw==:mac=0bcf90893aa2d1234e5ca8b4f296a2e361b24bcb8054fee61c79eeee93a3126e ESC\
ESC]7577;pid=4242:time=1796947260:clear=1:mac=ed2d6a5c451b2894fffe28506e769534aff6c59261308d3aef8cab2935bbb79b ESC\
```
Swift (tested, appendix N): `SHA256.hash(data: Data((body + ":" + token).utf8)).map { String(format: "%02x", $0) }.joined()`. Rules for SimRex: read the token once, then `unsetenv("OSC7577_TOKEN")` before starting any child; `time` must be within 60 s of now, so build a new report each time; report again when the attached simulator changes; send `clear` when the person quits the pane or the simulator is deleted; do not send `clear` on SIGHUP or SIGTERM. Check: `rex block call -b "$REX_BLOCK" program_resume_records` → `{"records":[{"owner":{"pid":17446,"name":"simrex"},"program":"simrex","cwd":"/private/tmp/simrex-spike-rex","reported_at":"2026-12-10T23:52:52Z","chosen":true,"untrusted_reason":"no_rule","command":["/tmp/simrex-spike-rex/bin/simrex","attach","demo"]}]}`; with the rule loaded the record should show `"trusted":true,"rule":"simrex"` `[INFERENCE: the rule passed rex config check; it was never loaded into the live server]`.

### Agent opens a pane beside its own, focus untouched
```sh
"$REX_BIN_DIR/rex" split -s "$REX_BLOCK" -b "$REX_BLOCK" --split=right --ratio 38 --focus=false \
  --label "simrex:$ID" -c "$PWD" --json -- /abs/path/simrex attach "$ID"
# {"anchor_id":"block:…","block_ids":["block:…"],"split_ids":["split:…"],"revision":71}
```
`--ratio` is the new pane's percentage. The command runs through the login shell's environment and the shell is replaced by it (`process` showed `simrex` as the foreground with no ancestors). Before splitting, look for an open pane:
```sh
"$REX_BIN_DIR/rex" block ls -s "$REX_BLOCK" --json | jq -r --arg l "simrex:$ID" '.blocks[] | select(.label==$l and .placement=="placed") | .block_id'
# {"blocks":[{"block_id":"block:…","label":"simrex:demo3","creator_name":"com.superlogical.terminal","flavor":"com.superlogical.terminal.shell","host_id":"f00b…","placement":"placed","window_id":"window:…"}]}
```
The pane labels itself at start: `rex api call -s "$REX_BLOCK" session.set_block_label '{"block_id":"'"$REX_BLOCK"'","label":"simrex:'"$ID"'"}'` → `{"revision":17}`. `pane_open` should return `{block_id, reused, hidden}` where `hidden` is true when the agent's pane is zoomed (the new pane then sits behind it) or the window is not the active one. Close with `rex block close -s "$REX_BLOCK" <block>`.

### Install story
`simrex rex install` (1) writes `<SimRex home>/rex/simrex.lua` with `@SIMREX_BIN@` replaced by its own absolute path, (2) shows the line below and adds it to `~/.config/rex/init.lua` only after a yes, creating the folder and file when missing, (3) runs `rex config check`, and on exit 0 `rex config reload`, (4) records both paths in the ledger. `simrex rex uninstall` removes the line and the file and reloads. Draft check without touching anything: `rex config check /path/to/draft/init.lua`; try an action without loading it: `rex do -s <session> -b <block> /path/to/init.lua --action simrex_open sim=<id>`.
```lua
-- ~/.config/rex/init.lua
dofile(os.getenv("HOME") .. "/.simrex/rex/simrex.lua").setup()   -- or: setup{ keys = false }, setup{ keys = { open = "alt+cmd+s" }, ratio = 0.6 }
```
(`require("simrex")` works instead when the file is copied to `~/.config/rex/simrex.lua`, as duorex does.) CLI commands this file calls, to be provided by the CLI slice: `simrex list --rex` (prints a JSON array of pick items `{"id","title","subtitle","detail","icon"}`), `simrex attach [<id>]`, `simrex pane services --toggle --block <block_id>`.
```lua
-- SimRex actions for Rex. Written by `simrex rex install`; do not edit, it is replaced on update.
local M = {}
M.bin = "@SIMREX_BIN@"   -- absolute path: actions run inside the Rex server, not in your shell
local SHELL, TERMINAL, LABEL = "com.superlogical.terminal.shell", "com.superlogical.terminal", "simrex:"
local DEFAULT_KEYS = {
  open     = "ctrl+p>s",        -- pick a simulator and open it beside this pane
  beside   = "ctrl+p>b",        -- open this project's default simulator, no picker
  services = "ctrl+p>v",        -- toggle the services view of the SimRex pane
  literal  = "ctrl+p>ctrl+p",   -- ctrl+p now starts a sequence, so this sends a real one
}
local function fail(message) error(message, 0) end
local function simrex(args, timeout)            -- runs the simrex CLI, returns its stdout
  local argv = { M.bin }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  local r, err = rex.exec(argv, { timeout = timeout or 10 })
  if r == nil then fail("simrex: " .. tostring(err)) end
  if not r.ok then fail((r.stderr ~= "" and r.stderr) or ("simrex exited " .. tostring(r.code))) end
  return r.stdout
end
local function blocks()
  local r, err = rex.session.list_blocks{}
  if r == nil then fail(err) end
  return r.blocks or {}
end
local function pane_for(name)                    -- the placed SimRex pane showing `name`, or nil
  for _, b in ipairs(blocks()) do
    if b.label == LABEL .. name and b.placement == "placed" then return b end
  end
end
local function nearest_pane(ctx)                 -- this pane if it is SimRex, else one in this window, else any
  local here, first, same_window
  local all = blocks()
  for _, b in ipairs(all) do
    if b.block_id == ctx.block_id then here = b end
  end
  for _, b in ipairs(all) do
    if b.placement == "placed" and type(b.label) == "string" and b.label:sub(1, #LABEL) == LABEL then
      if here and b.block_id == here.block_id then return b end
      if here and b.window_id == here.window_id then same_window = same_window or b end
      first = first or b
    end
  end
  return same_window or first
end
local function cwd_of(ctx)                       -- where the program in this pane is, so SimRex finds the project
  if not ctx.block_id then return nil end
  local p = rex.block.call(TERMINAL, "process", {})
  local proc = p and (p.foreground or p.child)
  return proc and proc.cwd or nil
end
local function open(ctx, name, opts)             -- name nil = the project's default simulator
  local focus = opts.focus
  if focus == nil then focus = (ctx.origin == "key" or ctx.origin == "palette") end
  if name then
    local existing = pane_for(name)
    if existing then
      if focus then rex.session.focus_block{ block_id = existing.block_id } end
      return { block_id = existing.block_id, reused = true }
    end
  end
  local command = { M.bin, "attach" }
  if name then command[#command + 1] = name end
  local r, err = rex.session.new_split{
    anchor_id = ctx.block_id, direction = "horizontal", side = "after",
    ratio     = opts.ratio or M.ratio,           -- the share kept by the pane you are in
    focus     = focus,
    layout    = rex.layout.block{
      flavor = SHELL, label = LABEL .. (name or "default"),
      options = { command = command, cwd = cwd_of(ctx) },
    },
  }
  if r == nil then fail(err) end
  return { block_id = r.block_ids[1], reused = false }
end
function M.setup(opts)
  opts = opts or {}
  M.ratio = opts.ratio or 0.62
  rex.action{
    name = "simrex_open", title = "SimRex: Open Simulator…", category = "SimRex",
    description = "Pick a simulator and open it in a pane beside this one.",
    keywords = "ios iphone simulator device boot",
    args = { sim = "string?", focus = "boolean?", ratio = "number?" },
    run = function(ctx, args)
      local name = args.sim
      if name == nil then
        local items = rex.json.decode(simrex({ "list", "--rex" }))
        if type(items) ~= "table" then fail("simrex list --rex did not print a JSON array") end
        local why, detail
        name, why, detail = rex.ui.pick{
          title = "Open simulator", placeholder = "Filter simulators, or type a new name",
          confirm = "Open", items = items, allow_other = true,
        }
        if name == nil then
          if why == "cancelled" then return end
          fail("simrex_open: " .. tostring(why) .. " " .. (detail or ""))
        end
        if type(name) == "table" then name = name.text end   -- typed text: a new simulator
      end
      return open(ctx, name, args)
    end,
  }
  rex.action{
    name = "simrex_beside", title = "SimRex: Open Beside This Pane", category = "SimRex",
    description = "Open this project's default simulator beside the pane you are in.",
    keywords = "ios iphone simulator split",
    args = { focus = "boolean?", ratio = "number?" },
    run = function(ctx, args) return open(ctx, nil, args) end,
  }
  rex.action{
    name = "simrex_services", title = "SimRex: Toggle Services View", category = "SimRex",
    description = "Show or hide the Apple services list in the SimRex pane.",
    keywords = "launchd daemons push icloud siri slim",
    args = { block = "string?" },
    run = function(ctx, args)
      local id = args.block
      if id == nil then
        local pane = nearest_pane(ctx)
        if pane == nil then fail("No SimRex pane is open in this session.") end
        id = pane.block_id
      end
      simrex({ "pane", "services", "--toggle", "--block", id }, 5)
      return { block_id = id }
    end,
  }
  -- Lets Rex run a pane's reported `simrex attach <id>` again after a restart (OSC 7577).
  rex.set("resume.trust.simrex", { command = { { "simrex", M.bin }, "attach", rex.match.name } })
  local keys = opts.keys
  if keys == false then return M end
  keys = keys or {}
  local function bind(which, action, args)
    local key = keys[which]
    if key == nil then key = DEFAULT_KEYS[which] end
    if key then rex.bind(key, action, args) end
  end
  bind("open", "simrex_open")
  bind("beside", "simrex_beside")
  bind("services", "simrex_services")
  bind("literal", "pane.send_key", { key = "ctrl+p" })
  return M
end
return M
```
From a shell or an agent: `rex do simrex_open sim=<id>`, `rex do simrex_beside`, `rex do simrex_services`. With `sim` given, no prompt is shown.

### Kitty graphics, exact forms that worked
```
direct, zlib RGB:  ESC_Ga=T,f=24,s=<w>,v=<h>,o=z,i=<id>,c=<cols>,r=<rows>,q=2,m=1;<≤4096 base64 chars> ESC\   then  ESC_Gm=1;… ESC\ …  ESC_Gm=0;… ESC\
shared memory:     ESC_Ga=T,f=24,s=<w>,v=<h>,t=s,i=<id>,c=<cols>,r=<rows>,q=2;<base64("/shmname")> ESC\      (name needs the leading "/"; Rex unlinks it)
temp file:         ESC_Ga=T,f=24,s=<w>,v=<h>,t=t,i=<id>,q=2;<base64(path)> ESC\    (path in $TMPDIR containing "tty-graphics-protocol"; Rex deletes it)
PNG file:          ESC_Ga=T,f=100,t=f,i=<id>,q=2;<base64(path)> ESC\               (t=f accepts PNG only: "EBADF: a file transmission must be a PNG (f=100)")
```
Reply when `q=0`: `ESC_Gi=<id>;OK ESC\`. Re-sending with the same `i` replaces the image, which is how a frame stream works. Human check, to run in a visible Rex pane (expect a magenta rectangle 320 by 200 pixels): `python3 -c "import base64,zlib,sys;sys.stdout.write('\x1b_Ga=T,f=24,s=320,v=200,o=z,q=2;'+base64.b64encode(zlib.compress(bytes([255,0,255])*64000)).decode()+'\x1b\\\\\n')"`. Run in an undisplayed pane, this command moved the cursor down 13 rows (200 px at 16 px per row), so the emulator placed the image; only the drawing is unseen.

### Block plugins: everything found
`rex server run --help`: `--block-dir DIR  discover executable block plugins in DIR (repeatable)` and `--block-plugin-reload  reload block plugins after source changes`. `rex block types --json` lists four creators: `com.superlogical.terminal`, `.fs`, `.tunnel`, `.onboarding`. Neither the public docs (14,771 lines) nor the server's `/llms.txt` mention plugins. The server binary has a package `internal/blockplugin` and log strings (appendix R) that suggest: Rex starts each executable found in the folder, the plugin announces itself ("block plugin ready", "advertised something this Rex cannot use"), Rex connects back with its own API client and lists the plugin's creators, and a saved block whose plugin fails to load is kept unstarted `[INFERENCE from strings; no message format was found]`.

## Measured

| What | Result | How |
| --- | --- | --- |
| `rex` CLI call | 0.01 to 0.04 s | `/usr/bin/time -p rex api call -s S session.view`; `rex split … --json`; `rex run --wait -- /usr/bin/true` |
| Control WebSocket, persistent | response 0.21 ms, `session_view_changed` 0.13 ms, `session.view` 0.43 ms (p50, 30 runs, 7.4 KB view) | a 30-line timing loop over the `Control` class of `rexws.py` (appendix P); Swift client (appendix O): attach to event 0.7 ms |
| Kitty query | `OK`, DA1 `?62;22c` | probe in a pane (appendix H) |
| Kitty media | direct PNG, raw RGB, zlib RGB, temp file, PNG file, shm with `/name`: `OK`; raw file via `t=f`: refused; shm without `/`: `EINVAL` | appendix J |
| Forwarded to clients | yes: direct bytes arrive unchanged on the `rex.data.terminal.v1` stream; file, temp file and shm arrive rewritten as `t=d` (raw data zlib-compressed by Rex); late joiners get images in the snapshot | `rexws.py` reading the block's data stream while a Python emitter drew in the pane (appendix L; the emitter was not kept) |
| 30 fps, paced, program → emulator → stream client | all frames arrived; gap p50 33 to 34 ms, p95 38 to 43 ms at 414×900, 828×1800 and 1206×2622 | appendix K, L |
| Unpaced ceiling at the stream client | 828×1800: 221 fps direct zlib, 297 fps shm. 1206×2622: 140 fps shm | same |
| Bytes per frame on the wire | 828×1800: 0.74 MB. 1206×2622: 1.58 MB (synthetic frames, 12 % noise rows; 47 MB/s at 30 fps) | same |
| Program-side cost | shm: about 70 bytes written per frame plus one copy of the frame. zlib level 1 in Python: 15 ms (828×1800), 29 ms (1206×2622) | appendix K |
| Rex.app can draw Kitty images | not seen. The app binary contains `KittyGraphicsAdapter`, `KittyImageProcessingProbe`, `supportsKittyGraphics`, `kittyImageStorageLimit` | `strings /Applications/Rex.app/Contents/MacOS/Rex` |
| `rex capture`, `format` | never contain images (`--format=vt` output had no `ESC_G`) | `rex capture -s S -b B --format=vt` |
| OSC 7501 | all five states, `kind`, `progress`, child record, both clears recorded as sent; `done` survived process exit, `working` was dropped | Swift binary + `osc.sh`, read with `program_status` |
| OSC 7577 | record accepted from Swift and from `sh`; spec test vectors reproduced with `shasum -a 256`; `clear` emptied the list with reason `clear` | `program_resume_records`, events |
| `simrex.lua` | the file as printed above, loaded through the `dofile` line: `rex config check` reports 4 bindings, 3 actions, rule `simrex: <one of simrex, …/simrex> attach <name>`; with `keys = { open = "alt+cmd+s", beside = false }` 3 bindings. Ran with `rex do FILE --action`: `simrex_open sim=…` created a pane and left focus where it was, a second call returned `"reused":true`, `simrex_beside` and `simrex_services` ran | private sessions |

**Verdict on Kitty graphics.** Supported by the terminal: yes (server emulator, libghostty). Forwarded by the server: yes, observed byte for byte, including conversion of local media into portable ones. Usable for a 30 fps screen: yes up to the client's socket; the last step, Rex.app or Rex for iOS decoding and drawing 30 images a second, was not observed and needs a person to look. Not verified at all: any remote client.

**Cleanup.** The three private sessions (`simrex-spike`, `simrex-spike2`, `simrex-spike3`) were ended with `rex kill <session id>`; `rex ls --json` then listed only the sessions that existed before. The `rex events` reader was stopped; `pgrep -fl` showed none of my processes. A final sweep found 0 POSIX shm segments of mine (60 left by one failed run had been unlinked earlier); `$TMPDIR` held no `tty-graphics-protocol` file. No simulator and no device set were created, so there was nothing to remove under `/private/var/tmp` or `~/Library/Logs/CoreSimulator`. `~/.config/rex` (still absent) and Rex settings were not touched; no client action was performed (only `rex -C <client> actions`). `/tmp/simrex-spike-rex` was removed last; `ls -d` reports it missing.

## Gotchas

- The state is `error`, not `failed`. `kind` and `progress` are ignored outside `blocked` / `working`.
- `rex events -s` is noisy: each `rex` CLI call that names the session adds `client_connected` and `client_disconnected`. Filter by event type; do not refresh on every line.
- On this server `block_created` and `block_closed` carry only `block_id`; the public docs list `label`, `flavor`, `reason`.
- `session.resize_pane` with the ratio it already has returned the same revision and sent no event, although its notes say it always raises the revision.
- Zoom does not change rects, and `rex zoom BLOCK` also focuses the block. A pane split off a zoomed pane with `--focus=false` stays hidden behind it.
- `rex zoom` has no `--json`. `rex resize` and `rex block new` are not implemented in 1.0.1; use `session.resize_pane` and `session.new_block`.
- `rex window close` returned `request timed out after 10s` while the window did close. Check state before retrying anything that timed out.
- `rex block inspect <block>` without `-s` fails with `block target … not found` for a block of another session when the caller has its own `REX_BLOCK`.
- A never-displayed terminal is 80×24 with 8×16 px cells and no owner; pixel sizes are real only after an app has shown the pane. Handle a `0` or changing cell size.
- A pointer event that carries only a cell is reported at the cell centre in pixel mode (`ESC[<0;28;40M` for cell 3,2). duorex notes that Rex keeps reporting a clamped position after the pointer leaves the pane.
- `rex.ui.pick` and `rex.ui.input` work only directly inside an action's `run`; not in a bound function, not under `pcall`, not via `rex.invoke`. Every connected Rex app shows the prompt, the first answer wins. At most 2,000 items; icons are a fixed list.
- `rex.on` and `rex.wait` exist only in scripts run with `rex do`, not in `init.lua`. An action has 30 seconds, not counting time a prompt is open.
- `rex.exec` in an action runs in the server's environment. Here that PATH did include `~/.local/bin` and `/opt/homebrew/bin`, but use the absolute path.
- Binding `ctrl+p>…` makes `ctrl+p` a prefix: it no longer reaches shells or agents by itself, hence the `ctrl+p>ctrl+p` binding. A shortcut set inside the app beats `init.lua`.
- `rex config reload` works only on the server's machine, and a Lua syntax error keeps the previous config. With an `init.lua` that stops on an error, Rex trusts no resume rule.
- Resume: the saved command is plain text on disk; never put secrets in `argv`. A wrapper script cannot be trusted by a rule, the reporting process must be `simrex` itself. A resumed program gets a new terminal's environment; a rule may add `env = { SIMREX_HOME = "keep" }` (accepted by `rex config check`, not in the public docs).
- Kitty `t=f` takes PNG only, shm names need the leading slash, and Rex removes temp files and shm segments after reading them.
- The Mac app here is 1.0.0 while the server is 1.0.1; clients and servers of different versions are normal, so feature-detect.

## Open

- **Does Rex.app draw Kitty images, and at what rate?** Needs eyes on a visible pane (command above), then a paced run. I was not allowed to switch the app to my session, and nothing in the API reports what a client drew.
- **Kitty to a remote client (Rex for iOS, another Mac).** The phone was attached but its connection was `lost`; not tested. Bandwidth is the likely limit.
- **Which session the app shows, and focus-out when a tab is hidden.** Not in the server API. Whether Rex.app sends `ESC[O` when the pane's tab or session is hidden was not observable without a displayed pane.
- **`trusted: true` after loading the rule, and an actual restore after a server restart.** Would need a config reload and a server restart on the user's live server.
- **`rex.ui.pick` end to end.** Not run, because it would have opened a prompt in the user's app. Written from the docs; the rest of the action was run with `sim=` given.
- **Block plugin protocol.** Only flags, symbol names and log strings exist. Ask the Rex team; testing would need a second server with its own `--state-dir`, `--listen` and `--block-dir`, which this task excluded.
- **Kitty animation frames (`a=f`) for partial updates and image storage limits** were not tested.
