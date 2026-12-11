# SimRex slice `services` — native Swift port of simslim's service model

Source read: github.com/MobAI-App/simslim @ `364ace333750c62980e13365a8abc1c98fd2135b` (2026-12-09), root package, MIT, "Copyright (c) 2026 Interlap".
Experiments: this Mac (M5 Pro, macOS 27.2.1 build 26B131, Xcode 27.2), runtime `com.apple.CoreSimulator.SimRuntime.iOS-27-2` (build 24B8117, launchd_sim `libxpc_executables_Sim-3298.42.1~4`), iPhone 18 Pro, private set `/tmp/simrex-spike-services/set`, 2026-12-10.
Catalog data: `Sources/SimRexServices/Catalog/CatalogData.swift`.
Everything below was run/observed on iOS 27.2 unless marked `[SOURCE]` (copied from simslim, not exercised here) or `[INFERENCE]`.

## Decisions

1. **Bundle the catalog as JSON, port the logic (~600 lines Swift), no Go binary.** 16 categories, 173 slimmable labels, 3 AlwaysEnabled (176 managed), 27 features, 173 descriptions, 15 forbidden labels, 2 platform exceptions — all extracted verbatim into `services-catalog.json`. Ship `source.licenseText` in third-party notices (MIT condition: copyright + permission notice in all copies).
2. **Apply a profile before boot by writing `/private/var/tmp/com.apple.CoreSimulator.SimDevice.<UDID>/disabled.plist`.** Confirmed on iOS 27.2 with a device in a custom set: the path is keyed by UDID only (set location irrelevant); the directory does not exist after `simctl create`, so SimRex creates it (mode 0700) and the file (0644); 39/39 and 173/173 pre-boot entries were reported by `launchctl print-disabled` on first boot. Record dir in the ledger.
3. **Write the store only while `launchd_sim` for that UDID is not running.** launchd_sim loads it once at start, keeps state in memory, and rewrites the whole file on every `disable`/`enable`/`load -w`/`unload -w` — non-atomically (a 0-byte file was observed mid-rewrite) and from its own memory (a corrupt file was silently replaced by its in-memory set). So: device Shutdown ⇒ file is truth and writable; device Booted ⇒ never read or write the file, use launchctl.
4. **Always read back from the booted simulator** (`print-disabled` + `list`); state shown to users/agents is the read-back, never the intent. On iOS 27.2 `print-disabled` answered correctly 1.5 s after `simctl boot` returned, before `bootstatus` finished — the read-back does not need to wait for full boot.
5. **Live enable/disable = simslim's batch algorithm**: `launchctl load -w <plists>` / `unload -w <plists>` in chunks of 64, then read-back, then per-label `enable` / `disable`+`bootout` for stragglers (on 27.2 these are exactly the 12 slimmable labels with no job plist). Measured: enable a 14-label category 1.9 s, disable 1.1 s, end to end with read-backs.
6. **Fallback ladder** (differs from simslim on rung 2): (a) store write + one boot; (b) if read-back shows desired labels not disabled → live no-reboot slim of the booted device (`unload -w` batches + per-label), measured 14.7 s for all 173 on a booted stock sim, works on every runtime; (c) give up → report "stock" with the missing labels. simslim's own rung 2 (per-label `disable` ×N, then reboot) is only needed to make overrides persistent when the store is ignored; SimRex re-applies at each boot instead `[INFERENCE: design choice]`.
7. **Target specifier: use `system/<label>` and `bootstrap system <plist>`**, as simslim does (proven on older runtimes). On 27.2 they work with exit 0 but print `Warning: Please switch to user/foreground/<label> service identifier (rdar://78126471)`; `user/foreground/<label>` was also verified to work for `disable`/`enable`/`bootout` without the warning. Keep the specifier in one constant so it can flip per runtime.
8. **Run `simctl` directly** (path from `xcrun -f simctl` once → `/Applications/Xcode.app/Contents/Developer/usr/bin/simctl`), not through `xcrun`: same latency (5 reads: 1.86 s vs 1.87 s) and killing on timeout then kills the real process, removing simslim's need for `WaitDelay` (a killed xcrun leaves its simctl child holding the pipe `[SOURCE]`).
9. **Measure natively**: `proc_pid_rusage(pid, RUSAGE_INFO_V4).ri_phys_footprint` summed over the launchd_sim tree. Verified against simslim's `top` method on a slim sim: 2,873,834,312 B (native, 85 pids, 0 failures) vs 2,873,851,904 B (top). `top` rounds to K/M and costs 0.5 s; native is exact and in-process. Tree discovery still by `pgrep -f` + `ps` (or `proc_listallpids` + `PROC_PIDTBSDINFO.pbi_ppid`, verified to return ppid).
10. **Report the host shared-cache defect in `measure`/doctor.** This Mac is affected by simslim issue #73 (macOS 27.2.x: amfid rejects the prebuilt sim dyld cache, every process gets a private dirty `__DATA_CONST`): sharingd shows `89 MB` dirty `__DATA_CONST`, 102 MB footprint. So absolute numbers here are ~4× the simslim README; slimming still cuts 4.8×.
11. **Do not use `simctl boot --disabledJob=<job>`** as a public alternative: `boot <udid> --disabledJob=com.apple.apsd --enabledJob=com.apple.tipsd` exited 0 but apsd was running, tipsd stayed disabled, and neither `print-disabled` nor the `/private/var/tmp` store changed. It also leaves a third per-UDID host folder behind: `/private/tmp/com.apple.CoreSimulator.SimDevice.<UDID>/` (observed here: empty dir, mode 0755, timestamped at that boot, still present after `simctl delete`). LifecycleSpike reports the flag writes its `disabled.plist` there rather than under `/private/var/tmp` (their measurement, not reproduced by me). Add that path to the delete sweep/audit roots.
12. **Only managed labels are ever mutated**; forbidden labels are asserted absent from the catalog at load (unit test + runtime precondition). AlwaysEnabled labels may only transition to enabled.

## Exact interfaces

### Catalog (`services-catalog.json`)
```
{ schema, source{project,url,commit,license,copyright,licenseText,attributionNote}, notes{…},
  categories:[{id,name,description,downside,approxMemoryMB,labels:[…],alwaysEnabled:[{label,reason}]}],   // 16, in UI order
  features:[{id,name,labels:[…]}],                                                                         // 27
  serviceDescriptions:{label:text},                                                                        // 173
  forbiddenLabels:[…15], forbiddenNote,
  platformExceptions:[{platform:"watchOS",label:"com.apple.homed",…},{platform:"visionOS",label:"com.apple.mobileassetd",…}],
  persistentOverridesMinimumVersion:{iOS:"18.5",tvOS:"18.5",watchOS:"11.5",visionOS:"2.5"},
  observed{slimmableLabelsWithoutJobPlist:[…12]} }
```
Category ids/label counts/MB: widgets 4/675, siri 28/265, search 5/50, icloud 21/100, store 14/80, pim 8/80, web 10/50, family 8/65, health 14/135, photos 8/60, apps 11/90, messaging 7/60, connectivity 11/65, telemetry 11/105, mdm 3/10, other 16/225. Labels overlap across categories (sum 179, unique 173). MB are iOS 26.5 medians, not additive. AlwaysEnabled: `com.apple.assistantd` (siri), `com.apple.gamed` (apps), `com.apple.sharingd` (connectivity).

```swift
struct ServiceCatalog {                       // loaded once from Bundle.module
  let categories: [Category]; let features: [Feature]
  let descriptions: [String:String]; let forbidden: Set<String>
  var slimmable: Set<String>                  // ∪ categories[].labels            (173)
  var managed: Set<String>                    // slimmable ∪ alwaysEnabled labels (176)
  func category(_ id: String) -> Category?;   func feature(_ id: String) -> Feature?
  func resolve(ids: [String]) throws -> (categories: [String], labels: [String])   // category id first, else managed label, else error; dedupe; both sorted
  func covered(categories: [String], labels: [String]) -> Set<String>              // category labels ∪ (labels ∩ managed)
}
struct Profile { var except: Set<String>; var keep: Set<String>     // category ids left on; labels left on
  func desired(_ c: ServiceCatalog) -> Set<String>                  // labels to DISABLE = slimmable − ∪labels(except) − keep
  func desired(for platform: Platform, _ c: ServiceCatalog) -> Set<String>   // minus platformExceptions for that platform
}
// delta, scoped to managed on both sides:
//   toDisable = { l ∈ desired  | l ∈ managed, l ∉ current }
//   toEnable  = { l ∈ current  | l ∈ managed, l ∉ desired }     (both sorted)
// verify: missing = desired − disabled; extra = (disabled ∩ managed) − desired; ok = both empty
// doctor(features, disabled): per feature, disabled = feature.labels ∩ disabled (catalog order); ok = empty; overall ok = all ok
```
Profile file (simslim format, keep it): JSON object, **unknown fields rejected**, `{"name"?: string, "description"?: string, "except"?: [categoryId], "keep"?: [managedLabel]}`; `{}` is the default (fully slim) profile; entries trimmed, blanks dropped; unknown category or non-managed keep label is an error; an empty file errors "write {} for the default profile". Saving a live change (`SaveServices` `[SOURCE]`): enable → append category ids to `except` (no dupes) and labels to `keep` unless an excepted category already covers them; disable → remove them, and error if a still-excepted category covers a named label; keep order, rewrite only if changed, atomic (temp file in same dir, fsync, chmod to old mode or 0644, rename), 2-space indented JSON + trailing newline.

Runtime id parsing: strip `com.apple.CoreSimulator.SimRuntime.`, split at first `-` → platform (`iOS`,`tvOS`,`watchOS`, `xrOS`→visionOS; anything else unsupported), rest with `-`→`.` is the version. Persistence gate: need ≥2 numeric components; `major > min || (major == min && minor >= 5)` with min 18 (iOS/tvOS), 11 (watchOS), 2 (visionOS). This Mac also lists a runtime id `com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4` → simslim would produce version `27.2.iPhone19.4`; gate still passes (first two parts numeric), but display code must take only the leading numeric components.

### OverrideStore
```swift
struct OverrideStore {
  static let root = "/private/var/tmp"                                   // injectable for tests
  static func dir(_ udid: String)  -> String   // "\(root)/com.apple.CoreSimulator.SimDevice.\(udid)"
  static func path(_ udid: String) -> String   // dir + "/disabled.plist"
  func readEntries(udid:) throws -> [String: Bool]   // missing file ⇒ [:]; verbatim incl. false entries
  func readDisabled(udid:) throws -> Set<String>     // keys whose value is true
  func merge(udid:, disable: [String], enable: [String]) throws   // entries[l]=true / entries[l]=false; all other keys untouched
}
```
File format — what launchd_sim itself writes (observed; keys unsorted, in its internal order):
```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.MapKit.SnapshotService</key>
	<true/>
	<key>com.apple.assistant_service</key>
	<false/>
</dict>
</plist>
```
Rules:
- Flat dict label → bool. `true` = disabled. `false` = explicitly enabled (shown by `print-disabled` as `=> enabled`). Absent = enabled.
- Write: read existing → apply merge → `createDirectory(dir, 0o700)` → temp file `disabled.plist.<rand>` in the same dir → chmod 0644 → `rename` over. Sort keys so a no-op rewrite is byte-identical. Use `PropertyListSerialization` (`.xml`) for write and for read. Verified: a sorted XML plist written by a third party is honoured; a **binary** plist is honoured too (39/39) and left as-is by launchd_sim until its next change.
- simslim's reader ignores any non-bool values instead of failing `[SOURCE]`; do the same (`as? Bool`, skip others).
- The runtime adds 17 explicit-`false` entries of its own about a minute after a first boot (`com.apple.nanonewscd`, `companionmessagesd`, `bulletindistributord`, `security.otpaird`, `brook.brookcompaniond`, `NPKCompanionAgent`, `nanomapscd`, `pairedsyncd`, `eventkitsyncd`, `companionfindlocallyd`, `appconduitd`, `schooltimed`, `nanosystemsettingsd`, `companionappd`, `nanoappregistryd`, `pairedunlockd`, `addressbooksyncd`) — even on a stock sim (file 1005 B). Merge must preserve them; none is managed.
- Back to stock = merge with `enable: managed` (writes `false` for all 176): verified → `print-disabled` shows 0 disabled / 190 enabled, 168 managed jobs loaded.
- Store survives `simctl erase` (verified: 39 `true` still there). It is keyed by UDID so a clone starts without one `[INFERENCE from path; clone not run]` → seed the clone's store before its first boot.
- Precondition for `merge`: no process matches `pgrep -f "<UDID>/data/var/run/launchd_bootstrap"` (exit 1 after shutdown verified).

### LaunchctlClient
All calls: `<simctl> --set <setPath> spawn <UDID> launchctl <args…>` (argv array, no shell; RuntimeRoot paths contain a space: `…/iOS 27.2.simruntime/…`). Omit `--set <setPath>` for the default set.

| op | argv after `launchctl` | exit / output observed on 27.2 |
|---|---|---|
| read disabled | `print-disabled system` | 0; see format below. Domain arg is ignored by launchd_sim: `user/501` and even `bogus` return the same list |
| read loaded | `list` | 0; `PID\tStatus\tLabel` |
| disable | `disable system/<label>` | 0 (stderr/stdout may carry the rdar warning) |
| enable | `enable system/<label>` | 0 |
| bootout | `bootout system/<label>` | 0; **3** + `Boot-out failed: 3: No such process` when not loaded = success |
| bootstrap | `bootstrap system <plistPath>` | 0 (prints `Warning: Please switch from 'system' domain specifier to 'user/foreground'`); **37** + `Bootstrap failed: 37: Operation already in progress` when already loaded; never trust exit, read back |
| batch start | `load -w <plist1> … <plistN>` (N ≤ 64) | 0; 25 paths 0.53 s; lifts override (writes `false`) and loads the job |
| batch stop | `unload -w <plist1> … <plistN>` (N ≤ 64) | 0 even when one path fails (`…/com.apple.cloudsettingssyncagent.plist: No such file or directory` / `Unload failed: 2` printed, exit 0); writes `true` and removes the job; ~3.4 s per 64 |
| inspect one | `print system/<label>` | prints `user/501/<label> = { … state = running … }`; unknown: `Could not find service "<label>" in domain for system` (exit 0 as seen through simctl) |

`print-disabled` output (verbatim):
```

	disabled services = {
		"com.apple.MapKit.SnapshotService" => disabled
		"com.apple.assistant_service" => enabled
	}
```
and when empty: `	disabled services = (no disabled services)`.
Parse rule (simslim `parseDisabled`): per line, take text between the first two `"` as label; find `=>` after it; trim the rest; label is disabled iff value starts with `disabled` or `true` (older launchd prints `=> true`/`=> false` `[SOURCE]`). Lines without a quoted label (warnings, braces) are skipped.

`list` output (verbatim, tab-separated):
```
PID	Status	Label
-	0	com.apple.progressd
3977	0	UIKitApplication:com.apple.family[a658][rb-legacy]
3778	0	com.apple.homed
```
Parse rule (`parseLaunchctlList`): split on whitespace; keep rows with exactly 3 fields whose 3rd is not `Label`; `loaded[label]=true`. SimRex should also keep the PID (`-` = loaded, not running) for the "running now" indicator.

Job plist resolution (for `load`/`unload`/`bootstrap`):
1. RuntimeRoot = `runtimes[].runtimeRoot` where `identifier == device runtime id`, from `<simctl> list runtimes -j` (here: `/private/var/run/com.apple.security.cryptexd/mnt/com.apple.iPhoneOS.SimulatorRuntime-v24.2.8117.0.trkPWC/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS 27.2.simruntime/Contents/Resources/RuntimeRoot`; the mount suffix changes, never cache across launches).
2. For each label, first existing of `<RuntimeRoot>/System/Library/LaunchDaemons/<label>.plist`, `<RuntimeRoot>/System/Library/LaunchAgents/<label>.plist`.
3. Use it only if the plist's own `Label` equals the label (simslim: `plutil -extract Label raw -o - <path>`; in Swift read with `PropertyListSerialization`). Otherwise the label has no plist.
On 27.2: 161 of 173 slimmable labels + all 3 AlwaysEnabled resolve under LaunchDaemons with matching Label; 12 have none (list in catalog `observed`) and always take the per-label path. Simulator processes see host paths, so host paths are passed as-is.

Timeouts and retries `[SOURCE unless noted]`:
- `spawnTimeout` = 120 s per spawn (env-overridable in simslim). A batch chunk that times out aborts the remaining chunks (the rest go per-label).
- Reads (`print-disabled`, `list`) retry only when: process exit code 124, or output contains `code=124` or `Domain is tearing down`, or the attempt hit `spawnTimeout`. Delays between attempts: 1 s, 2 s, 4 s, 8 s (5 attempts total). Any other failure returns at once. Error 124 was **not reproduced** here: 6 consecutive reads immediately after `simctl boot` all succeeded.
- Per-label transitions: pool of 8 concurrent spawns; up to 3 passes over failures; before pass 2 wait 1 s, before pass 3 wait 2 s; non-zero exit is a failure except bootout exit 3. After 3 passes remaining failures are an error listing them.
- Device not booted (observed): simctl prints `An error was encountered processing the command (domain=com.apple.CoreSimulator.SimError, code=405):` / `Process spawn via launchd failed because device is not booted.`; non-zero exit (shell showed 405). Map to `.notBooted`, do not retry.
- `shutdownTimeout` 30 s (poll `list devices -j` every 0.5 s), `bootTimeout` 10 min.

```swift
struct LaunchctlClient { let simctl: URL; let set: String?; let udid: String
  func disabled() async throws -> Set<String>                 // print-disabled system, with 124/timeout retry
  func jobs() async throws -> [String: Int32?]                 // list → label: pid (nil = loaded, idle)
  func disable(_ l: String) async throws;  func enable(_ l: String) async throws
  func bootout(_ l: String) async throws                       // exit 3 == ok
  func bootstrap(plist: String) async                          // exit ignored
  func load(plists: [String]) async;  func unload(plists: [String]) async   // chunks of 64, exit ignored
}
```

### ServiceController
```swift
func applyBeforeBoot(profile) async throws -> ApplyResult      // device must be Shutdown
func boot() async throws -> State                              // simctl boot + read-back
func enable(ids: [String]) async throws -> ServicesOutput      // booted only
func disable(ids: [String]) async throws -> ServicesOutput     // booted only
func require(features: [String]) async throws -> DoctorOutput  // enable feature labels, then doctor
func state() async throws -> State                             // disabled set + jobs → per category/feature/label
func verify(profile) async throws -> VerifyResult
func doctor(features: [String]) async throws -> DoctorOutput
func measure() throws -> Measurement
```
**applyBeforeBoot + boot** (simslim `ensureOffline`):
1. Reject non-empty `desired` if runtime fails the persistence gate (then only the live path is allowed).
2. `current = store.readDisabled(udid)`; `(toDisable,toEnable) = delta(current, desired(for: platform), managed)`; if non-empty `store.merge(...)`. Any store error ⇒ rung (b).
3. `simctl --set <set> boot <udid>` (tolerate output containing `already booted` / `current state: Booted`).
4. `after = launchctl.disabled()`; `lost = |delta(after, desired, managed)|`; `lost == 0` ⇒ done ("slim, store honoured").
5. `lost > 0` ⇒ rung (b): `stop(labels: desired)` live (below), read back; still missing ⇒ report `degraded` with the labels.
Already-booted device with a different profile: either live `enable`/`disable` for the delta (SimRex default, no reboot), or simslim's route: read live state, if delta empty return, else shutdown → wait → steps 2–4.

**start(labels)** (simslim `startServices`, used by enable/require):
1. `disabled, loaded = state`. `candidates = labels where disabled[l] || !loaded[l]`.
2. `plists = resolve(candidates)`; `loadable(l) = plists[l] != nil || runtimeRootUnknown`.
3. `pending = candidates where disabled[l] || loadable(l)`; empty ⇒ "already running".
4. `load -w` all `plists` of pending (chunks of 64); re-read state.
5. `toEnable = pending where disabled[l]` → per-label `enable` (pool, passes). `unloaded = pending where plists[l] != nil && !loaded[l]` → per-label `bootstrap system <plist>` (sequential, sorted). Re-read state if either ran.
6. Result: `still = pending where disabled[l]` ⇒ error "N of M services are still disabled: …"; `notStarted = pending where !disabled[l] && !loaded[l] && loadable(l)` ⇒ returned, not an error ("starts at next boot").

**stop(labels)** (simslim `stopServices` + `unloadInBatch`):
1. `pending = labels where !disabled[l] || loaded[l]`; empty ⇒ "already stopped".
2. `unload -w` plists of pending (chunks of 64); re-read; `rest = pending where !disabled[l] || loaded[l]`.
3. For each of `rest` (pool of 8, 3 passes): `disable system/<l>` then `bootout system/<l>` (exit 3 ok).
4. Re-read `disabled`; any requested label not disabled ⇒ error "N of M disable overrides did not take". "Still loaded" is not an error.

**disable(ids)** extra rules: named labels must be slimmable (AlwaysEnabled ⇒ error "never disabled"). `covered = covered(categories, labels)`; drop platform exceptions; `kept = enabledNeighbours`: for every category **not** being disabled whose labels are **all enabled right now** and which shares a label with the covered set of the named *categories* (labels named individually are removed from this set first), keep the shared labels. Stop `covered − kept − nonSlimmable`; report the rest in `stillEnabled`.
**enable(ids)**: `start(sorted(covered(categories, labels)))`. Feature ids map to their labels (not to categories).

JSON shapes (keep simslim's field names so its profiles/outputs stay interchangeable):
```
ServicesOutput {action:"enable"|"disable", udid, live:bool, labels:[…], notStarted?:[…], stillEnabled?:[…], saved?:path}
DoctorOutput   {udid?, ok:bool, features:[{id,name,ok,disabled?:[labels]}]}
VerifyResult   {udid, ok, missing?:[…], extra?:[…]}
Status         {managedDisabled:int, managedTotal:int, booted:bool, persistent:bool}   // managedTotal = |desired(for device) of empty profile| = 173 on iOS
DroppedCategory{id,name,downside,labels:[sorted disabled labels]}                       // categories with ≥1 disabled label, catalog order
Measurement    {processes:int, bytes:int64, cpu:float, sharedCacheUnshared?:bool, dyldCacheMissing?:bool, runtimeId?:string}
```

### measure
simslim's commands (all run here via a script using the real binaries):
1. root pid: `pgrep -f "<UDID>/data/var/run/launchd_bootstrap"` → first pid. Matches `launchd_sim <setPath>/<UDID>/data/var/run/launchd_bootstrap.plist` (ppid 1), custom set included. Exit 1 ⇒ "not booted".
2. `ps -axo pid,ppid,%cpu,comm` → child map, cpu, basename(comm) (join fields ≥4 for paths with spaces).
3. `top -l 1 -stats pid,mem` → rows matched by `^\s*(\d+)\s+([0-9.]+[KMGB+]?)`; suffix K/M/G = 2^10/2^20/2^30, trailing `+` stripped, `B` or none = bytes. (Real output rows look like `21730  6272K`, `21712  36M  `.)
4. DFS from root over the child map; `processes` = tree size **including launchd_sim**; `bytes` = Σ mem; `cpu` = Σ %cpu. One ps+top snapshot serves many simulators.
5. Shared-cache probe: lowest pid named `sharingd` in the tree → `footprint -p <pid>`; row ending in `__DATA_CONST`, first column(s) = dirty size (`89 MB        0 B          0 B       1184    __DATA_CONST`); > 16 MiB ⇒ `sharedCacheUnshared`.
6. Dyld-cache-missing probe `[SOURCE]`: runtime images from `simctl list runtimes -j` (`identifier`,`runtimeRoot`,`buildversion`,`isAvailable`); host build from `sw_vers -buildVersion`; cache present if any file prefixed `dyld_sim_shared_cache_` exists in `<RuntimeRoot>/System/Library/Caches/com.apple.dyld` or `{/Library,~/Library}/Developer/CoreSimulator/Caches/dyld/<hostBuild>/<runtimeId>.<runtimeBuild>`; "missing" only if none found **and** a `<hostBuild>` folder exists. Here: prebuilt cache is inside the runtime (`dyld_sim_shared_cache_arm64` 2.0 GB + `.01` 1.7 GB), host cache dir is empty. Fix command for older runtimes: `xcrun simctl runtime dyld_shared_cache update <runtimeId>`.
SimRex: replace step 3 by `proc_pid_rusage` (Decision 9); keep steps 1, 2, 4, 5.

## Measured

Host load was high during the run (peers booting simulators; load avg 15–400), so times are upper bounds.

| step | command | result |
|---|---|---|
| create | `simctl --set S create slimA com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-2` | 0.23 s; no `/private/var/tmp/…<UDID>` dir yet |
| write store (173 labels) | file write + rename | 0.4 ms |
| first boot, 39 pre-disabled (siri+apps) | `boot` 2.1 s + `bootstatus -b` 22.9 s | `print-disabled system` (0.93 s): 39 disabled = exactly the set written |
| first boot, stock | `boot` 0.34 s + `bootstatus -b` 17.0 s | 17.3 s total; `(no disabled services)` |
| first boot, fully slim (173) | `boot` 0.38 s, read-back 1.5 s, `bootstatus -b` 15.5 s | 17.4 s total; 173/173 honoured, already at first read |
| second boot | `boot` + `bootstatus -b` | slim 1.32 s, 1.31 s; stock 1.34 s, 1.41 s |
| shutdown | `simctl shutdown` | 0.18–1.2 s; launchd_sim gone on return |
| read | `print-disabled system` / `list` | 0.37–0.9 s / 0.45 s per spawn |
| live enable `siri` (28) on sim A | `load -w` 25 plists 0.53 s → 25 enabled, 27 loaded; 3 no-plist labels via `enable system/<l>` 0.46 s each | read-back: 0 siri disabled; `speechmodeltrainingd` never listed (on-demand, no plist); new processes incl. assistant_cdmd, corespeechd, siriactionsd, siriinferenced, siriknowledged, sirittsd, modelcatalogd, modelmanagerd, parsecd, suggestd, generativeexperiencesd, ContextService |
| live disable `siri` | `unload -w` 25 plists 3.4 s → 25 disabled+unloaded; 3 stragglers `disable`+`bootout` 0.3 s each (exit 0,0,3) | disabled set identical to the original 39; the 14 processes above gone |
| live enable `store` (14) on slim sim C | 2 reads + `load -w` 14 + 2 reads | **1.9 s**; 0 still disabled, 0 not loaded; doctor storekit ok; apsd/storekitd/itunesstored/passd/appstored running with PIDs; 85 → 96 procs, 2.67 → 3.13 GiB |
| live disable `store` | `unload -w` 14 + reads | **1.13 s**; back to 173 disabled, none loaded, 86 procs |
| live full slim of a booted stock sim | 3 × `unload -w` (64/64/33 plists: 3.4/3.5/0.4 s) + 13 × (`disable`,`bootout`) sequential + reads | **14.7 s**; 173 disabled; 178 procs/7.08 GiB → 78 procs/2.52 GiB |
| override persistence | shutdown → boot | 39 (and 173) still disabled; live changes are written back by launchd_sim |

Stock vs fully slim (default profile `{}`), iPhone 18 Pro / iOS 27.2, no app, one first boot each, `ps` tree + `top -l 1 -stats pid,mem`:

| | +20 s | +60 s | +120 s | 2nd boot +15 s |
|---|---|---|---|---|
| stock | 271 procs, 11.78 GiB | 283, 12.53 GiB | **287 procs, 12.77 GiB** | 213–223 procs, 8.9–9.5 GiB |
| fully slim | 85 procs, 2.67 GiB | 85, 2.67 GiB | **85 procs, 2.67 GiB** | 72 procs, 2.10–2.28 GiB |

Ratio 3.4× processes, 4.8× memory. Absolute GiB are inflated by the host defect (Decision 10); `phys_footprint` counts the compressed private `__DATA_CONST` pages at full size.
`launchctl list`: 347 rows (A, 39 disabled) / 403 (stock) / 232 (slim). RuntimeRoot: 329 LaunchDaemons plists, 9 LaunchAgents, `bin/` holds only `df` and `launchctl`.

Cleanup: all four simulators (`BC4E4F83-…`, `85A65E40-…`, `E4D35321-…`, `34FB00BE-…`) shut down and `simctl --set … delete`d (exit 0 each); `/private/var/tmp/com.apple.CoreSimulator.SimDevice.<UDID>` and `~/Library/Logs/CoreSimulator/<UDID>` removed for those four UDIDs only, plus the empty `/private/tmp/com.apple.CoreSimulator.SimDevice.BC4E4F83-…` left by the `--disabledJob` boot (`rmdir`; found only after a peer pointed it out — my first sweep did not look in `/private/tmp`); checked per UDID: 0 entries in `/private/tmp`, `/private/var/tmp` and `~/Library/Logs/CoreSimulator`, 0 matching processes (`pgrep -f <UDID>`), set listing empty; scratch dir `/tmp/simrex-spike-services` removed. Default device set never touched.

## Gotchas

- **First boot is not faster when slim on this Mac** (17.4 s vs 17.3 s; data migration dominates; 2nd boot 1.3 s either way). simslim's "2m14s → 33s" is the saving from skipping ~350 launchctl spawns + a reboot, not a faster boot. The win here is memory and process count.
- launchd_sim rewrites `disabled.plist` in place while booted (0-byte window seen right after `load -w`); never parse it while the device is booted. A corrupt store is not an error at boot: the sim boots stock (`no disabled services`) and the file is overwritten at the next change ⇒ always read back.
- Batch `load -w`/`unload -w` exit 0 regardless of per-job failures (one `unload` printed `No such file or directory` for an existing plist and still exited 0; the label was then handled per-label). Trust only read-back.
- Five no-plist XPC-style labels stay in `launchctl list` while disabled (`MapKit.SnapshotService`, `TrustedPeersHelper`, `imdpersistence.IMDPersistenceAgent`, `siri.acousticsignature`, `siri.context.service`); `MapKit.SnapshotService` stays listed even after a successful `bootout`. "Loaded" ≠ "enabled": the override is the truth for on/off; use the PID column for "running".
- Three labels never appear in `list` even on stock (`appleidsetupd`, `askpermissiond`, `speechmodeltrainingd`): no plist, on demand. They are not `notStarted` (not loadable).
- `print-disabled` includes `=> enabled` rows (explicit false); count only `=> disabled`.
- Fully slim still runs `ContextService`, `WidgetRenderer_Default`, `Spotlight`, `assistantd`, `NPKCompanionAgent` etc. — unmanaged or AlwaysEnabled by design.
- Process counts keep changing for ~2 min after a first boot (migration helpers come and go: 263 → 245 → 239 on sim A with no service change); measure at a fixed offset or wait for stability.
- `simctl spawn` costs ~0.35–0.5 s each regardless of `xcrun`; per-label work must be pooled (8) and minimised via batches.
- The 17 runtime-written `false` entries appear asynchronously after first boot; a store snapshot taken at shutdown will contain them. Do not treat unknown keys as drift.
- Feature `siri` and `game-center` name AlwaysEnabled labels (`assistantd`, `gamed`): doctor can flag them only if some older tool disabled them; enabling repairs.
- watchOS/visionOS exceptions apply to `desired(for:)` only; profile editors show the platform-independent set.
- Real `top` prints the memory column as `MEM` with integer K/M rounding; sums differ from exact by <0.001 %.

## Open

- **Error 124 ("Domain is tearing down")** could not be provoked on iOS 27.2 (reads right after `simctl boot` succeeded); retry rule is from source only. Not tried: reads during `shutdown` teardown.
- **Which stream the rdar warning goes to** (stdout vs stderr) was not separated; parser ignores it either way.
- **Real exit status of `simctl spawn` on a shut-down device**: shell reported 405 (the SimError code); the 8-bit status seen by `Process.terminationStatus` was not checked — match on output text `not booted`/`code=405` too.
- **Whether `simctl delete` removes the `/private/var/tmp/…<UDID>` store dir** was not isolated (I removed it after delete without checking first) — LifecycleSpike's area; the ledger should list it regardless.
- **Clone behaviour** (no store for the new UDID) is from simslim's comments, not run here.
- **Runtimes < 18.5 and other platforms**: only iOS 27.2 is installed; the persistence gate and platform exceptions are `[SOURCE]`.
- **`approxMemoryMB`** values are iOS 26.5 medians from a healthy host; not re-measured for 27.2 (on this host they would be ~4× and dominated by the `__DATA_CONST` defect).
- **`proc_pid_rusage`** verified on one slim sim (85/85 pids readable as the same user); not checked under App Sandbox or for processes of another user (none exist in a simulator tree `[INFERENCE]`).
- **Parallel safety of 8 concurrent `disable`/`bootout` spawns** on 27.2 was not exercised (stragglers were run sequentially here); pool size is from source.
