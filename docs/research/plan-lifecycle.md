# SimRex plan — slice `lifecycle`

Private device set, footprint map, fast boot, delete + audit. Everything below was observed on this Mac (M5 Pro, macOS 27.2.1 build 26B131, Xcode 27.2, runtime `com.apple.CoreSimulator.SimRuntime.iOS-27-2` build 24B8117, device type `iPhone-18-Pro`) on 2026-12-10 unless marked `[INFERENCE]`. Four other spike agents were booting simulators at the same time (load average 8–32), so timings carry that noise; where it matters, the load is stated.

## Decisions

### D1. One private device set; the directory must exist first
- `simctl --set <path>` works for create, clone, boot, bootstatus, shutdown, delete, erase, rename, install, launch, spawn, get_app_container, listapps.
- `simctl` does not create the set directory: `Provided set path does not exist: …` (rc 1). SimRex must `mkdir -p` it.
- A set path containing spaces works (create, cross-set clone into it, boot, list, shutdown all passed).
- No `device_set.plist` is ever written in a custom set on Xcode 27.2. The set is just `<set>/<UDID>/{device.plist,data/}`.

### D2. Xcode visibility verdict: invisible
A device in the private set, while booted, appeared 0 times in plain `xcrun simctl list`, 0 times in `xcrun simctl list devices --json`, and 0 times in `xcodebuild -showdestinations -project N3Notes.xcodeproj -scheme N3Notes-iOS` (which listed the 15 default-set simulators). Consequence: build with `-destination 'generic/platform=iOS Simulator'` and install with `simctl --set … install`.

### D3. Do NOT use `simctl clone` of a booted-once template as the fast path
This refutes the feasibility study's lever "clone from a template that has booted once". Cloning is fast and nearly free on disk, but the clone keeps the source's absolute paths:
- A user app installed in template T, then cloned to K: launched in K it ran with `HOME` inside **T's** data container and appended to T's file. The clone's own copy was untouched.
- `get_app_container <clone> com.apple.mobilesafari data` returned a path under T's UDID.
- 21–90 open file handles from the clone's processes pointed into T's data dir (Photos, Shortcuts, Safari, MobileAsset, widget containers), and files in T (shut down) were modified.
- After the source was deleted, booting the clone **recreated `<set>/<sourceUDID>/data/Containers/Data/Application/<UUID>/`**: a ghost folder with no `device.plist`. This is the origin of the "stray folder" the study found.
- The stale paths live in about 190 files in the clone (`var/db/lsd`, MobileAsset, Spotlight, News, CloudKit, prefs…) plus 101 absolute symlinks (`Library/Trial`, MobileAsset, Shortcuts).

Mitigations I measured, none clean enough for v1:

| Fix applied to clone before first boot | Boot | App container path | Handles into template |
|---|---|---|---|
| none | 1.28 s | template's (wrong) | 22 |
| `rm -rf data/var/db/lsd/*` | 1.29 s | clone's (correct, user app verified) | 10 (Trial symlinks) |
| delete `Library/Preferences/com.apple.migration.plist` | 4.3 s | template's (wrong) | 22 |
| delete `Library/MobileInstallation/LastBuildInfo.plist` | 1.31 s | template's (wrong) | 22 |
| in-place byte rewrite of UDID in all files (1.1 s) | 1.01 s | clone's | 10; SpringBoard logged "icon state was corrupt; reverting" |

Apps installed **after** cloning get correct paths (verified). So `clone + wipe lsd` is usable only as an explicitly experimental path, with the template never deleted while clones exist.

### D4. Fast path = a warm spare that is a real, pre-booted device (recommended: yes, keep one)
A spare is `create → seed slim store → boot → bootstatus → shutdown`, done in the background. It has its own UDID and correct paths. `sim_up` then renames it and boots it.

| Path to a usable simulator | Time to `bootstatus` done | Notes |
|---|---|---|
| Spare (second boot of a booted-once device) | **1.3 s** (1.29–2.09, n=9) | plus rename 0.09 s, seed 0.007 s |
| Fresh create + first boot, slim store seeded | 10.4 s at load ~10; 12.3 s and 16.4 s at load ~30 | create 0.2 s |
| Fresh create + first boot, stock | 13.3 s at load ~10; 20.4 s at load ~30 | 17 s of that is data migration |
| Clone (2.6–2.9 s) + first boot of clone (1.3 s) | ~4 s | see D3, not recommended |

Cost of one spare: 193 MB on disk right after first boot, 274–364 MB after 20–30 s uptime (slim); zero memory. It saves 9–15 s on every `sim_up`. On a 64 GB / 733 GB-free Mac that is clearly worth it. A *booted* spare is not worth it: it would hold about 2.5 GB to save 1.3 s.

Rules for the pool:
- One spare per (device type, runtime, profile) the user last used; refill in the background after a spare is taken.
- Any other device type takes the cold path (10–16 s).
- A spare is listed in the ledger from the moment `create` returns, so a crash during warm-up is still swept.

### D5. "Fully down" signal: `simctl shutdown` returning 0
- In 20+ shutdowns, `launchd_sim` for that UDID was already gone when `simctl shutdown` returned, and none of its ~300 descendants were alive.
- No file under `<set>/<UDID>`, the `/private/var/tmp` folder or the log folder was written in the 5 s after return.
- Deleting in the same breath (`shutdown && delete`) left no ghost folder in the set at +0, +2, +5, +10 s.
- `simctl delete` on a *booted* device also works (3.15 s, implicit shutdown, no ghost).
- Belt and braces for the implementer: after shutdown, assert `pgrep -f "launchd_sim .*/<UDID>/data/var/run/launchd_bootstrap.plist"` is empty and `list devices --json` state is `Shutdown`. Transitional state string is `Shutting Down`.

Ghost folders come from clones (D3), not from late writers.

### D6. `simctl delete` removes only `<set>/<UDID>/`. SimRex must sweep the rest
Confirmed: `/private/var/tmp/com.apple.CoreSimulator.SimDevice.<UDID>/` and `~/Library/Logs/CoreSimulator/<UDID>/` survive `simctl delete` (checked on 6 devices). Three more leftovers were found that the study does not list (footprint table, rows 4–6).

### D7. Keep-data = keep the device in place; snapshots by APFS copy to the same path
- "Kept" and "Archived" should be the same thing: the device stays shut down in the live set, and the ledger marks it archived (hidden from the default list). Disk cost is identical and nothing moves.
- Do not archive by `simctl clone` into a second set and back: both hops change the UDID, so D3 applies twice (verified: restore-by-clone then delete of the original produced a ghost folder and a wrong container path).
- Snapshot: device shut down, `cp -cR <set>/<UDID>/data <home>/snapshots/<UDID>/<name>/data` (1.96 s for 2.3 GB, APFS clone). Restore: `rm -rf <set>/<UDID>/data` (2.25 s) then `cp -cR` back (2.23 s); the device then booted in 1.31 s with correct paths. Same UDID, same path, no service involvement.
- CoreSimulatorService caches each set in memory by path. A device folder dropped into an already-opened set is not discovered; a folder removed behind its back stays listed until `simctl delete`. So never add or remove `<UDID>` folders by hand; only replace `data/` inside a registered device.

### D8. Per-app export/import: copy the container directly; `install_app_data` failed here
- `get_app_container <udid> <bundle> data` works (0.09–0.13 s) and returns a host path.
- Export: `cp -cR <container> <name>.xcappdata/AppData` (0.002 s for a tiny app).
- `simctl install_app_data` rejected every package I built with container-manager error 55 (see Open). Direct import worked: terminate the app, replace `Documents`, `Library`, `tmp` inside the container path, relaunch; the app read the imported file.

### D9. dyld shared cache: nothing to do for this runtime
- Subcommands that exist: `simctl runtime dyld_shared_cache update (<runtime> || --all) [--force]` and `… remove (<runtime> || --all)`.
- The runtime ships a prebuilt cache: `<runtimeRoot>/System/Library/Caches/com.apple.dyld/dyld_sim_shared_cache_arm64` (2.04 GB) and `.01` (1.72 GB). The helper says so itself: `update_dyld_sim_shared_cache: warning: This tool is obsolete. Simulator runtimes now have a prebuilt dyld cache`.
- Detection for `simrex doctor`: take `runtimeRoot` from `simctl list runtimes --json` and check that file exists. Do not call `update` routinely (it creates root-owned folders, see Gotchas).

### D10. Home-folder layout
```
~/.simrex/                          (or $SIMREX_HOME)
  set/                              the one live device set (mkdir -p before first use)
    <UDID>/device.plist, data/      owned by CoreSimulator; never hand-edit except data/ restore
  snapshots/<UDID>/<name>/data/     APFS copies for restore-in-place (D7)
  exports/<bundle-id>/<name>.xcappdata/AppData/…
  ledger/<UDID>.json                one file per simulator, written before `create` returns to the caller
  ledger/tombstones/<UDID>.json     audit result after delete
  run/<UDID>.sock, run/<UDID>.pid   sim host socket and pid
  logs/, builds/, profiles/
```
- Naming: spares are created as `simrex-spare-<deviceType short>-<profile>` and renamed with `simctl rename` when leased. No template devices and no archive set are needed (D3, D7).
- Keep the home path short and avoid symlinks: CoreSimulator resolves `/tmp/…` to `/private/tmp/…` in every path it reports, so compare paths after `realpath`.

## Exact interfaces

### Command sequences (all exit 0 on success; timings in Measured)
```
SET=$SIMREX_HOME/set ; mkdir -p "$SET"

# create (cold) — returns UDID on stdout
UDID=$(xcrun simctl --set "$SET" create "<name>" com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-2)
# seed services store while shut down (owned by the services slice): 
#   mkdir -m 700 /private/var/tmp/com.apple.CoreSimulator.SimDevice.$UDID ; write disabled.plist (0644) atomically
xcrun simctl --set "$SET" boot $UDID                 # returns in 0.3–0.6 s, boot continues
xcrun simctl --set "$SET" bootstatus $UDID -b        # blocks until "Status=4294967295, isTerminal=YES … Finished"

# warm a spare
create → seed → boot → bootstatus → shutdown          # ledger entry state=spare

# sim_up from spare
xcrun simctl --set "$SET" rename $UDID "<name>"
(reseed store if the profile differs) → boot → bootstatus

# shutdown (fully down when it returns 0)
xcrun simctl --set "$SET" shutdown $UDID

# delete + sweep + audit
record sockets first (while booted): lsof -p <launchd_sim pid> | grep -o '/private/var/tmp/com.apple.launchd\.[A-Za-z0-9]*'
xcrun simctl --set "$SET" shutdown $UDID              # skip if already Shutdown (rc 405)
xcrun simctl --set "$SET" delete $UDID
rm -rf /private/var/tmp/com.apple.CoreSimulator.SimDevice.$UDID \
       /private/tmp/com.apple.CoreSimulator.SimDevice.$UDID \
       "$HOME/Library/Logs/CoreSimulator/$UDID" \
       <recorded /private/var/tmp/com.apple.launchd.XXXXXXXXXX dirs>
grep -l "\"coalitionName\" : \"com.apple.CoreSimulator.SimDevice.$UDID\"" ~/Library/Logs/DiagnosticReports/*.ips | xargs rm -f
remove ledger-listed paths (snapshots/<UDID>, run/<UDID>.*, builds, captures)
audit (below), sleep 2, audit again → tombstone {freedBytes, leftovers: []}

# experimental only (D3)
NEW=$(xcrun simctl --set "$SET" clone <src UDID> "<new name>" ["<destination set>"])   # src must be Shutdown
rm -rf "$SET/$NEW/data/var/db/lsd/"*
```
Usage strings, verbatim:
```
simctl [--set <path>] [--profiles <path>] <subcommand> ...
simctl create <name> <device type id> [<runtime id>]
simctl clone <device> <new name> [<destination device set>]
simctl boot <device> [--arch=<arch>] [--disabledJob=<job>] [--enabledJob=<job>] [--checked-allocations]
simctl bootstatus <device> [-bcd]
simctl shutdown <device> | all
simctl delete <device> [... <device n>] | unavailable | all
simctl erase <device> [... <device n>] | all
simctl get_app_container <device> <app bundle identifier> [<container>]     container: app | data | groups | <group identifier>
simctl install_app_data <device> <path to xcappdata package>
```

### Exit codes and messages observed
| Situation | rc | Message |
|---|---|---|
| set dir missing | 1 | `Provided set path does not exist: <path>` |
| shutdown when Shutdown | 405 | `Unable to shutdown device in current state: Shutdown` |
| boot when Booted | 405 | `Unable to boot device in current state: Booted` |
| delete unknown UDID | 404 | `Invalid device: <UDID>` |
| boot after folder removed by hand | 2 | `Unable to boot device because it cannot be located on disk.` |
| terminate app not running | 3 | `found nothing to terminate` |

### `simctl --set <set> list devices --json`
```json
{
  "devices" : {
    "com.apple.CoreSimulator.SimRuntime.iOS-27-2" : [
      {
        "dataPath" : "\/private\/tmp\/simrex-spike-lifecycle\/set\/99DBFF41-0622-4A73-9004-E9F58F3DE4A9\/data",
        "dataPathSize" : 18337792,
        "logPath" : "\/Users\/me\/Library\/Logs\/CoreSimulator\/99DBFF41-0622-4A73-9004-E9F58F3DE4A9",
        "udid" : "99DBFF41-0622-4A73-9004-E9F58F3DE4A9",
        "isAvailable" : true,
        "deviceTypeIdentifier" : "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro",
        "state" : "Shutdown",
        "name" : "spike"
      }
    ],
    "com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4" : [ ]
  }
}
```
- `state` strings seen: `Shutdown`, `Booted`, `Shutting Down`. `dataPathSize` is bytes.
- This Mac has two runtimes both named "iOS 27.2"; always pass the full runtime identifier. `…iOS-27-2-iPhone19-4` supports only iPhone Duo.

### `<set>/<UDID>/device.plist`
```
"deviceType" => "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"
"isDeleted" => false
"isEphemeral" => false
"lastUsedAt" => 2026-12-10 23:42:24 +0000      (absent until first boot)
"name" => "spike"
"runtime" => "com.apple.CoreSimulator.SimRuntime.iOS-27-2"
"runtimePolicy" => "System"
"state" => 1                                    (1 = Shutdown, 3 = Booted; stays 3 during "Shutting Down")
"UDID" => "99DBFF41-0622-4A73-9004-E9F58F3DE4A9"
```

### Finding a simulator's processes
```
launchd_sim /private/tmp/…/set/<UDID>/data/var/run/launchd_bootstrap.plist      (ppid 1)
LP=$(pgrep -f "launchd_sim .*<UDID>")           # exactly one per booted device
descendants: recurse `pgrep -P`                  # only launchd_sim carries the UDID in argv
memory: sum of `top -l 1 -stats pid,mem` over those pids; `footprint <pids>` "Summary Footprint" agreed within 2% (2442 vs 2475 MB)
```
Host-side helpers that appear per booted device and exit on shutdown: `CoreSimulatorBridge`, `SimRenderServer`, 3× `SimMetalHost`. Shared and persistent: `SimAudioProcessorService`, `SimStreamProcessorService`, `SimulatorTrampoline`, `simdiskimaged`, `com.apple.CoreSimulator.CoreSimulatorService`.

`data/var/run/launchd_bootstrap.plist` (written at boot) carries `SIMULATOR_LOG_ROOT`, `SIMULATOR_DEVICE_NAME`, `SIMULATOR_HOST_HOME`, `IPHONE_SHARED_RESOURCES_DIRECTORY`, `DYLD_SHARED_CACHE_DIR`, `SIMULATOR_BOOT_TIME`. `simctl getenv <udid> SIMULATOR_UDID|HOME|TMPDIR|SIMULATOR_LOG_ROOT` work.

### `bootstatus -b` output (first boot)
```
Monitoring boot status for spike (99DBFF41-…).
[…] Status=1, isTerminal=NO, Elapsed=00:01.   Waiting on BackBoard
[…] Status=2, isTerminal=NO, Elapsed=00:02.   Waiting on Data Migration
        Reason:Running plugin com.apple.-0LaunchServicesMigrator (00LaunchServicesMigrator.migrator, user-agnostic)
        Migration Elapsed:00:17 seconds
[…] Status=4294967295, isTerminal=YES, Elapsed=00:20.   Finished
```

### Crash-report attribution (`~/Library/Logs/DiagnosticReports/<proc>-<date>.ips`)
Line 1 is a JSON header with `"platform":7`; the body contains, for processes parented by `launchd_sim`:
```
"parentProc" : "launchd_sim",
"parentPid" : 4523,
"coalitionName" : "com.apple.CoreSimulator.SimDevice.99DBFF41-0622-4A73-9004-E9F58F3DE4A9",
```

### App data package
- Export layout produced by copying the container: `<name>.xcappdata/AppData/{.com.apple.mobile_container_manager.metadata.plist,Documents,Library,SystemData,tmp}`.
- `install_app_data` validation messages, in order: needs `AppDataInfo.plist` at the package root and an `AppData` directory ("AppDataInfo.plist exists = 0, AppData exists = 1, AppData is directory = 1"); with an empty plist: "corresponds to an app that isn't currently installed"; with `CFBundleIdentifier` set: container-manager error 55.

### Ledger entry `[INFERENCE: proposed shape, fields are the facts SimRex needs at delete time]`
```json
{ "udid": "…", "name": "…", "set": "/abs/realpath/set", "deviceType": "…", "runtime": "…",
  "state": "spare|leased|kept|archived|deleting", "policy": "ephemeral|keep",
  "createdAt": "…", "launchdSim": {"pid": 4523, "startedAt": "…"},
  "paths": ["/private/var/tmp/com.apple.CoreSimulator.SimDevice.<UDID>",
            "/private/tmp/com.apple.CoreSimulator.SimDevice.<UDID>",
            "~/Library/Logs/CoreSimulator/<UDID>",
            "/private/var/tmp/com.apple.launchd.Cs3jFaZNZZ", "…jxrqr68jGP", "…U5TPeAjr7m",
            "<home>/snapshots/<UDID>", "<home>/run/<UDID>.sock"] }
```
The three `com.apple.launchd.*` paths must be captured at every boot; they cannot be attributed afterwards.

### Audit procedure (0.2–0.4 s per pass, measured)
```
for p in "$SET/$U" /private/var/tmp/com.apple.CoreSimulator.SimDevice.$U /private/tmp/com.apple.CoreSimulator.SimDevice.$U ~/Library/Logs/CoreSimulator/$U; do [ -e "$p" ] && echo "$p"; done
find /private/var/tmp /private/tmp "${TMPDIR%/}" ~/Library/Logs ~/Library/Caches ~/Library/Preferences "~/Library/Saved Application State" -maxdepth 3 -name "*$U*"
find ~/Library/Developer \( -name DerivedData -o -name CoreDevice -o -name data \) -prune -o -maxdepth 4 -name "*$U*" -print
grep -l "SimDevice\.$U" ~/Library/Logs/DiagnosticReports/*.ips
pgrep -f "$U"
every path in the ledger entry: must not exist
```
Run, wait 2 s, run again. Any output is a leftover. Also scan `$SET` for folders without `device.plist` (ghosts) and report them under `simrex gc`.

## Footprint table (definitive for Xcode 27.2)

Method: marker file, then `find <roots> -newer marker`, `find -name '*UDID*'`, `grep -rl UDID` over plist/text roots, and `lsof` on all ~300 simulator processes. Snapshots: after create, after first boot, after 10 min idle, after shutdown, after delete. Roots: the set, `/private/var/tmp`, `/private/tmp`, `$TMPDIR` and its sibling `C/`, `~/Library/{Logs,Developer,Caches,Saved Application State,Preferences,Application Support,Containers,Group Containers}`, `/Library/Developer/CoreSimulator`, `/Library/Logs`, `/private/var/run`.

| # | Path pattern | Created when | Holds | Removed by `simctl delete` | Safe to sweep |
|---|---|---|---|---|---|
| 1 | `<set>/<UDID>/` (`device.plist`, `data/`) | create (18 MB, 91 entries) | Everything in-simulator. 193–364 MB slim after first boot; 335 MB stock at boot, 2.2–2.5 GB after 10 min idle | **yes** | n/a |
| 1b | `<set>/<UDID>/datacom.apple.modelcatalog/tokenStore/<host UUID>` | first boot (stock) | A path-join bug; sits beside `data/` | yes | n/a |
| 2 | `/private/var/tmp/com.apple.CoreSimulator.SimDevice.<UDID>/` | first boot (or by SimRex when seeding) | `launchd.log` (+`.1`,`.2` rotations per boot; 1.9 MB after 1 min, 3.1 MB after 10 min stock), `syslogsock`, `disabled.plist` (runtime writes 17 `false` entries about 2 min after boot) | **no** | yes, by UDID |
| 3 | `~/Library/Logs/CoreSimulator/<UDID>/` | first boot | `system.log`, `asl/`, `CrashReporter/`, `MobileInstallation/`, `AppConduit/`, `com.apple.assetsd/`, `com.apple.itunesstored/`; 96–128 KB | **no** | yes, by UDID |
| 4 | `/private/var/tmp/com.apple.launchd.<10 random chars>/` ×3 per **boot** | every boot | one socket each: `com.apple.webinspectord_sim.socket`, `com.apple.testmanagerd.unix-domain.socket`, `com.apple.testmanagerd.remote-automation.uds` | **no**; not removed by shutdown either | yes, but only those recorded from `lsof -p <launchd_sim>` while booted |
| 5 | `/private/tmp/com.apple.CoreSimulator.SimDevice.<UDID>/disabled.plist` | only by `simctl boot --disabledJob/--enabledJob` | a store launchd_sim never reads | **no** | yes, by UDID |
| 6 | `~/Library/Logs/DiagnosticReports/<proc>-<timestamp>.ips` | whenever a simulator daemon crashes (stock: dozens in 10 min; `intelligencetasksd` every 10 s) | crash report; only some carry the UDID (`coalitionName`) | **no** | yes, when `coalitionName` matches the UDID; the rest cannot be attributed |
| 7 | `~/Library/Logs/CoreSimulator/CoreSimulator.log` | shared | lines mentioning the UDID | no | **no** (shared, rotates) |
| 8 | `~/Library/Preferences/com.apple.CoreSimulator.plist` | shared | `SimUsageTracker.*` timestamps, no UDID | no | no |
| 9 | `/Library/Developer/CoreSimulator/Images/images.plist` | shared | runtime last-used | no | no |
| 10 | `$TMPDIR/../C/com.apple.CoreSimulator.SimRenderingServices.{SimMetalHost,SimRenderServer}/com.apple.metal/…`, `…/C/com.apple.metal/…` | boot | Metal shader caches, no UDID | no | no (shared cache) |
| 11 | `~/Library/Application Support/CrashReporter/<proc>_<host UUID>.plist` | daemon crash | one `Date` key | no | no (shared) |
| 12 | `/private/var/tmp/com.apple.WorkflowKit.BackgroundShortcutRunner` and similar daemon-named folders | by simulator daemons | not UDID-keyed, pre-existing names | no | no |

Nothing UDID-keyed appeared in `$TMPDIR`, `~/Library/Caches`, `~/Library/Saved Application State`, `~/Library/Developer`, `~/Library/Containers`, `/Library/Developer/CoreSimulator` or `/private/var/run`. Rows owned by other engines (`$TMPDIR/idb-sfb-v6/<id>.sock.lock`, `~/Library/Caches/simhost/`) were seen from peer spikes and belong to those slices.

This Mac currently holds 354 orphaned row-4 folders, none held by a live `launchd_sim`. `simrex gc` rule: a `/private/var/tmp/com.apple.launchd.*` folder owned by the user whose sockets no running `launchd_sim` has open (`lsof`) is an orphan.

## Measured

All with wall-clock around the command (`perl Time::HiRes`). `boot` = `simctl boot` + `simctl bootstatus -b`.

| Step | Result | Command / condition |
|---|---|---|
| create | 0.20–0.25 s, 18 MB | `simctl --set S create …` |
| first boot, stock | 20.4 s (load ~30), 13.3 s (load ~10) | boot returns in 0.3–0.6 s |
| first boot, slim (173 labels seeded) | 12.3 s, 16.4 s (load ~30); 10.35 s, 10.30 s (load ~10) | 4 samples |
| second and later boots | 1.29–1.38 s typical, 2.09 s worst, n=9 | same device, stock or slim |
| clone of 2.3 GB booted device | 2.5–2.9 s (n=7), 1.4 s for a 0.3 GB one | `simctl --set S clone U name` |
| clone disk cost | +9 MB and +10 MB `df` delta for 2.3 GB / 19,485 entries | `df -k /private/tmp` before/after, quiet machine |
| clone across sets | works, 2.5 s | `simctl --set A clone U name B` |
| first boot of a clone | 1.28–1.33 s (no data migration runs) | |
| shutdown | 0.17–0.69 s when idle > 1 min; 3.1–3.2 s within ~30 s of boot | `launchd_sim` gone at return every time |
| delete | 0.09–0.11 s shut down; 3.15 s booted | |
| erase | 0.23 s, back to 18 MB; name and `disabled.plist` survive; next boot is a first boot again | |
| rename | 0.09 s | |
| seed `disabled.plist` (173 keys) | 0.007 s | shell write + rename |
| `cp -cR` device folder (2.3 GB) | 1.96 s | APFS clone copy |
| restore `data/` in place | 2.25 s `rm -rf` + 2.23 s `cp -cR`, then boot 1.31 s | |
| `simctl install` tiny app | 3.9 s first time | `launch` 0.35 s |
| audit pass | 0.21–0.39 s | script above |
| `dyld_shared_cache update <runtime>` | 0.10 s, "dyld shared cache is usable at path: '/Library/Developer/CoreSimulator/Caches/dyld/26B131/com.apple.CoreSimulator.SimRuntime.iOS-27-2.24B8117/'" | |

Process count and memory (descendants of `launchd_sim`, `top -l 1 -stats pid,mem` summed):

| Time after `bootstatus` | Stock | Slim (173 labels) |
|---|---|---|
| +3 s | 114–142 procs, 3.6–5.4 GB | 61–70 procs, 1.87–2.31 GB |
| +30 s (fresh first boot) | — | 82 procs, 2.62 GB |
| +60 s | 215 procs, 9.08 GB | 76 procs, 2.48 GB |
| +5 min | 216 procs, 9.12 GB | 76 procs, 2.48 GB |
| +10 min (first-boot device) | 302 procs, 13.3 GB | — |

ServicesSpec reports this macOS build has a shared-cache defect that inflates absolute memory about 4×; the stock-to-slim ratio (about 3.7×) is the usable number.

Cleanup: done. Every device in my five scratch sets was deleted with `simctl --set … delete`; for all 20+ UDIDs I created I removed `/private/var/tmp/com.apple.CoreSimulator.SimDevice.<UDID>`, `/private/tmp/com.apple.CoreSimulator.SimDevice.<UDID>`, `~/Library/Logs/CoreSimulator/<UDID>` and the `.ips` files carrying their `coalitionName`; removed nine `com.apple.launchd.*` socket folders I had recorded; removed `/tmp/simrex-spike-lifecycle`. Checked by: comparing `ls` of `/private/var/tmp`, `/private/tmp` and `~/Library/Logs/CoreSimulator` against listings taken before the first create (no new `SimDevice` or UDID entries), a per-UDID search of those roots plus DiagnosticReports plus `pgrep` (0 hits), and `xcrun simctl list devices` (0 of my UDIDs). The default device set was never touched.

Not cleaned, stated plainly:
- About 60 `/private/var/tmp/com.apple.launchd.*` socket folders from my other boots (3 per boot) were not recorded at the time and cannot be told apart from peers' or older ones, so I left them. They are empty-socket folders.
- `.ips` crash reports from my simulators that carry no UDID were left for the same reason.
- `simctl runtime dyld_shared_cache update` created root-owned `/Library/Developer/CoreSimulator/Caches/dyld/26B131/{inc,com.apple.CoreSimulator.SimRuntime.iOS-27-2.24B8117/}` (two small log files). I cannot remove root-owned files; they are harmless, and are the path `DYLD_SHARED_CACHE_DIR` already pointed at.

## Gotchas
- **Clones share data with their source** (D3). Never clone a device that has booted unless `data/var/db/lsd/*` is wiped, and treat even that as experimental.
- **Ghost folders** (`<set>/<UDID>/data/…` without `device.plist`) are made by a clone booting after its source was deleted. `simctl` does not list them; `gc` must.
- `simctl boot --disabledJob=<label>` is broken on Xcode 27.2: it writes `/private/tmp/com.apple.CoreSimulator.SimDevice.<UDID>/disabled.plist`, `launchd_sim` reads `/private/var/tmp/…`, and the job (chronod) still ran. It also adds leftover row 5.
- `disabled.plist` is not copied by clone and survives `erase` and `delete`. Seed it only while the device is shut down.
- Three socket folders leak per boot (row 4), keyed by nothing. Record them from `lsof` right after boot.
- A stock simulator crash-loops several daemons and fills the host's `~/Library/Logs/DiagnosticReports` (about 100 `.ips` in 10 min here). Slim profiles should disable the offenders (`intelligencetasksd`, `AppIntentsLiveEntityService`, `SettingsSearchReindexService`, `siriactionsd`, `chronod`…); list is the services slice's call.
- Stock devices grow from 335 MB to 2.2–2.5 GB within minutes (MobileAsset downloads); slim ones stayed at 274–364 MB.
- CoreSimulatorService caches sets by path: hand-added device folders are invisible, hand-removed ones stay listed, and a set directory removed and recreated at the same path is not rescanned. A renamed set path is scanned fresh.
- Reinstalling an app with `simctl install` gave it a new data-container UUID (`A43E…` → `AE04…`); always re-query `get_app_container`, never cache the path.
- Shutdown takes 3.1–3.2 s if issued within about 30 s of boot, 0.2–0.7 s later. Budget for the slower case.
- `/tmp` is reported as `/private/tmp` everywhere; `launchd_sim` argv uses the resolved path.
- `find` under `~/Library/Developer/CoreDevice/DeviceFS` took 31 s (mounted physical device) and `/private/var/run/com.apple.security.cryptexd` holds 1.6 M runtime files; prune both in any scan.
- iOS 27 apps without a scene manifest crash at launch (`EXC_BREAKPOINT`); any SimRex test fixture app needs `UIApplicationSceneManifest`.

## Open
- **`simctl install_app_data`**: always failed with `domain=com.apple.containermanager, code=55 … Could not get the existing data container location for the app`, on a stock clone and on a slim device, app installed and launched, package = `AppData/` + `AppDataInfo.plist{CFBundleIdentifier}`. I could not tell whether the plist needs more keys or the command is broken for custom sets, and testing in the default set was off limits. Direct container copy is the working path.
- **Clone + lsd wipe long-term safety**: app containers were correct, but 101 symlinks and about 190 files still reference the source. Whether any of them causes writes into the source under a slim profile over hours was not tested.
- **Spare warm-up at background priority**: the simulator's processes are spawned by CoreSimulatorService, so `taskpolicy` on `simctl` will not throttle them `[INFERENCE]`. The 10–16 s refill ran at full priority in all measurements.
- **How long to let a spare run before shutdown**: shut down right at `bootstatus` gave 1.3 s second boots (n=3). Whether deferred first-boot work makes the first minute of the leased simulator slower was not measured.
- **Time from `bootstatus` to first successful `simctl launch`** was not isolated (one install + launch succeeded immediately after `bootstatus`).
- **Other device types and the Duo runtime** were not booted; all numbers are iPhone 18 Pro on iOS-27-2.
- **Attribution of UDID-less `.ips` files and unrecorded `com.apple.launchd.*` folders** is impossible after the fact; only recording at boot (sockets) and slimming (crashes) avoid them.
