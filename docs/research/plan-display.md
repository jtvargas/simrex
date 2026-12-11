# plan-display — live screen, touch, keys, hardware buttons

Spike of 2026-12-10 on this Mac: Xcode 27.2 (27B52), runtime iOS 27.2, device type iPhone 18 Pro, simulator `57F0D9FB-…` in the private set `/tmp/simrex-spike-display/set` (since deleted).
Sources read in full: simhost @ `2b0009490c8464c9a4db46779f8c30d2601c9bf4` (HEAD of `main`, 2026-11-24, no tags), duorex @ `6d972f629de3b64f7e25ae7e5a3f268696569a73` (v0.3.2).
The verbatim patch, probe sources and raw listings this note refers to are not published.
"Observed" = run on this Mac. `[INFERENCE]` = read from source or reasoned, not run.

## Decisions

**D1. Vendor simhost; do not take it as an SPM dependency.** Copy `Sources/CSimHost/*` and `Sources/SimHostKit/*` (12 files, 1625 lines) at SHA `2b0009490c8464c9a4db46779f8c30d2601c9bf4` into SimRex as two internal targets, and apply the changes in D2/D6/D8. Evidence:
- Upstream cannot see a private device set at all (D2), and the fix touches `Simulator.init`, whose `device` property is `internal`, so it cannot be added from outside the module.
- Upstream writes outside SimRex home in two hard-coded places: `Host.socketPath` = `NSTemporaryDirectory()/simhost-<UDID>.sock`, and `Guest.build()` = `~/Library/Caches/simhost/guest-<hash>` (observed: the folder appeared on first host start). Both break the one-home-folder rule.
- Upstream has no tags, its changelog is all "Unreleased", and its README tells users to depend on `branch: "main"`. duorex itself pins this exact SHA in `Package.swift` and `Package.resolved`.
- A fork pinned by SHA is the only SPM alternative. It costs the same maintenance plus a second repo and a network fetch at build time. Acceptable if Main wants to upstream the device-set patch (11 lines added, 3 removed); otherwise vendor.
- Record the upstream SHA in a header comment of each vendored file and keep the diff as `ThirdParty/simhost/simrex.patch` so a later upstream SHA can be re-applied.

**D1b. Licence obligations.**
- simhost: MIT, `Copyright (c) 2026 Tornike Gomareli`. Ship its `LICENSE` text with source and binary.
- simhost `NOTICE` says four files derive from serve-sim (Evan Bacon, Apache-2.0): `GuestSource.swift`, `Screens.swift`, `CSimHost/HIDClient.m`, `Rotation.swift`. Apache-2.0 §4 therefore applies to those: ship a copy of the Apache-2.0 text, keep simhost's `NOTICE` verbatim, and put a "modified by SimRex" line in each of those files that SimRex changes. serve-sim has no `NOTICE` file of its own (observed: `raw.githubusercontent.com/EvanBacon/serve-sim/main/NOTICE` → 404; `LICENSE` → Apache 2.0).
- duorex: MIT, same copyright holder. Its `NOTICE` covers only `DuoScene.swift` and `ScreenSurface.swift` (serve-sim derived); SimRex adapts neither, so only the MIT notice is owed for duorex code.
- Deliver as `ThirdParty/{simhost,duorex}/LICENSE`, `ThirdParty/simhost/NOTICE`, `ThirdParty/Apache-2.0.txt`, and one `THIRD_PARTY_NOTICES.md` printed by `simrex licenses`.

**D2. Custom device set: stock simhost does not work; a small patch (11 lines added, 3 removed) makes it work (both observed).**
- Stock: `Simulator(udid:)` calls `-[SimServiceContext defaultDeviceSetWithError:]` and searches only that set's `devices`. There is no set-path parameter anywhere in the package. Observed: `simhost tap 57F0D9FB-… 0.5 0.5` → `simhost: no simulator has the UDID 57F0D9FB-AC72-470E-8097-65FCD7974922`, exit 1, while `simctl --set … list` showed the device Booted.
- Fix: `-[SimServiceContext deviceSetWithPath:error:]` exists on this Xcode (type encoding `@32@0:8@16^@24`). Patched `Simulator.init(udid:deviceSetPath:)` to use it, and `Guest` to run `simctl --set <path> spawn …`. With the patch every command in step 3 worked on the private set.
- Second stock failure the patch also fixes: `Guest` runs `xcrun simctl spawn <udid> <helper>` with no `--set`, so the keyboard helper could never start for a private set. `SpringBoard.swift` has the same omission (iPhone Duo only; not patched, not tested).

**D3. Process split: the pane process reads frames itself; the sim host owns input only.** `Host.swift` says so ("Screens are not served here: a client on the same Mac reads them straight from the simulator with `Screens`"). Observed: three processes (`simhost serve`, `simhost watch`, my probe) each held a `Screens` registration on the same simulator at once, all receiving frames. The SimRex host process therefore never touches pixels; it needs `Simulator` + `Touchscreen` only.

**D4. Draw with Core Animation: `CALayer.contents = IOSurfaceRef`. No Metal, no copy, no CVPixelBuffer.** This is what duorex's `FlatStageView.show(_:)` does (Metal/RealityKit is used only for the 3D Duo in `ScreenFeed.swift`). The framebuffer is one long-lived surface whose seed changes, so the layer must be told to re-read it: duorex sets `contents = nil` then `contents = surface` inside a `CATransaction` with actions disabled.
- Observed: one IOSurface id (219) for every frame across four runs, `BGRA`, 1206×2622, bytesPerRow 4864, ICC colour space attached.
- Observed offscreen: a `CARenderer` drawing a layer tree whose screen layer has the live surface as `contents` produced the correct picture, in portrait and both landscapes, with a mark sublayer in the right place.
- **Not observed on a real screen**: this Mac's display was asleep and the session locked during the spike (`CGDisplayIsAsleep` = 1, `CGSSessionScreenIsLocked` = 1), so the borderless panel was created and fed 115 frames in 3 s but never composited. On-screen behaviour rests on duorex's shipped code. `[INFERENCE]`

**D5. Chrome-less flat view = one screen layer, aspect-fitted, turned by the interface orientation.** The framebuffer never changes shape: it stays 1206×2622 and iOS draws the interface rotated inside it. `Frame.orientation` reports that interface orientation. SimRex keeps the layer in framebuffer shape and rotates it so the interface reads upright; pointer points are mapped interface → framebuffer with duorex's `Orientation.framebufferPoint`. Formulas in *Exact interfaces*; both landscape cases observed (render and tap), upside-down not.

**D6. Keyboard: send keys from the host through SimulatorKit (`IndigoHIDMessageForKeyboardArbitrary`); keep simhost's in-simulator helper as the second rung; use the pasteboard for anything that is not a US-keyboard key.**
- Observed, with no helper process and no host running, on a freshly rebooted simulator: Indigo key down/up through the same `SimDeviceLegacyHIDClient` that carries touches typed into Safari's address field (`zyx`), SpringBoard's Spotlight (`set`) and a UIKit test app (`hiH1! .`, Shift chord included). Cmd+A / Cmd+C chords worked.
- Why prefer it: no clang compile on first use, no file in a cache folder, no extra process inside the simulator, no `simctl spawn`, one fewer thing to stop on delete. Upstream chose the helper "so every app takes the keys"; I found no app where the Indigo path failed, but tested three text fields on one runtime only.
- Helper path (upstream default) also observed working after the D2 patch: `simhost type`, `simhost key`, and chords through `HostClient`.
- Arbitrary text: `simctl --set <set> pbcopy <udid>` then Cmd+V. Observed round trip of `café ñ 日本 😀 – “q” ß<TAB>tab` byte-for-byte, no paste-permission prompt, Mac clipboard untouched.

**D7. Hardware buttons by HID page/usage through `Touchscreen.button(page:usage:down:)`.** Home = (12, 64), lock/power = (12, 48), volume up = (12, 233), volume down = (12, 234), action = (11, 45). All but action/volume-down observed. The values are Simulator.app's own, read from `/Library/Developer/DeviceKit/Chrome/*.devicechrome/Contents/Resources/chrome.json`.

**D8. Agent marks: second client hears every input as a `Wire.Message.event`; draw with duorex's `Presence` + `Mark.Look.picture` as CALayer sublayers of the screen layer.** Observed with `simhost watch`: every touch phase, key, button and orientation from other clients arrived with client id, client name and host uptime. SimRex adds one thing upstream lacks: the agent's *reason* string (see interfaces).

**D9. Fallback ladder if SimulatorKit loading or the probe fails.**
1. Frames: SimulatorKit callbacks (this plan).
2. Frames: `idb video-stream --format mjpeg` from an `idb_companion` on the private set (observed: 30 fps, first bytes 0.22 s). Caveat: idb_companion's log shows it reads the very same surface (`id = 0x000000db … name = SimFramebufferServer`), so this rung survives a break in *our* loader but not a change to the framebuffer interface itself until Meta ships a fix.
3. Frames: `xcrun simctl --set <set> io <udid> screenshot --type=jpeg <file>` polled (observed 0.35–0.38 s per call → about 2.5 fps). This is the only rung on a public Apple interface.
4. Input: `idb ui tap|swipe|text|key|button` (AutomationSpec's slice). Rotation fallback `idb rotation` exists in the installed CLI. `[INFERENCE: not run]`

## Exact interfaces

### SimHostKit public API SimRex calls (verbatim from source unless marked NEW)

```swift
public struct SimHostError: Error, CustomStringConvertible, Sendable { public let description: String }
public struct Panel: Hashable, Sendable { public let width: Int; public let height: Int   // pixels, always stored portrait (min, max)
    public init(width: Int, height: Int) }
public enum Orientation: UInt8, Sendable { case portrait = 1, upsideDown = 2, landscapeLeft = 3, landscapeRight = 4 }

public final class Simulator: @unchecked Sendable {
    public let udid: String                                   // uppercased
    public init(udid: String) throws(SimHostError)            // upstream: default set only
    public init(udid: String, deviceSetPath: String?) throws(SimHostError)   // NEW (tested) — nil = default set
    public let deviceSetPath: String?                         // NEW
    public var name: String { get }
    public var isBooted: Bool { get }                         // stateString == "Booted"
    public var bootedAt: Date? { get }
    public var isDuo: Bool { get }
    public var panels: [Panel] { get }                        // from the device type's capabilities.plist
    @discardableResult public func rotate(to orientation: Orientation) -> Bool   // how the device is HELD
    @discardableResult public func setSlowAnimations(_ on: Bool) -> Bool
    public func simulateMemoryWarning()
}
public struct Frame: @unchecked Sendable {
    public let panel: Panel; public let surface: IOSurfaceRef   // live framebuffer, never copied
    public let orientation: Orientation                         // INTERFACE orientation inside the framebuffer
    public let time: UInt64 }                                   // DispatchTime uptimeNanoseconds
public final class Screens: @unchecked Sendable {
    public init(simulator: Simulator, queue: DispatchQueue = DispatchQueue(label: "simhost.screens", qos: .userInteractive),
                onFrame: @escaping @Sendable (Frame) -> Void) throws(SimHostError)   // throws if not booted / no framebuffer
    public func current() -> [Frame]
    public func stop() }
public final class Touchscreen: @unchecked Sendable {
    public enum Phase: Sendable { case down, move, up }
    public init(simulator: Simulator) throws(SimHostError)
    @discardableResult public func touch(_ phase: Phase, at point: CGPoint, on panel: Panel, edge: SHEdge = .none) -> Bool
    @discardableResult public func touch(_ phase: Phase, at first: CGPoint, and second: CGPoint, on panel: Panel) -> Bool
    @discardableResult public func button(page: UInt32, usage: UInt32, down: Bool) -> Bool
    @discardableResult public func key(usage: UInt32, down: Bool) -> Bool            // NEW (mechanism tested) — HID page 7 usage
}
// CSimHost: typedef NS_ENUM(uint32_t, SHEdge) { None = 0, Left = 1, Top = 2, Bottom = 3, Right = 4 };
//           SHTouchTargetMain = 0x32 (ordinary device), DuoCover = 0x40000001, DuoInner = 0x40000003
```
Points are 0…1, origin top-left, **in framebuffer space**. `touch(.move…)` and `.down` are the same message (`down: YES`); only `.up` differs.

Optional second rung, unchanged upstream API: `Guest(simulator:onHinge:)`, `guest.key(_ usage: UInt32, down: Bool, done:)`, `guest.type(_ text: String, done:)`, `guest.stop()`.

Reused as source, not as API: `Wire.swift` whole; from `Host.swift` the `Connection` class, `apply(_:from:)` and the two-client finger merge in `touch(_:at:screen:edge:from:)`. `Host`/`HostClient` themselves are not called because their socket path is fixed (D1).

### Changes to make in the vendored copy
| # | File | Change | Status |
|---|---|---|---|
| 1 | `Simulator.swift` | `init(udid:deviceSetPath:)`; set = `deviceSetWithPath:error:` when a path is given; store `deviceSetPath`; `var simctlSet: [String]` = `["--set", path]` or `[]` | tested, diff in data file §1 |
| 2 | `Guest.swift` | `process.arguments = ["simctl"] + simulator.simctlSet + ["spawn", simulator.udid, helper.path]` | tested |
| 3 | `Guest.swift` | `build()` takes the cache folder; SimRex passes `<home>/cache/simhost` | `[INFERENCE]` trivial |
| 4 | `HIDClient.m`, `CSimHost.h`, `Touchscreen.swift` | add `- (BOOL)keyUsage:(uint32_t)usage down:(BOOL)down` calling `IndigoHIDMessageForKeyboardArbitrary` | call sequence tested in a probe, not yet in the vendored file |
| 5 | `Host.swift` / `HostClient.swift` | socket path becomes a parameter | `[INFERENCE]` |
| 6 | `SpringBoard.swift`, Duo branches | delete, or add `--set` if iPhone Duo is ever wanted | not tested |

The test-only shortcut I used (`deviceSetPath` defaulting to env `SIMHOST_DEVICE_SET`, inherited by a launched host) is not upstream and should not ship; pass the path explicitly.

### Private symbols behind it (probe these once per Xcode build)
- dlopen `/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator` and `<DEVELOPER_DIR>/../SharedFrameworks/SimulatorKit.framework/SimulatorKit` (observed loaded; the older `<DEVELOPER_DIR>/Library/PrivateFrameworks/…` path does not exist in Xcode 27.2).
- Classes `SimServiceContext`, `_TtC12SimulatorKit24SimDeviceLegacyHIDClient`.
- `+[SimServiceContext sharedServiceContextForDeveloperDir:error:]`, `-deviceSetWithPath:error:`, `-[SimDeviceSet devices]`, SimDevice KVC `UDID` `name` `stateString` `deviceType`, `-io`, `-lookup:error:` (returns a mach port; `"PurpleWorkspacePort"` for rotation).
- IO: `-updateIOPorts`, `deviceIOPorts`; port `-portIdentifier` == `com.apple.framebuffer.display`, `-descriptor`; descriptor `-framebufferSurface`, `-registerScreenCallbacksWithUUID:callbackQueue:frameCallback:surfacesChangedCallback:propertiesChangedCallback:`, `-unregisterScreenCallbacksWithUUID:`, `screenProperties.uiOrientation`.
- HID client: `-initWithDevice:error:`, `-sendWithMessage:freeWhenDone:completionQueue:completion:`.
- C builders via `dlsym(RTLD_DEFAULT, …)`, all present on 27.2:
```c
void *IndigoHIDMessageForMouseNSEvent(const CGPoint *first, const CGPoint *second /*nullable*/, uint32_t target, int32_t eventType /*1 down, 2 up*/, CGSize size /*1x1 => points are 0..1*/, uint32_t edge);
void *IndigoHIDMessageForButton(int32_t source /*0 home, 1 lock*/, int32_t direction /*1 down, 2 up*/, int32_t target /*0x33*/);
void *IndigoHIDMessageForHIDArbitrary(uint32_t target /*0x32*/, uint32_t page, uint32_t usage, uint32_t direction);
void *IndigoHIDMessageForKeyboardArbitrary(uint32_t usage, uint32_t direction /*1 down, 2 up*/);   // signature as I called it; worked
```
- Functional check: `Screens` delivers a frame within 2 s on a booted, unlocked simulator and `IOSurfaceGetPixelFormat` is `'BGRA'`.

### Host socket protocol (`Wire.swift`, version 1)
Frame: `[length: u32 LE = 1 + body bytes][kind: u8][body]`. Numbers little endian; `string` = `u32 byteCount` + UTF-8. A length of 0 or above 1 MiB clears the reader; an unknown kind is skipped.

| kind | message | body |
|---|---|---|
| 0x01 | hello (client → host, first) | `u16 version, string name` |
| 0x02 | welcome (host → client) | `u16 version, u32 clientID` |
| 0x10 | input (client → host) | `input` |
| 0x20 | event (host → every *other* client) | `u32 clientID, u64 hostUptimeNs, string clientName, input` |
| 0x30 | state (host → all, on change and after welcome) | `f64 hinge (NaN = unknown), u8 held, u8 lit (0xFF = unknown)` |

`input` = `u8 tag` then: 1 touch `u8 phase, f32 x, f32 y, u8 screen, u8 edge` · 2 pinch `u8 phase, f32 x1, f32 y1, f32 x2, f32 y2, u8 screen` · 3 key `u32 usage, u8 down` · 4 type `string` · 5 fold `f64 degrees, f64 ms` · 6 orientation `u8` · 7 button `u32 page, u32 usage, u8 down` · 8 slowAnimations `u8` · 9 memoryWarning (empty). phase: 0 down, 1 move, 2 up. screen: 0 main, 1 duoCover, 2 duoInner. orientation/held: 1…4 as `Orientation`.

Host behaviour (from `Host.swift`): the sender never hears its own event; a client that cannot take a write at once is dropped (non-blocking socket, 1 MiB send buffer); a client that disconnects with a finger down gets a synthetic `up`; two clients with a finger on the same screen are sent as one two-finger touch; `pinch` bypasses that bookkeeping; the host exits 600 s after its last client, when the simulator is no longer Booted (2 s poll), or on SIGTERM/SIGINT (unlinks socket, stops helper).

SimRex additions, proposed (kinds ≥ 0x40 so an upstream reader skips them): `0x40 note` client → host `string reason`; host rebroadcasts as `0x41 note` `u32 clientID, string clientName, string reason`. The pane shows it under the screen. Control RPC (services, logs, lifecycle) should travel on the same socket under further kinds or on a second socket — Main's call.

Observed event stream as printed by a second client (`simhost watch`):
```
5489.035 client 2 simhost: touch(SimHostKit.Wire.Phase.down, x: 0.5, y: 0.82, screen: SimHostKit.Wire.Screen.main, edge: 0)
5489.095 client 2 simhost: touch(SimHostKit.Wire.Phase.up, x: 0.5, y: 0.82, screen: SimHostKit.Wire.Screen.main, edge: 0)
5491.316 client 3 simhost: type("Hello, World! ~{}|@#")
5537.253 client 4 simhost: key(usage: 42, down: true)
5539.019 client 5 simhost: button(page: 12, usage: 233, down: true)
state: hinge unknown, held landscapeLeft, lit main
5546.442 client 7 : orientation(SimHostKit.Orientation.landscapeLeft)
screen: 1206x2622 interface landscapeRight
```

### Commands proven on this Mac (patched build, private set)
`U=57F0D9FB-AC72-470E-8097-65FCD7974922`, `S=/tmp/simrex-spike-display/set`, `SIMHOST_DEVICE_SET=$S` exported.

| Command | Result (checked by `simctl --set $S io $U screenshot` or pasteboard read-back) |
|---|---|
| `simhost serve $U` | host up; socket `$TMPDIR/simhost-<UDID>.sock` mode `srw-------`; helper compiled and spawned with `simctl --set $S spawn` |
| `simhost tap $U 0.5 0.82` | Spotlight opened from the Home Screen's Search pill |
| `simhost type $U "Hello, World! ~{}\|@#"` | field shows exactly `Hello, World! ~{}\|@#` |
| `simhost key $U 42` | last character deleted (field ends `…@`) |
| `simhost press $U 12 233` | volume HUD on screen 0.4 s later |
| `simhost press $U 12 64` | back to Home Screen |
| `simhost press $U 12 48` | Lock Screen; a second press plus the edge swipe below unlocked it |
| `simhost rotate $U 3` / `4` / `1` | Safari relaid out; screenshot 2622×1206 / 2622×1206 / 1206×2622; watcher printed interface `landscapeRight` / `landscapeLeft` / `portrait` |
| `simhost watch $U` | printed every other client's input and the state (above) |
| `simhost bench $U 40` and `--host` | see *Measured* |
| library `Touchscreen.touch(…, edge: .bottom)` drag from y 0.985 to 0.385 | unlocked the Lock Screen |
| library `Simulator.rotate(to:)` without any host | returned true, interface turned |

### Keyboard
HID keyboard page (7) usages SimRex needs: `a`–`z` 4–29 · `1`–`9`,`0` 30–39 · Return 40 · Escape 41 · Backspace 42 · Tab 43 · Space 44 · `- = [ ] \` 45–49 · `; ' ` , . /` 51–56 · F1–F12 58–69 · Home 74 · PageUp 75 · Delete-forward 76 · End 77 · PageDown 78 · Right 79 · Left 80 · Down 81 · Up 82 · LeftCtrl 224 · LeftShift 225 · LeftOption 226 · LeftCmd 227 (right-hand variants 228–231).
A chord is plain key events in order: modifier down, key down, key up, modifier up. Neither path has a modifier-flags field.

Helper stdin protocol (one line each, answer `OK` or `ERROR`; first line from the helper is `READY`): `key <usage> <1|0>` (page 7 only) · `type <text>` · Duo-only `angle`, `sweep`, `orientation`, `button`. `type` knows only this US table and Shift:
```
plain   = "abcdefghijklmnopqrstuvwxyz1234567890\n\x1b\b\t -=[]\\\x01;'`,./"      // usages 0x04 … 0x38 in order
shifted = "ABCDEFGHIJKLMNOPQRSTUVWXYZ!@#$%^&*()\x01\x01\x01\x01\x01_+{}|\x01:\"~<>?"
```
Any other byte is skipped and the line answers `ERROR`, but `Host` discards that answer, so the client is never told.

Paste path, exact: `printf %s "$text" | xcrun simctl --set <set> pbcopy <udid>` (0.10–0.12 s), then key events `227↓ 25↓ 25↑ 227↑`. Read-back used for every keyboard check: `227↓ 4↓ 4↑ 227↑`, `227↓ 6↓ 6↑ 227↑`, then `xcrun simctl --set <set> pbpaste <udid>`.

Type mode in the pane `[INFERENCE: mapping not run from a terminal]`: printable ASCII → table above; `0x0D` → 40; `0x7F` → 42; `0x09` → 43; lone `0x1B` → 41; `CSI A/B/C/D` → 82/81/79/80; `CSI H/F` → 74/77; `CSI 3~` → 76; `0x01`–`0x1A` → 224 + letter; any UTF-8 lead byte ≥ 0x80 and any bracketed paste (`CSI ?2004h`, text between `ESC[200~` and `ESC[201~`) → paste path. duorex's `TerminalInput` drops every byte ≥ 0x80 today.

### Pane, panel and pointer (from duorex)
Terminal setup (`Pane.swift`): raw mode, then `ESC[?1049h ESC[?25l ESC[?1003h ESC[?1006h ESC[?1016h ESC[2J`; restore with `ESC[?1016l ESC[?1006l ESC[?1003l ESC[?25h ESC[?1049l`. Pane size in pixels: `TIOCGWINSZ` `ws_xpixel/ws_ypixel`, else send `ESC[14t` and parse `ESC[4;<height>;<width>t`.
Pointer reports (`TerminalInput.swift`): `ESC[<code;x;y` + `M` (press/motion) or `m` (release); x, y are **pixels from the pane's top-left** (mode 1016). `code & 64` wheel (`code & 3`: 0 → −1 line, 1 → +1); `code & 32` motion (`code & 3 == 3` hover, else drag); `code & 8` Option held; only the left button (`code & 3 == 0`) is used.
Pixels → points: divide by the `backingScaleFactor` of the screen the Rex window is on (`Dock.point(pixelX:y:)`).

Window (`Dock.swift`, verbatim settings):
```swift
panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
panel.ignoresMouseEvents = true; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
// app: NSApplication.shared.setActivationPolicy(.accessory); NSApplication.shared.run() on the main thread
// stacking: level = .floating while Rex is frontmost, else level = .normal + order(.above, relativeTo: rexWindowID)
```
Following: a 60 Hz `Timer` in `.common` mode reads the Rex window's bounds with `CGWindowListCreateDescriptionFromArray`, hides the panel when the window is off screen or the pane is not shown, and sets `panel.setFrame(…)` to `windowOrigin + paneOrigin` (Quartz top-left → AppKit bottom-left via the primary screen's height). Pane origin inside the window is not reported by Rex: `PaneLocator` derives it as *pointer on screen − pointer in pane − window origin* once the pointer has rested in the pane for ≥ 0.1 s, then remembers the window chrome (`top`, `right`) in `UserDefaults` key `paneChrome.<bundleID>` and predicts the origin from Rex's layout until the next measurement. Rex layout and visibility come from `RexHost.swift` (`rex api call --session <s> session.view`, `rex events --session <s> --json`); RexSpike owns those details.

Screen layer and frame hand-off (adapted from `FlatStageView.swift` + `Sim.swift`; this exact shape ran in my probe):
```swift
screen.contentsGravity = .resize; screen.backgroundColor = .black
screen.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
// Screens callback (its own queue) -> mailbox holding only the newest Frame -> one DispatchQueue.main.async when the box was empty
CATransaction.begin(); CATransaction.setDisableActions(true)
screen.contents = nil; screen.contents = frame.surface      // same surface, new seed: must be set again
CATransaction.commit()
```
Geometry for a chrome-less view of size `view` (points, top-left origin, `isFlipped = true`), `o = frame.orientation`:
```swift
let fb = CGSize(width: panel.width, height: panel.height)                       // 1206 x 2622
let upright = (o == .landscapeLeft || o == .landscapeRight) ? CGSize(width: fb.height, height: fb.width) : fb
let scale = min(view.width / upright.width, view.height / upright.height)
screen.bounds = CGRect(x: 0, y: 0, width: fb.width * scale, height: fb.height * scale)   // always framebuffer-shaped
screen.position = CGPoint(x: view.width / 2, y: view.height / 2)
// clockwise degrees on screen: portrait 0, landscapeLeft +90, upsideDown 180, landscapeRight -90
screen.setAffineTransform(CGAffineTransform(rotationAngle: degrees * .pi / 180))
```
Pointer → touch: view point → interface point `i` = position inside the upright rect, each axis 0…1 → framebuffer point (duorex `Orientation.framebufferPoint`, keyed by the **interface** orientation):
```swift
case .portrait:       p
case .landscapeLeft:  CGPoint(x: p.y,     y: 1 - p.x)
case .upsideDown:     CGPoint(x: 1 - p.x, y: 1 - p.y)
case .landscapeRight: CGPoint(x: 1 - p.y, y: p.x)
```
Inverse (`interfacePoint`, for drawing agent marks' captions): landscapeLeft `(1 - p.y, p.x)`, upsideDown `(1 - p.x, 1 - p.y)`, landscapeRight `(p.y, 1 - p.x)`.
Home swipe (`Orientation.homeEdge`): a touch that starts at interface `y ≥ 0.93` is tagged with the framebuffer edge under the interface's bottom — portrait 3, landscapeLeft 4, upsideDown 2, landscapeRight 1 — and keeps that tag for the whole touch. duorex's `h` key sends interface (0.5, 0.985) → (0.5, 0.485) in 12 steps 16 ms apart.
Other gestures (`DeviceMotion.swift`): Option-drag = pinch with the second finger mirrored through the centre, `(1 - x, 1 - y)`; wheel = a synthetic finger that goes down at the pointer, moves `lines × viewHeight × 0.035` per step, lifts 0.12 s after the last step, never edge-tagged.

Marks (`Presence.swift`, `MarkLayer.swift` picture code, `FlatStageView.showMarks`): marks are sublayers **of the screen layer**, so their positions are plain framebuffer fractions and rotate with it: `frame = (x·w − d/2, y·h − d/2, d, d)`, `d = 2 · radius · min(w, h)`, fingertip radius 0.045, fade 0.45 s after lift, ring grows to 2.6× while fading, a finger with no `up` is dropped after 8 s, caption held 2.5 s. Accent `sRGB(1, 0.4, 0.08)`; caption escape `ESC[38;2;255;102;20m`. `SimWire.Activities.read(_:from:)` turns per-client `touch` events into `tap(point)` / `drag(from:to:ended:)`. The user's own touches never come back as events, so they draw no mark.

### duorex files worth adapting
| File (lines) | Take | Drop |
|---|---|---|
| `Dock.swift` (214) | whole: panel, 60 Hz follow, restack, scale, window lookup | `DeviceView` generic → concrete view |
| `PaneLocator.swift` (104) | whole, pure value type with tests upstream | — |
| `RexHost.swift` (147) | layout/visibility reader, `rex split` opener | label `duorex` |
| `Pane.swift` (122), `TerminalInput.swift` (101) | whole; extend key decoding for type mode and bracketed paste | — |
| `Panes.swift` (39) | "is a pane already open for this session" file per pid; move folder into SimRex home | `~/Library/Caches/duorex/panes` |
| `Sim.swift` (263) | `Mailbox`, connect/reconnect-after-1 s loop, `received`/`drain` | hinge, Duo lit-panel logic, `CVPixelBuffer` wrapping |
| `SimWire.swift` (94) | `Activity`, `Activities` | fold/hinge report |
| `Presence.swift` (144) | whole | — |
| `MarkLayer.swift` (123) | only `extension Mark.Look { var picture }` | RealityKit `MarkLayer` class |
| `FlatStageView.swift` (291) | `show(_:)`, `showMarks()`, `CADisplayLink` tick, action-free layers | body, buttons, shadow, glow, lean, `DeviceMotion` pose |
| `Orientation.swift` (68) | `framebufferPoint`, `interfacePoint`, `homeEdge` | roll/label helpers |
| `DeviceMotion.swift` (339) | wheel finger and pinch (~80 lines) | pose springs, hinge, tilt, sounds |
| `SimDriver.swift` (273) | agent timings: tap hold 60 ms, swipe 16 ms steps, press hold 90 ms; boot-screen test (≤ 12 of 576 cells lit, wait up to 90 s when booted < 180 s ago) | fold/turn |
| `HardwareButton.swift` (107) | usage table only | 3D button code |
| `ScreenShot.swift` (68) | upright + 10×10 grid picture for agents (optional) | — |
| `FlatGeometry.swift` (70), `DeviceChrome.swift` (182) | nothing needed for chrome-less; `DeviceChrome` shows how to read `framebufferMask` if rounded corners are wanted | all |
| `Session.swift` (358), `main.swift` (379) | wiring reference only | — |
| `Simulators.swift`, `Panel.swift`, `ScreenFeed.swift`, `ScreenSurface.swift`, `DuoScene.swift`, `StageView.swift` | none (default-set simctl, Duo, Metal/RealityKit) | all |

Build settings to mirror: `swift-tools-version: 6.2`, `.macOS(.v15)`; SimHostKit with `.enableUpcomingFeature("NonisolatedNonsendingByDefault")`, `("InferIsolatedConformances")`; duorex's own target adds `.defaultIsolation(MainActor.self)`.

## Measured

| What | Number | How |
|---|---|---|
| Build simhost | 9.2 s clean, 466,808-byte `simhost` | `swift build -c release` |
| First boot, private set | 20.5 s wall (data migration 14 s) | `time xcrun simctl --set $S bootstatus $U -b` |
| Second boot | shutdown 0.67 s, `bootstatus -b` 1.3 s | same |
| Process start → first frame | 196.9, 203.8, 188.4, 187.3 ms; of that `Simulator(udid:deviceSetPath:)` 179–195 ms, frame 6–9 ms later | probe `frames` (data file §3) |
| Same, simhost's own figure | 163.5 ms direct, 179.1 ms with host connect | `simhost bench` |
| Frame | 1206×2622, `BGRA`, 4 bytes/px, bytesPerRow 4864, 12.8 MB, planes 0, IOSurface id 219 every run, orientation `portrait` | probe `frames` |
| Frame rate while dragging Safari | 181 and 182 frames in 3.0 s = 59.7 and 60.3 fps; gap median 16.67 ms, p95 17.6–18.0 ms, max 50–54 ms | probe `frames … scroll` |
| During the unlock animation | 126 callbacks in 3.0 s, gap median 8.2 ms, min 1.6 ms | probe `frames … unlock` |
| Locked, display off | 1 frame in 3.0 s (the attach frame) | probe `frames … idle` |
| Touch → frame that shows it | direct: median 5.9 ms, p90 8.0, max 8.7; through host: median 5.2 ms, p90 7.3, max 7.6 (40 of 40 each) | `simhost bench $U 40 [--host]` with `Probe.app` |
| Pane-side cost | 162 callbacks → 115 layer updates in 3 s; 0.36 s CPU; 87 MB RSS (includes AppKit start) | probe `flat` |
| CLI round trip | `simhost tap` 0.435 s; `simhost type` 0.011 s (host already up) | `time` |
| Helper | compiled on first host start in about 2–3 s; 56,400 bytes; `~/Library/Caches/simhost/guest-54e2b45aaa94f262` | `ls`, `pgrep` |
| `simctl pbcopy` | 0.10–0.12 s | `/usr/bin/time -p` ×3 |
| `simctl io screenshot` | 0.35–0.38 s, PNG 142 KB / JPEG 133 KB | `/usr/bin/time -p` ×6 |
| `idb video-stream` (mjpeg) | first bytes 0.22 s; 110 JPEGs in ~3.5 s; companion log `151 callbacks in 5.0s (30.0 fps, 13146 kbps, 1.03 ms/frame encode)` | `idb --companion <sock> video-stream --udid $U --format mjpeg --fps 30 --compression-quality 0.6 <file>` |
| `idb video-stream` (h264) / `idb screenshot` | first bytes 0.33 s / 0.19 s wall (`screenshot succeeded in 35ms` in the companion) | same companion |

Keyboard results (read back with Cmd+A, Cmd+C, `simctl pbpaste`):
| Sent | Read back |
|---|---|
| `.type("abc def")` | `abc def` |
| `.type("café ñ 日本 😀x")` | `caf.  x` — every non-ASCII character dropped; iOS then turned two of the three leftover spaces into `. ` |
| pbcopy `café ñ 日本 😀 – “q” ß<TAB>tab` + Cmd+V | identical |
| Option+e, e, Option+n, n | `éñ` |
| `.type("hello")`, Shift+Left ×2, `.type("X")` | `helX` |
| Indigo keys, no helper, fresh boot: `z y x` in Safari; `h i H 1 ! space .` in Probe.app; `s e t` in Spotlight | `zyx`; `hiH1! .` (from the app's `Documents/typed.txt`); `set` |
| Indigo `IndigoHIDMessageForButton` source 0, source 1 | Home Screen; Lock Screen |

Rotation: `rotate 3` (held landscapeLeft) → `Frame.orientation == .landscapeRight`; `rotate 4` → `.landscapeLeft`. With the D5 formulas the offscreen render was upright in both, a mark placed at interface (0.25, 0.2) appeared there, and taps at interface (0.88, 0.31) and (0.171, 0.077) hit Safari's card-close button and bookmarks button (framebuffer (0.31, 0.12) and (0.923, 0.171)).

After `simctl --set $S delete $U`, both `/private/var/tmp/com.apple.CoreSimulator.SimDevice.<UDID>` (6.1 MB) and `~/Library/Logs/CoreSimulator/<UDID>` (256 KB) were still there.

**Cleanup done.** Killed host, helper, companion and stream processes; `simctl --set $S shutdown` then `delete`; removed the two per-UDID folders above, `~/Library/Caches/simhost` (created by my host at 18:42:30, absent before), four SwiftPM lock files named after my scratch dir in `$TMPDIR`, and `/tmp/simrex-spike-display`. Checked with `ls` on each path (all "No such file"), `pgrep -f "<UDID>|simrex-spike-display|Caches/simhost"` (0 processes), `ls $TMPDIR | grep` (0 matches) and `xcrun simctl list devices | grep -c <UDID>` (0). Left alone: `$TMPDIR/IDB` and `$TMPDIR/idb-sfb-v6`, whose creation times (18:41, 18:42) precede my only idb run (18:56). The default device set was never written to.

## Gotchas
- **Held vs interface orientation are opposite in landscape.** `Simulator.rotate(to: .landscapeLeft)` yields `Frame.orientation == .landscapeRight`. Rotate the layer and map touches by `Frame.orientation`, never by the value sent.
- **The framebuffer never turns.** Size and surface id stay the same in landscape; only `simctl io screenshot` returns a turned picture (2622×1206).
- **No frames is normal on a locked or static screen.** Attach always yields one frame at once; after that frames come only when pixels change.
- **Callbacks can exceed the display rate** (8 ms median gap during an animation). Keep duorex's newest-frame mailbox; never queue frames.
- **The surface is live.** Reading pixels on the CPU can tear (idb logged `4 torn` of 151). Copy under `IOSurfaceLock` for screenshots.
- **`Screens` only accepts surfaces whose size equals a panel in the device type's `capabilities.plist`** (it filters out e.g. Xcode 27's 7680×4320 presentation surface). A device type with odd metadata yields "no frames" rather than an error.
- **`isBooted` is true while the Apple logo is still showing.** Use duorex's boot-screen test before trusting a frame or sending input.
- **`type` fails silently** for anything outside the US table; the host throws the helper's `ERROR` away. Validate text before choosing the key path.
- **Typed text goes through iOS text input**: double space became `. `. For exact strings (passwords, URLs, code) prefer the paste path.
- **Paste clobbers the simulator's pasteboard.** Save with `pbpaste` first if that matters; only text survives.
- **The software keyboard did not appear in any screenshot taken after hardware-key input**, on either key path, so app layout with the keyboard up is not exercised.
- **A one-shot client's `orientation` event arrives with an empty client name**: the state broadcast reaches the already-exited sender first, the write fails, and the host forgets it before naming the event. Long-lived clients are unaffected.
- **The host's socket path must stay under 104 bytes** (`sun_path`); upstream throws "the socket path is too long". Keep SimRex's run folder short, e.g. `<home>/run/<UDID>.sock` with a short home.
- **CoreSimulator canonicalises the set path**: I passed `/tmp/…/set`, `device.deviceSet.setPath` returned `/private/tmp/…/set`. Compare resolved paths.
- **Upstream `HostClient(launch:)` spawns the host with `POSIX_SPAWN_SETSID`** and null stdio so it outlives the client; it then lingers for 10 minutes. SimRex's delete flow must stop it explicitly.
- **`Touchscreen` never exposes `SHHIDClient.buttonSource:down:`**; home and lock work through `button(page:usage:down:)` instead, so nothing is lost.
- **Window titles need Screen Recording permission.** `Dock` treats a missing title as "shown", so without the permission the panel can stay up over a different Rex tab until Rex's own events hide it.
- **idb_companion** creates a temp folder `$TMPDIR/IDB/<uuid>` while it runs (its log reports removing it at exit) — one for the footprint map.

## Open
- **On-screen compositing of the docked panel was not seen**, because the display was asleep and the session locked. Needs one look with the screen awake: panel visible over Rex, click-through, colour matches Simulator.app, no flicker from the `nil`-then-surface trick.
- **Upside-down** formulas (`upsideDown` → 180°, `(1 − x, 1 − y)`) are duorex's and were not run; no app I had rotated that way on an iPhone.
- **Is the edge tag required for the home swipe?** Only the tagged swipe was tried (it worked in portrait). Landscape edges 4/2/1 untested.
- **Indigo keyboard coverage.** Worked in three text fields on iOS 27.2 only. Not checked: key repeat when held, Caps Lock, web-view fields, other runtimes, and why upstream preferred the helper. `-[SimDevice setHardwareKeyboardEnabled:keyboardType:error:]` exists and may control whether the software keyboard shows; not called.
- **A human and an agent touching at once** (the host's finger merge) was not exercised, and upstream says the same.
- **Simulator reboot under a live `Screens`.** duorex reconnects from scratch when the host socket closes; whether the same `Screens` object recovers through `surfacesChangedCallback` was not tested.
- **Key-up and modifier fidelity from the terminal** depends on what Rex forwards (plain bytes vs. kitty keyboard protocol); RexSpike's slice. Without it, type mode can only synthesise press-and-release.
- **`simctl io screenshot -` to stdout** left an empty file in my one attempt; I did not chase it, so the polling rung should write to a file.
- **iPad, Apple Watch, external display, iPhone Duo** were not run. The Duo code paths still lack `--set` in `SpringBoard.swift`.
- **Colour management**: the surface carries an ICC profile (device type says P3). Whether Core Animation honours it for `contents = IOSurface` on a non-P3 display was not checked. `[INFERENCE: it does]`
