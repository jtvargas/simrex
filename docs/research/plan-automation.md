# SimRex plan — slice `automation` (UI via accessibility, logs, crashes, MCP)

Observed 2026-12-10 on this Mac (M5 Pro, macOS 27.2.1, Xcode 27.2 / Swift 6.4.2, iOS 27.2, iPhone 18 Pro, `idb-cli` + `idb-companion` **1.7.8** from Homebrew, Python 3.14.10). Target app: Settings (`com.apple.Preferences`). Everything not marked `[INFERENCE]` was run or read from source. The § numbers below refer to verbatim output that is not published.

## Decisions

**D1. Primary automation engine = direct gRPC from the Swift sim host to `idb_companion` over its Unix socket. Fallback = the python `idb` CLI, one subprocess per call, against the same socket.**
- Evidence, latency (same companion, same screen): describe-all 17–43 ms gRPC vs 233–263 ms CLI; coordinate tap 87–94 ms vs 325–353 ms; tap by id 138 ms vs 374–497 ms; screenshot 27–38 ms vs 319–574 ms. The CLI floor is Python start-up: `import idb.cli.main` 181 ms, `idb --help` 198 ms.
- Evidence, feasibility: a 60-line Swift client built with grpc-swift-2 against `proto/idb.proto` connected (4 ms), read the tree, tapped, took a screenshot and streamed logs on the first try. Stubs came from the `GRPCProtobufGenerator` SwiftPM plugin; no `protoc` install needed.
- Why not CLI as primary: the host is already a long-lived process per simulator, so a persistent channel is free; streaming RPCs (`log`, `accessibility_quiescence`) become cancellable async sequences instead of child processes; errors arrive as gRPC status + message instead of stderr text; runtime dependency shrinks to one binary (`idb_companion`).
- Why keep the CLI as fallback: zero extra code beyond `Process` + JSON parse, it speaks the same socket, and it survives a proto/stub mismatch after a `brew upgrade` (the proto grew 1782 → 1941 lines between v1.7.8 and main).
- Cost accepted: 22 SwiftPM pins, clean build 1 m 44 s, binary 38.4 MB (16.8 MB stripped). Mitigation in D3.

**D2. `simctl` is not a UI fallback (it has no accessibility or touch). It is the primary for app and device verbs.** `simctl launch` 107–176 ms vs `idb launch` 319–1000 ms, and `idb launch` injects `DYLD_INSERT_LIBRARIES=…/libShimulator-iOS.dylib` plus `COMPANION`, `IDB_AUDIO_INJECTION`, `IDB_AUDIO_CAPTURE` into the app (§14) and creates `/tmp/idb-shimulator-<uid>/`. An app launched by `simctl` is still fully drivable by idb (tap, wait, quiet verified).

**D3. Vendor generated stubs, pinned to the companion's tag.** Generate `idb.pb.swift` + `idb.grpc.swift` once from `https://raw.githubusercontent.com/facebook/idb/v1.7.8/proto/idb.proto` (clients only, internal access), commit them, and drop the plugin from the manifest. `[INFERENCE]` this removes the vendored-`protoc` build from the 1 m 44 s; not measured separately. Feature-detect with `connect` → `CompanionInfo` rather than by version string.

**D4. One companion per running simulator, owned by the host, started with the line in "Exact interfaces". No idb registry, no `/tmp/idb`.** `--terminate-offline 1` makes it exit when the simulator shuts down (observed ≈100 ms after `simctl shutdown` returned; socket removed).

**D5. Read the tree with `format: COMPLETE, filter: FILTER_INTERACTABLE`, default backend; act on markers with `backend: AXBRIDGE`.** COMPLETE has clean keys (`identifier`, `label`, `value`, `type`, `frame`, `enabled`, `children`) and an envelope with `screen`, `modal`, `truncated` (§4). Default backend: 12–16 elements, 5–7 KB, 17–30 ms. AXBRIDGE: 44 elements / 17 KB interactable on the General page, 164 / 65 KB unfiltered on the Settings root; needed for web content and containers.

**D6. Every UI action waits for the element, then waits for quiet.** Racing animations fail: `tap General` followed at once by `tap BackButton` failed 3 of 3 times; with a `wait` in between it passed 2 of 3 (the third failed because the previous pop animation swallowed the tap). So `ui_tap` = wait(marker, timeout) → tap → wait until QUIET (bounded). Quiet comes from **one long-lived `accessibility_quiescence` stream per host**, not one RPC per call: each quiescence RPC spawns a guest bridge and leaves a 0-byte lock file outside SimRex home (G3).

**D7. Text entry: ASCII through HID key events, anything else through the accessibility `set_value` action.** `idb ui text "café ñ 日本"` fails (`No keycode found for é`); `set-value` on the field put `café ñ 日本` in the search field and the app reacted (`No Results for “café ñ 日本”`). `simctl pbcopy` + Cmd+A/Cmd+V via HID keys did not change the field.

**D8. Logs: one `log stream --style ndjson` per simulator feeding a size-capped ring of slimmed records; cursors are client-held strings; `log show` is the backfill and the fallback.** Raw lines average 1.4–2.8 KB; the seven fields an agent needs average 204 B. A watchdog is required: for ≈70 s five consecutive live streams delivered only the header while `log show` later returned 2170 matching events for the same window (G6).

**D9. Crashes: read `~/Library/Logs/DiagnosticReports/*.ips` directly and attribute by `"coalitionName" : "com.apple.CoreSimulator.SimDevice.<UDID>"`.** `idb crash list` returns every crash report on the Mac (432 here: 185 with parent `launchd_sim`, 211 with parent `Exited process`, the rest from host tools); its only simulator key is the parent pid. All 20 reports produced by my two simulators carried the coalition name with the UDID. The same grep is what the delete sweep needs: these files are a footprint class outside the device folder.

**D10. MCP server: hand-rolled newline-delimited JSON-RPC 2.0 over stdio, dual-era (2026-07-28 stateless + 2025-11-25 `initialize`), no SDK.** The official Swift SDK's latest tag 0.12.1 (2026-05-07) speaks only ≤ 2025-11-25 (`Version.supported`; it answers `server/discover` with `-32601`), is pre-1.0 with a breaking 1.0.0 in review (PR #372, 36 stacked PRs, open), and has open stdio fixes (#266 "stdio frame interleaving under backpressure", #270 "early request cancellation race"). A tools-only server needs seven methods (below), about 300 lines of Foundation. The SDK did work in a spike (29 s build, 5.2 MB, 7 pins) and its replies are a wire-format oracle for tests. Revisit when 1.0.0 ships.

**D11. The MCP server stays stateless.** State lives in the host; handles (`sim`, log `cursor`) are ordinary tool arguments, which is also the 2026-07-28 spec's guidance ("Stateful Tools"). Claude Code stops stdio servers with SIGINT, SIGTERM 100 ms later, SIGKILL 400 ms after that, so the MCP process must never own a simulator.

**D12. `--reason` is carried by SimRex, not idb.** The CLI only logs it client-side and adds it to telemetry metadata (`cli/__init__.py:119-129`); nothing appeared in the companion's debug log. The host records `reason` per call for the pane status line.

Rejected: linking `FBSimulatorControl`/`FBSimulatorAX` in-process (SwiftPM package `facebook/homebrew-fb`, from 1.7.0). It removes the companion, but its README states the gRPC interface is "the project's compatibility boundary" and the framework APIs "change more freely".

## Exact interfaces

### Companion launch (host does this after the simulator is booted)
```
IDB_COMPANION_TMPDIR=<home>/run/<UDID>/tmp \
/opt/homebrew/bin/idb_companion --udid <UDID> --device-set-path <home>/devices --only simulator \
  --grpc-domain-sock <home>/run/<UDID>/idb.sock --log-file-path <home>/logs/<UDID>/companion.log \
  --log-level info --terminate-offline 1        # stdout → pipe, stderr → /dev/null
```
- Ready signal: exactly one stdout line `{"grpc_path":"\/…\/idb.sock"}` (socket appeared ≈150 ms after spawn). Read one line with a timeout, as idb's own `CompanionSpawner` does.
- The log is written to `--log-file-path` **and** mirrored to stderr. Default level is `debug`: 690 KB in 6 minutes vs 7 KB for 6 commands at `info`.
- Do not pass `--idle-shutdown-time`; the host owns the lifetime. `--only simulator` skips the device (MobileDevice) set.
- Stop: SIGTERM → exit in 54 ms, socket and `IDB/<uuid>` temp dir removed.
- Socket path must be ≤ 103 bytes (`sun_path[104]`) and contain no `:` (see next block).

### CLI fallback targeting (no registry, no `/tmp/idb`)
```
idb --companion <home>/run/<UDID>/idb.sock <command> …      # or: IDB_COMPANION=<sock> idb <command> …
```
`_parse_address` (`idb/cli/__init__.py:51`): `value.rsplit(":", 1)`; one part → `DomainSocketAddress(path=value)`, two → TCP host:port. With `--companion` set the client calls `GrpcClient.build` directly. Never run without it, and never run `idb connect|disconnect|list-targets|kill|boot|…`: those construct `ClientManager`, whose `__init__` does `os.makedirs("/tmp/idb")` (`grpc/management.py:108`) and spawns/records companions under `/tmp/idb/{state,logs,<udid>_companion.sock}`.

### Swift gRPC client (what built and ran)
```swift
// Package.swift: platforms [.macOS(.v15)], tools 6.0
.package(url: "https://github.com/grpc/grpc-swift-2.git", exact: "2.4.3"),
.package(url: "https://github.com/grpc/grpc-swift-nio-transport.git", exact: "2.9.2"),
.package(url: "https://github.com/grpc/grpc-swift-protobuf.git", exact: "2.4.1"),
// target deps: GRPCCore, GRPCNIOTransportHTTP2Posix, GRPCProtobuf; swiftSettings [.swiftLanguageMode(.v5)]
// one-time codegen: plugins: [.plugin(name: "GRPCProtobufGenerator", package: "grpc-swift-protobuf")]
//   + Sources/<target>/idb.proto + grpc-swift-proto-generator-config.json:
//   { "generate": { "clients": true, "servers": false, "messages": true } }
try await withGRPCClient(transport: .http2NIOPosix(target: .unixDomainSocket(path: sock),
                                                   transportSecurity: .plaintext)) { client in
  let svc = Idb_CompanionService.Client(wrapping: client)
  var r = Idb_AccessibilityInfoRequest(); r.format = .complete; r.filter = .interactable
  let json = try await svc.accessibility_info(r).json            // methods keep snake_case
  try await svc.log(logRequest) { resp in for try await m in resp.messages { feed(m.output) } }
  _ = try await svc.hid(request: StreamingClientRequest { w in try await w.write(down); try await w.write(up) })
}
```
These are idb's own pins (`Package.swift` on main; also swift-protobuf 1.38.1). Generated output: `idb.pb.swift` 728 KB / 18,714 lines, `idb.grpc.swift` 353 KB / 7,053 lines. For a long-lived host use `GRPCClient(transport:)` + `Task { try await client.runConnections() }` as idb's `REPL/CLI/ReplConnection.swift` does.

RPCs SimRex needs (service `idb.CompanionService`, 59 RPCs total):

| RPC | Request essentials | Notes (observed) |
|---|---|---|
| `connect(ConnectRequest) → ConnectResponse` | empty | `companion{udid, supported_compressions, …}`; 1.7.8 does not set `hid_text` |
| `describe(TargetDescriptionRequest)` | empty | name, state, `screen_dimensions{width:1206,height:2622,density:3,width_points:402,height_points:874}`; 1.8 ms |
| `accessibility_info(AccessibilityInfoRequest) → {json}` | `format` LEGACY=0/NESTED=1/COMPLETE=2; `filter` FILTER_INTERACTABLE=1; `backend` AX=1/AXBRIDGE=2; `match`+`match_key`; `marker`; `point`; `keys[]` | `json` is a string to parse |
| `accessibility_action(AccessibilityActionRequest)` | `marker` or `point`; `match_key` LABEL=0/UNIQUE_ID=1/VALUE=2; **`backend = AXBRIDGE`**; one of `tap{}`, `wait{timeout, poll_interval}`, `set_value{value}`, `scroll{direction}`, `drag{…}` | `wait` needs both `timeout` and `poll_interval > 0`, else `INVALID_ARGUMENT`. Response `wait_result` FOUND=1/TIMED_OUT=2 + `wait.diagnostics.unmatched_values` |
| `accessibility_quiescence(AccessibilityQuiescenceRequest) → stream` | empty = follow frontmost app | events `{pid, state{state: BUSY=1/SETTLING=2/QUIET=3, busy_signals}}`, `touches_completed`, `target_changed`, `target_exited` |
| `hid(stream HIDEvent) → HIDResponse` | `press{action{touch{point}|button{button}|key{keycode}}, direction DOWN=0/UP=1}`, `swipe{start,end,delta,duration}`, `delay{duration}` | buttons APPLE_PAY=0 HOME=1 LOCK=2 SIDE_BUTTON=3 SIRI=4 … VOLUME_UP=6 VOLUME_DOWN=7. `HIDEvent.text` exists only on main, not in v1.7.8 |
| `screenshot(ScreenshotRequest)` | `format` PNG=0/JPEG=1; `compression_quality`; `fit{max_width,max_height}`; `unit` PIXELS=0/POINTS=1; `crop` | returns `image_data`, `image_format`, `destination{width,height}`, `screen_scale` |
| `log(LogRequest) → stream LogResponse{bytes output}` | `arguments[]` = args after `log stream`; `source` TARGET=0 | chunks are arbitrary byte slices, not lines |
| `list_apps(ListAppsRequest)` | `suppress_process_state` | 164–221 ms |
| `crash_list(CrashLogQuery{since,before,bundle_id,name})`, `crash_show(CrashShowRequest{name})` | | host-wide list; see D9 |
| `set_orientation`, `open_url`, `set_location`, `terminate`, `launch` | | available; SimRex uses `simctl` for the last four (D2) |

Errors: missing element → `Status.INTERNAL`, message `The axbridge backend found no element whose AXUniqueId contains "NoSuch"` (55–62 ms). With `backend` unset the same tap on an existing id fails with `The accessibility backend found no element…`.

Text → key events: copy `KEY_MAP` from `idb/common/hid.py:155` (US layout, HID usage codes; `a`=4, Return=40) and send `press DOWN/UP` pairs.

### Accessibility JSON (verbatim, trimmed; full samples in data §2–§6)
LEGACY flat element (16 on Settings root, 6755 bytes, ≈420 B each):
```json
{"type":"Button","pid":4117,"help":null,"enabled":true,"role":"AXButton","subrole":null,"AXFrame":"{{16, 380.33333333333337}, {370, 52}}","AXValue":null,"custom_actions":[],"title":null,"AXLabel":"General","frame":{"height":52,"y":380.33333333333337,"x":16,"width":370},"content_required":false,"traits":["Button","StaticText","Scrollable"],"AXUniqueId":"com.apple.settings.general","role_description":"button"}
```
COMPLETE envelope + element (what the host parses):
```json
{"automation":null,"backend":"ax","coverage":null,"elements":[{"children":[{"children":[],"content_required":false,"custom_actions":[],"enabled":true,"frame":{"height":44,"width":44,"x":16,"y":62},"help":null,"identifier":"BackButton","label":"Settings", …}], …}],
 "frames":{"framed":12,"total":12,"zero_frame":0},"interaction":null,"modal":null,
 "narrowing":{"filter":"interactable","ignore_case":null,"match":null,"match_key":null,"matched":12,"walked":12},"profile":null,
 "screen":{"coordinate_space":"screen","display":{"rotation":0,"scale":3,"unique_id":"3DBFAA45-…"},"height":874,"width":402},
 "target":{"kind":"frontmost","match_key":null,"pid":null,"value":null,"x":null,"y":null},"truncated":false}
```
`ui_describe` output element (host flattens depth-first, drops null/empty keys, rounds frames to integers, `enabled` only when false): `{"type":"Button","id":"com.apple.settings.general","label":"General","frame":[16,380,370,52]}`. Frames are points, top-left origin, the same space taps use.

### Log pipeline
Stream arguments (primary: `LogRequest.arguments`; fallback: `xcrun simctl --set <set> spawn <UDID> log stream …`; either way the companion/simctl runs `<RuntimeRoot>/usr/bin/log stream …` as a child of the simulator's `launchd_sim`):
```
--style ndjson --level debug --predicate 'eventType == logEvent AND (process IN {<focus executables>} OR messageType == error OR messageType == fault OR (messageType == default AND NOT process IN {"backboardd","runningboardd","SpringBoard"}))'
```
(This exact predicate form was accepted and filtered correctly; ≈52 events/s on an idle-ish simulator.) `<focus executables>` = `CFBundleExecutable` of apps launched through `app_launch`/`app_build_run`; changing it restarts the stream.

Framing: split the byte stream on `\n`; ignore lines not starting with `{` (first line is `Filtering the log data using "…"`, then an empty line); the last record on a clean stop is `{"count":7837,"finished":1}`. `--style json` is one pretty-printed array for the whole stream; do not use it.

One raw record (1390 bytes, data §13) has keys `timestamp` (`"2026-12-10 18:44:05.928037-0500"`), `messageType` (`Debug|Info|Default|Error|Fault`), `eventType`, `processImagePath`, `processID`, `threadID`, `subsystem`, `category`, `eventMessage`, `formatString`, `senderImagePath`, `machTimestamp`, `traceID`, `backtrace`, … Slim record kept in the ring:
```json
{"seq":4813,"t":"2026-12-10T18:44:05.928-05:00","lvl":"default","proc":"Preferences","pid":5458,"sub":"com.apple.xpc","cat":"connection","msg":"[0x106955b80] invalidated because the current process cancelled the connection by calling xpc_connection_cancel()"}
```
`proc` = basename of `processImagePath`; `msg` cut at 2,000 bytes with `"cut":true`.

Ring and cursors (`logs_query`):
- Ring per simulator, capped by bytes (default 32 MB of slim records ≈ 150k events at 204 B), oldest evicted. Host keeps `first_seq`, `next_seq`, and `epoch` (8 hex chars drawn at host start).
- Cursor = opaque string `"<epoch>.<seq>"`: "everything up to and including `seq` has been seen". The server holds no per-client state, so any number of agents can read one simulator.
- Query: scan records with `seq > cursor.seq` in order, apply filters, stop at `limit` lines or `max_bytes`. `next_cursor` = last record **scanned** (not last returned) when the scan reached the head, else last returned; `more` = scan stopped early; `dropped` = `max(0, first_seq − cursor.seq − 1)`. Unknown epoch → start from `first_seq` and set `reset: true`. No cursor → the newest `limit` matching lines (tail) with `next_cursor` at the head.
- `level` is a minimum: debug < info < default < error < fault.
- Watchdog `[INFERENCE: design, not built]`: if no record arrived for 10 s, run `log show --style ndjson --start "<last timestamp>" --predicate <same>` (0.8–1.1 s); if it returns records, the stream is stale: restart it and insert the backfill, de-duplicated on (`machTimestamp`, `pid`, `threadID`).
- App `print()` output is not in the unified log. `[INFERENCE]` capture it with `simctl launch --stdout=/tmp/simrex-<bundle>.out --stderr=…`; the path is resolved inside the device data root (observed: `--stdout=/tmp/x/app.stdout` created `<set>/<UDID>/data/tmp/x/app.stdout`), so the file is deleted with the device.

### Crash reports
`~/Library/Logs/DiagnosticReports/<proc>-YYYY-MM-DD-HHMMSS[.NNN].ips`: line 1 is a JSON header (`{"app_name":…,"timestamp":"2026-12-07 11:51:12.00 -0500","bug_type":"309","incident_id":…,"name":…}`), the rest is a JSON body with `procName`, `pid`, `parentProc` (`launchd_sim`), `parentPid`, `coalitionName` (`com.apple.CoreSimulator.SimDevice.<UDID>`), `exception`. idb list row: `{"name": "…ips", "bundle_id": …, "process_name": …, "parent_process_name": "launchd_sim", "process_identifier": 4971, "parent_process_identifier": 3039, "timestamp": 1796946175}`. `launchd_sim` pid: `ps` shows `launchd_sim <realpath of set>/<UDID>/data/var/run/launchd_bootstrap.plist`.

### MCP wire (stdio; one JSON object per line, no embedded newlines, stdout carries nothing else)
Era per request: `params._meta["io.modelcontextprotocol/protocolVersion"]` present → modern (2026-07-28), else legacy.

| Method | Era | Reply |
|---|---|---|
| `initialize` | legacy | `{"protocolVersion": <requested if in 2025-11-25, 2025-06-18, 2025-03-26, 2024-11-05, else "2025-11-25">, "capabilities":{"tools":{"listChanged":false}}, "serverInfo":{"name":"simrex","version":V}, "instructions":…}` |
| `notifications/initialized` | legacy | none |
| `ping` | legacy (removed in 2026-07-28) | `{}` |
| `server/discover` | modern, MUST | `{"resultType":"complete","supportedVersions":["2026-07-28","2025-11-25"],"capabilities":{"tools":{}},"_meta":{"io.modelcontextprotocol/serverInfo":{"name":"simrex","version":V}},"instructions":…,"ttlMs":3600000,"cacheScope":"public"}` |
| `tools/list` | both | `{"resultType":"complete","tools":[{name,title,description,inputSchema,outputSchema?,annotations?}],"ttlMs":300000,"cacheScope":"public"}`; deterministic order |
| `tools/call` `{name, arguments}` | both | `{"resultType":"complete","content":[{"type":"text","text":<JSON>}],"structuredContent":<same object>,"isError":false}`; images as `{"type":"image","data":<base64>,"mimeType":"image/jpeg"}` |
| `notifications/cancelled` `{requestId}` | both | none; stop that call and send nothing further for it |

- Modern request with an unsupported version → error `-32022`, `"data":{"supported":["2026-07-28","2025-11-25"],"requested":…}`. Unknown method → `-32601`. Unknown notification → ignore. Echo `id` (string or integer) unchanged.
- Tool failures are results, not JSON-RPC errors: `"isError":true`, `structuredContent` `{"error":{"code":"element_not_found","message":…,"retryable":true,"hint":…}}`.
- `resultType`, `ttlMs`, `cacheScope` are required in 2026-07-28; `[INFERENCE]` legacy clients ignore them, so always send them.
- Run each `tools/call` in its own task; one writer serialises whole lines and loops on partial writes. Exit on stdin EOF and on SIGINT/SIGTERM.
- Reference replies from the SDK spike (legacy): `{"id":1,"jsonrpc":"2.0","result":{"capabilities":{"tools":{"listChanged":false}},"protocolVersion":"2025-11-25","serverInfo":{"name":"simrex","version":"0.0.1"}}}`, ping `{"id":2,"jsonrpc":"2.0","result":{}}`.
- If the SDK is ever adopted: `Server(name:version:capabilities: .init(tools: .init(listChanged: false)))`, `await server.withMethodHandler(ListTools.self) { _ in .init(tools: [Tool(name:description:inputSchema: .object([...]))]) }`, `await server.withMethodHandler(CallTool.self) { params in .init(content: [.text(text:annotations:_meta:)], isError: false) }`, `try await server.start(transport: StdioTransport())`, `await server.waitUntilCompleted()`. Package `https://github.com/modelcontextprotocol/swift-sdk.git` 0.12.1, product `MCP`, swift-tools 6.1 (a 6.0 manifest exists), macOS 13+.

### Registration (`[INFERENCE]`: copied from today's docs; neither `claude` nor `codex` is installed here, so not executed)
```bash
claude mcp add --transport stdio --scope user simrex -- "$(command -v simrex)" mcp
# with a 10-minute tool timeout (sim_up, app_build_run):
claude mcp add-json --scope user simrex '{"command":"/usr/local/bin/simrex","args":["mcp"],"timeout":600000}'
# project-shared: .mcp.json  {"mcpServers":{"simrex":{"command":"simrex","args":["mcp"],"timeout":600000}}}

codex mcp add simrex -- "$(command -v simrex)" mcp
```
```toml
# ~/.codex/config.toml  (defaults: startup_timeout_sec 10, tool_timeout_sec 60)
[mcp_servers.simrex]
command = "simrex"
args = ["mcp"]
tool_timeout_sec = 600
```
Claude Code limits to design for: warning above 10,000 tokens per tool result, default cap 25,000 tokens (`MAX_MCP_OUTPUT_TOKENS`), text over 50,000 characters is diverted to a file.

### MCP tools (29)
Conventions: every `inputSchema` is `{"type":"object","additionalProperties":false,"properties":{…},"required":[…]}`. Shorthand below: `SIM` = `{"type":"string","description":"Simulator handle (UDID) from sim_up or sim_list"}`; `REASON` = `{"type":"string","maxLength":200,"description":"Why this call is made; shown under the screen"}`; `S`/`I`/`N`/`B` = `{"type":"string"|"integer"|"number"|"boolean"}`; `E(a,b)` = `{"type":"string","enum":["a","b"]}`; `?` marks optional (everything else is `required`). Selector `SEL` = `"id":S?` (AXUniqueId), `"label":S?`, `"value":S?`; substring, case-sensitive; exactly one. Outputs are the `structuredContent` object. "RPC" = companion gRPC; CLI fallback in brackets.

| Tool | Input properties | Output | Backend |
|---|---|---|---|
| `sim_list` | none | `{"sims":[{"sim","name","device","os","state":"booted"\|"shutdown","policy","lease":{"agent","expires"}\|null}]}` | host registry + `xcrun simctl --set <set> list devices --json` |
| `sim_up` | `"device":S?` (default "iPhone 18 Pro"), `"os":S?`, `"profile":S?`, `"requires":{"type":"array","items":S}?`, `"policy":E(ephemeral,keep,archive)?`, `"name":S?` | `{"sim","name","device","os","state":"booted","boot_ms","screen":{"width":402,"height":874,"scale":3},"services":{…},"log_cursor"}` | lifecycle slice (clone/create, seed services, `simctl boot`), then start companion + log stream |
| `sim_status` | `"sim":SIM` | `{"state","uptime_s","frontmost":{"label","pid"},"engines":{"automation":"grpc"\|"cli"\|"down","logs":"stream"\|"show"\|"down","display":…},"log":{"cursor","last_event_age_ms"}}` | host state; frontmost from the quiescence stream `pid` + LEGACY root element |
| `sim_down` | `"sim":SIM`, `"policy":E(delete,keep,archive)?` | `{"policy","freed_bytes","leftovers":[]}` | lifecycle slice: shutdown, delete, sweep, audit |
| `app_build_run` | `"sim":SIM`, `"project":S?`, `"workspace":S?`, `"scheme":S`, `"configuration":S?` | `{"bundle_id","pid","app_path","build_ms","errors":[{"file","line","message"}]}` | `xcodebuild -derivedDataPath <home>/builds/…`, then `app_install` + `app_launch` |
| `app_install` | `"sim":SIM`, `"path":S` | `{"bundle_id","suggested_features":[…]}` | `xcrun simctl --set <set> install <UDID> <path>`; entitlements via `codesign -d --entitlements -` (neither run in this slice) |
| `app_launch` | `"sim":SIM`, `"bundle_id":S`, `"args":{"type":"array","items":S}?`, `"env":{"type":"object","additionalProperties":S}?`, `"relaunch":B?`, `REASON?` | `{"pid":5458}` | `simctl launch [--terminate-running-process] <UDID> <bundle> [args]` (env via `SIMCTL_CHILD_*`); stdout `com.apple.Preferences: 5458` |
| `app_terminate` | `"sim":SIM`, `"bundle_id":S` | `{"terminated":true}` | `simctl terminate <UDID> <bundle>` |
| `app_list` | `"sim":SIM`, `"include_system":B?` | `{"apps":[{"bundle_id","name","type":"user"\|"system","running","pid"}]}` | RPC `list_apps` [`idb list-apps --json`, one object per line] |
| `ui_describe` | `"sim":SIM`, `"filter":E(interactable,all)?`, `"match":S?`, `"match_key":E(label,id,value)?`, `"deep":B?`, `"max_elements":I?` (default 150) | `{"app":{"label","pid"},"screen":{"width","height","scale"},"elements":[{"type","id"?,"label"?,"value"?,"frame":[x,y,w,h],"enabled"?}],"truncated":false,"modal":null}` | RPC `accessibility_info{format:COMPLETE, filter, match, match_key, backend: deep?AXBRIDGE:unset}` [`idb ui describe-all --json --format complete --filter interactable`] |
| `ui_wait` | `"sim":SIM`, `SEL?`, `"timeout_ms":I?` (default 5000) | element: `{"found":true,"waited_ms"}` or `{"found":false,"seen":[…≤20 labels]}`; no selector: `{"quiet":true,"waited_ms"}` | RPC `accessibility_action{marker, match_key, backend:AXBRIDGE, wait{timeout, poll_interval:0.1}}`; no selector → host quiescence state [`idb ui wait <m> --match-key AXUniqueId --timeout N --json`; `idb ui quiet N --json`] |
| `ui_tap` | `"sim":SIM`, `SEL?`, `"x":N?`, `"y":N?`, `"timeout_ms":I?` (3000), `"hold_ms":I?`, `REASON?` | `{"tapped":{"by":"id"\|"label"\|"value"\|"point","frame"?:[…]},"settled":"quiet"\|"timeout"}` | marker: wait → RPC `accessibility_action{…, tap{}}`; point: display engine touch, else RPC `hid` press DOWN/UP [`idb ui tap <marker> --match-key …` / `idb ui tap X Y`]; then wait quiet ≤ 1500 ms |
| `ui_type` | `"sim":SIM`, `"text":S?`, `"into":{"type":"object","properties":{SEL,"x":N,"y":N}}?`, `"key":E(return,delete,tab,escape)?`, `REASON?` | `{"typed":4,"method":"keys"\|"set_value"}` | printable US ASCII: RPC `hid` key events from `KEY_MAP` [`idb ui text`]; otherwise RPC `accessibility_action{marker\|point, set_value{value}}` [`idb ui set-value --value V <marker>`], `into` required |
| `ui_swipe` | `"sim":SIM`, `"from":{"type":"array","items":N,"minItems":2,"maxItems":2}`, `"to":`same, `"duration_ms":I?` (300), `REASON?` | `{"swiped":true,"settled":…}` | display engine, else RPC `hid{swipe{start,end,duration}}` [`idb ui swipe X1 Y1 X2 Y2 --duration S`] |
| `ui_button` | `"sim":SIM`, `"button":E(home,lock,side,siri,volume_up,volume_down,apple_pay)`, `REASON?` | `{"pressed":"home"}` | RPC `hid` button DOWN/UP [`idb ui button HOME`] |
| `ui_screenshot` | `"sim":SIM`, `"max_width":I?` (402), `"format":E(jpeg,png)?`, `REASON?` | content `[{"type":"image",…},{"type":"text","text":"{\"width\":402,\"height\":874,\"scale\":3}"}]` | RPC `screenshot{format:JPEG, compression_quality:0.6, fit{max_width}}` (pixels) [`idb screenshot --format jpeg --max-width 402 -`]; last rung `simctl io <UDID> screenshot` (full-size PNG) |
| `logs_query` | `"sim":SIM`, `"cursor":S?`, `"since_ms":I?`, `"level":E(debug,info,default,error,fault)?`, `"process":{"type":"array","items":S}?`, `"subsystem":S?`, `"contains":S?`, `"limit":I?` (100, max 500), `"max_bytes":I?` (16000, max 48000) | `{"lines":[{"seq","t","lvl","proc","pid","sub","cat","msg"}],"next_cursor":"a1b2c3d4.4813","more":false,"dropped":0,"reset":false,"stream":{"alive":true,"last_event_age_ms":120}}` | host ring (above) |
| `logs_crashes` | `"sim":SIM`, `"since":S?` (cursor from `sim_up` or ISO time), `"process":S?`, `"name":S?`, `"max_bytes":I?` (16000) | list: `{"crashes":[{"name","process","pid","time","exception"}]}`; with `name`: adds `"report"` (cut) | scan `~/Library/Logs/DiagnosticReports/*.ips` by coalition name [RPC `crash_list{since}` filtered on `parent_process_identifier`, `crash_show{name}`] |
| `logs_export` | `"sim":SIM`, `"since_ms":I?`, `"level":…?` | `{"path","lines","bytes"}` | ring → ndjson under `<home>/logs/<UDID>/`, recorded in the ledger |
| `services_status` | `"sim":SIM` | `{"profile","features":[{"name","state":"on"\|"off"\|"partial","daemons":[{"label","state","pid"?}]}]}` | services slice (read back from the simulator) |
| `services_require` | `"sim":SIM`, `"features":{"type":"array","items":S}`, `"persist":B?`, `REASON?` | `{"results":{"<feature>":{"ok","started":[…],"failed":[{"label","reason"}],"needs_reboot":[…]}}}` | services slice: `launchctl load -w` + doctor |
| `services_enable` / `services_disable` | `"sim":SIM`, `"features":…?`, `"labels":…?`, `"persist":B?`, `REASON?` | as `services_require` | services slice |
| `services_doctor` | `"sim":SIM`, `"feature":S` | `{"ok","checks":[{"name","ok","detail"}]}` | services slice |
| `device_set` | `"sim":SIM`, `"appearance":E(light,dark)?`, `"text_size":S?`, `"location":{"type":"object","properties":{"lat":N,"lon":N}}?`, `"permissions":{"type":"array","items":{"type":"object","properties":{"bundle_id":S,"service":S,"action":E(grant,revoke,reset)}}}?`, `"status_bar":{"type":"object"}?`, `"orientation":E(portrait,landscape_left,landscape_right,portrait_upside_down)?` | `{"applied":{"appearance":"dark",…}}` (read back where a getter exists; `simctl ui <UDID> appearance` printed `dark`) | ran: `simctl ui <UDID> appearance dark`, `simctl location <UDID> set LAT,LON`, `simctl privacy <UDID> grant <service> <bundle>`, `simctl status_bar <UDID> override --time 9:41 --batteryLevel 100` / `clear`; `[INFERENCE]` text size via `simctl ui <UDID> content_size …` (not checked); orientation: RPC `set_orientation` (not run) |
| `device_push` | `"sim":SIM`, `"bundle_id":S`, `"payload":{"type":"object"}` | `{"sent":true}` | write payload to a temp file, `simctl push <UDID> <bundle> <file>` → `Notification sent to '<bundle>'` |
| `device_open_url` | `"sim":SIM`, `"url":S` | `{"opened":true}` | `simctl openurl <UDID> <url>` |
| `pane_open` | `"sim":SIM`, `"split":E(right,down)?`, `"focus":B?` | `{"pane":"<id>"}` | Rex slice (`rex split`, focus left where it is) |
| `pane_close` | `"sim":SIM` | `{"closed":true}` | Rex slice |

Suggested `annotations`: `readOnlyHint:true` on `sim_list`, `sim_status`, `app_list`, `ui_describe`, `ui_wait`, `ui_screenshot`, `logs_*` except `logs_export`, `services_status`, `services_doctor`; `destructiveHint:true` on `sim_down`.

## Measured

All wall times in ms; "CLI" = `idb --companion <sock> …` (new python process per call); "gRPC-Swift" = the spike binary; "gRPC-py" = grpclib inside one persistent python process (isolates RPC cost).

| Operation | CLI | Direct gRPC | simctl |
|---|---|---|---|
| describe-all (16 el., 6.4–6.7 KB) | first 1036; then 379, 347; steady 244, 258, 263, 233, 255 | Swift 29–43; py 17 (first 72); COMPLETE+interactable py 17–20 | n/a |
| describe-all `--api axbridge` (164 el., 65 KB) | 1114 first, 179 later | | |
| describe-all `--client-type xctest` (167 el., 62 KB) | 785 | | |
| `--format nested` / `complete` | 442 / 279 | | |
| `ui describe <id>` / `describe-point` | 494 / 436 | | |
| `ui wait` hit / miss(2 s) | 320–543 / 2788 | py 28 warm, 920 cold guest / 1024 (1 s timeout) | |
| `ui tap` by label / by id / by point | 709–842 / 280–497 / 325–353 (889 first) | by id py 138; point Swift 87–94 | |
| `ui quiet N` | 682–1692 (4240 first, cold guest) | py SETTLING at 287, QUIET at 542 | |
| `ui text` / `ui key` / `ui set-value` | 259–316 / 300 / 214 | | |
| `ui swipe` (0.3 s) / `ui button HOME` | 712 / 346 | py swipe 0.2 s 367; HOME 82 | |
| screenshot | PNG 574 (3.38 MB); JPEG 319 (474 KB); stdout 417 | Swift JPEG 37–38 (245 KB); py JPEG q0.6 402 px **29 (36 KB)**; JPEG q0.8 603 px 27 (86 KB); PNG 402 px 27 (88 KB) | `io screenshot` 528 (3.4 MB PNG) |
| launch / launch `-f` / terminate | 319–1000 / 172 (already frontmost) to 4006 / 168–337 | | 107–176 / — / 126 |
| list-apps (39) | 437; 180 with `--no-fetch-process-state` | py 164–221 | `listapps` 115 (plist text) |
| crash list (432 rows) / `--since` / show | 1784 / 221 / 171 | | |
| open URL | 261 | | `openurl` 188 |
| connect / describe target | first 1777, then 352 | Swift connect 3.5–4.1; py describe 1.8 | |
| log: first bytes after start | | Swift 179–385 | |
| log stream stop | SIGINT → exit in 56 ms; in-simulator `log` process gone | cancel RPC → companion logs `log failed after …: CancellationError`, `log` gone | SIGINT/SIGTERM to `simctl spawn` → `log` gone |
| `log show --last 1m` / `--start` 10 s ago | | | 1063 (1351 lines) / 780–804 |
| other simctl verbs | | | `ui appearance` 133–153, `pbcopy` 187, `pbpaste` 174, `privacy grant` 148, `location set` 141, `status_bar override` 159, `push` 128, `appinfo` 201 |

Other numbers:
- Python floor: `python -c pass` 11 ms; `import idb.cli.main` 181 ms; `idb --help` 198 ms.
- Log volume: unfiltered stream 2304 lines / 8.0 MB in 5 s idle, 7837 lines / 22.3 MB after 10 s with a home press and a Safari launch; 63% `logEvent`, 37% `activityCreateEvent`; `backboardd` 66% of lines. Raw average 2840 B/line, slim 204 B. `process == "Preferences"`: ≈580–810 lines / 0.9–1.2 MB per relaunch at default level, 2578 lines / 4.1 MB at `--level debug`. The D8 predicate: 313 lines / 499 KB in 6 s.
- Companion: socket ready ≈150 ms after spawn; RSS 65 MB; SIGTERM exit 54 ms; exits ≈100 ms after `simctl shutdown` with `--terminate-offline 1`.
- Simulator: `simctl create` 0.18 s; `boot` returns in 0.31 s; `bootstatus` finished at 16 s (first boot, data migration) and 12 s for the second simulator; `shutdown` 3.1 s; device folder 3.0 GB after 20 min, `/private/var/tmp/com.apple.CoreSimulator.SimDevice.<UDID>` 5.1 MB, `~/Library/Logs/CoreSimulator/<UDID>` 128 KB.
- gRPC build: 22 pins (grpc-swift-2 2.4.3, grpc-swift-nio-transport 2.9.2, grpc-swift-protobuf 2.4.1, swift-protobuf 1.43.0, swift-nio 2.106.0, …); clean release build 1 m 43.7 s wall (8 m 33 s CPU, 2083 steps, includes building `protoc`); incremental 18.7 s; binary 38.4 MB, 16.8 MB stripped; build dir 1.6 GB.
- MCP SDK 0.12.1 spike: 7 pins, release build 28.9 s, binary 5.2 MB; `initialize` answered in 108 ms from process start, `tools/list` 3 ms, `tools/call` 7 ms; exits 0 on stdin EOF.
- Crash reports: 20 `.ips` files written to `~/Library/Logs/DiagnosticReports` by my two stock simulators in 26 minutes (`intelligencetasksd` ×11, `AppIntentsLiveEntityService` ×4, …).
- Commands: every CLI row is `idb <subcommand as named> --json` with `IDB_COMPANION=<sock>`; timing by `perl -MTime::HiRes` around the call.

Cleanup done. Two simulators created (`DB144D48-4D12-4E91-B286-72C26CC82F7C`, `DB2BD5D4-B253-40B9-92A0-27C784525C1B`), both only in `/tmp/simrex-spike-automation/set`; both shut down and deleted with `simctl --set … delete`. Removed: their `/private/var/tmp/com.apple.CoreSimulator.SimDevice.<UDID>` and `~/Library/Logs/CoreSimulator/<UDID>` folders; the 20 `.ips` files whose body names those two UDIDs; 18 lock files and the two empty directories I had caused under `$TMPDIR` (`idb-sfb-v6/`, `IDB/`; birth times match my first companion start and first `ui quiet`); `/tmp/idb-shimulator-501` (created by my `idb launch`); the scratch dir. Checked afterwards: scratch dir absent; 0 entries naming either UDID in `/private/var/tmp`, `~/Library/Logs/CoreSimulator`, `DiagnosticReports`, the default device set and the process list; no `/tmp/idb*`, `~/.idb`; `CoreSimulator.idb_companion.log` still 290 bytes dated Dec 7. Remaining and not removable: 2 lines naming my UDIDs in the shared `~/Library/Logs/CoreSimulator/CoreSimulator.log`. SwiftPM caches were kept inside the scratch dir with `--scratch-path/--cache-path/--config-path/--security-path`.

## Gotchas

- **G1. `/tmp/idb` appears the moment the CLI runs without `--companion`/`IDB_COMPANION`, or with any management command.** It did not appear in any run here.
- **G2. Files the companion writes outside the chosen directory.** (a) `$TMPDIR/IDB/<UUID>/`: redirected by `IDB_COMPANION_TMPDIR`, removed on clean exit (the `IDB/` parent stays). (b) `$(getconf DARWIN_USER_TEMP_DIR)idb-sfb-v6/<UUID>.sock` + `.sock.lock`: **not redirectable** (`IDB_COMPANION_TMPDIR` had no effect); the socket is removed on exit, the 0-byte lock is not. (c) `/tmp/idb-shimulator-<uid>/` (empty; path hard-coded in `libShimulator-iOS.dylib`): created only by `idb launch`, not by `simctl launch`. (d) `~/Library/Logs/CoreSimulator/CoreSimulator.idb_companion.log` pre-exists on this Mac (two "Lost connection to SimLaunchHost" lines from Dec 7) and was not touched; `[INFERENCE]` CoreSimulator writes it per process name on errors, so it cannot be redirected.
- **G3. Lock-file growth.** One persistent guest bridge per companion session (first axbridge use) plus one extra bridge per `accessibility_quiescence` RPC / `idb ui quiet` call; each leaves a `.sock.lock`. Hence D6's single stream. Sweep rule for delete: after the companion exits, remove `idb-sfb-v6/*.sock.lock` with no sibling `.sock` that were created after this host started; `rmdir` if empty. While alive, the bridge is visible as `SimulatorFrameworkBridge-iOS serve <path>.sock --idle-timeout 300 --exit-on-disconnect 1` under the simulator's `launchd_sim`.
- **G4. gRPC marker actions need `backend = AXBRIDGE`;** unset fails to find ids that exist. `wait` needs `poll_interval > 0`.
- **G5. The default tree is on-screen only.** `idb help agent` says describe-all includes "rows scrolled off screen"; with the default `ax` backend Settings returned 16 elements, all visible. Agents must scroll (`ui_swipe`) and re-read.
- **G6. A live log stream can be silently empty.** 18:44:30–18:45:40: three `idb log` and two `simctl spawn … log stream` runs with `process == "Preferences"` produced only the header line while the app was relaunched repeatedly; `log show` for the window returned 2170 events; a `--level debug` stream inside the same window did deliver. Ten later runs were fine. Cause not found.
- **G7. `idb crash list` is host-wide** and `idb crash show --json` prints the raw `.ips` text, not a JSON wrapper.
- **G8. `idb launch` of a running app is an error** (`App 'com.apple.Preferences' can't be launched as it is already running (PID=5458)`); `-f` works but took 2.1–4.0 s. `simctl launch` on a running app returns its pid in ≈110 ms.
- **G9. `idb ui quiet` with no timeout right after a launch** exits 1 with `The axbridge guest failed: window-server frontmost returned no application object`. Treat as "not ready", retry.
- **G10. CLI success is often silent:** `ui tap`, `ui text`, `ui swipe`, `ui button`, `terminate`, `open` print nothing even with `--json`; use the exit code. Errors are plain text on stderr; `ui text` with a non-ASCII character dumps a Python traceback. Killing `idb log` with SIGINT also prints a traceback on stderr.
- **G11. `--max-width 402 --units points` does not downscale** on a 3× screen (402 pt = 1206 px). Use pixels for a small image.
- **G12. Proto skew.** main's proto has `AccessibilityActionRequest.wait_for_settle`, `HIDEvent.text`, `CompanionInfo.hid_text`, `accessibility_voiceover_focus`; 1.7.8's python stubs reject the first two and the 1.7.8 companion does not advertise `hid_text`. Stubs from main still worked for every call made here.
- **G13. `--filter interactable` barely prunes the default tree** (16 → 15–16 elements); its value is on the AXBRIDGE tree (131 walked → 44).
- **G14. `ui scroll down` with no target failed** with `the accessibility runtime rejected the write with AX error -25200 (kAXErrorFailure)` on Settings; use HID swipe for scrolling.
- **G15. Stock simulators crash daemons constantly** (20 reports in 26 min), so `logs_crashes` must default to the app's own process or it is noise.

## Open

- **Cause of G6** and whether the D8 `--level debug` stream is immune. The watchdog is the mitigation; it is designed, not built.
- **Share of the 1 m 44 s build that is `protoc`,** and whether a trimmed proto (only the ~14 RPCs above) is worth it. `[INFERENCE]` a subset proto stays wire-compatible because methods are addressed by name and fields by number; not tested.
- **`claude mcp add` / `codex mcp add` lines were not executed** (CLIs absent). Also unverified: which era Claude Code and Codex actually open with against a dual-era stdio server. Docs say Claude Code ≥ 2.1.274 uses the 2026-07-28 runtime by default and falls back on the handshake.
- **Focused-field detection for `ui_type`.** The tree exposes no focus flag; non-ASCII text needs `into`. The search field had no id or label, only its current value, so `into` by point (centre of the frame from the last `ui_describe`) is the reliable form. `set_value` on secure fields and on SwiftUI `TextField` in a third-party app was not tried (only Settings was driven).
- **`ui_wait` for absence** (element gone) has no companion RPC; it would be a host poll on `accessibility_info{match}`. Left out of the schema until needed.
- **companion 1.8.0** (released 2026-11-30, newer than the installed 1.7.8) was not tested; `HIDEvent.text` there may replace the `KEY_MAP` table.
- **Two agents acting on one simulator at once** was not exercised; the log cursor design supports concurrent readers, UI actions do not.
- **Tools owned by other slices** (`sim_*`, `services_*`, `pane_*`, `app_build_run`) have interfaces here but their backends were not run in this slice.
