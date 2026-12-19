# AppScope

<img src="branding/wordmark-light.png" alt="AppScope" width="380">

**AES256Afro** · Process inspector for macOS platform engineers. See [PLAN.md](PLAN.md) for the full design and milestones, and [ui-mockup.html](ui-mockup.html) for the planned app UI.

**Status:** M0–M8 done (M7, the privileged helper, needs a signed build; see below). The `appscope` command (`list`, `profile`, `logs`, `bundle`, `snapshot`, `run`, `check`, `export-config`, `install`, `watch`, `config`, `tui`) and the AppScope app work; the privileged helper and release packaging are next (`docs/ROADMAP.md`).

## Screenshots

Not included in this package. Build the app and run `scripts/take-screenshots.sh` to generate a fresh set in `screenshots/` (filter the process list first; screenshots show your account name and running processes). Branding (icon, wordmarks, colors, usage rules): [branding/](branding/BRANDING.md).

## Build

Requires macOS 13+ and Swift 5.9+ (Xcode or the Command Line Tools). No third-party dependencies.

```bash
make release        # or: swift build -c release
make test           # works with Xcode or just the Command Line Tools
sudo make install   # copies appscope to /usr/local/bin
```

## The app: AppScope.app

```bash
make app        # builds build/AppScope.app (ad-hoc signed; Developer ID signing comes with the release milestone)
make run-app    # builds and opens it
```

The window follows [ui-mockup.html](ui-mockup.html): a brand bar, a live process list (filter, sort by name, PID, CPU or memory from a column header, the Sort button or View › Sort By (⌥⌘1 to ⌥⌘4, again to flip; kept between launches), Keep Rows in Place (⌥⌘L) to stop rows moving while CPU and memory keep updating, rows that hold still while the pointer is over the list, "My Processes", a health dot for every process you've inspected, and Group by App, ⌥⌘G, which puts each app's helpers under one row marked as the app, each labeled by role: renderer, GPU, network, XPC service, login item, child process), and for the selected process:

| Tab | What it shows |
|---|---|
| Overview | Identity, installation (receipt, Homebrew, download, managed prefs, launchd job), code signature, live resources; Copy / Export… |
| Output | Live merged logs (unified log, stdout/stderr, log files, crash reports): level filter, search/regex, per-source chips, hide Apple frameworks, Pause, Copy, Export… (.txt/.json/.ndjson/.zip), **Save to Evidence Folder** |
| Dependencies | Every linked library, type, what needs it, missing ones first |
| Logs & Files | Log files, folders, preferences, containers, launchd plist, crash reports, with Open and Show in Finder |
| Network | Listening ports and connections |
| Health | Built-in checks (signature, notarization, hardened runtime, running copy, libraries, location/translocation, Rosetta, launchd job, recent crashes), then the app's **check profile** results; **Create Profile from This Process** when it has none, **Edit**, **Re-run** |
| Processes | Every process the app runs and how they connect: the app's own process on top, its helpers by role under it with CPU and memory per role, and a list of each one with what it does and what started it. On a helper it says which process is the app (the one Export Configuration works on) and selects it |

**Snapshot** (⌘S) saves the selected process; **Snapshot Frontmost App** (⇧⌘S) counts down 3 seconds so you can switch to the app you want. Both write the same evidence folder and zip as `appscope snapshot`. **Export Configuration…** (⇧⌘E, on Overview) exports the selected app's setup for Jamf or Intune; **Install & Monitor…** (⌥⌘I) installs a .pkg/.dmg/.zip while recording every change; **Watch for Installs** (⌥⌘W) reports installs AppScope didn't start. **Run All Checks** (⇧⌘K) runs every check profile, like `appscope check`, and exports the results as JUnit XML, JSON or text. **Settings** (⌘,) has three tabs: **General** (captures and checks folders), **Branding** (name, owner, label, brand and accent colors, logo, with a live preview) and **Appearance** (System, Light or Dark). The same settings are available as `appscope config` keys and through MDM; see [branding/BRANDING.md](branding/BRANDING.md#changing-the-branding). The app isn't sandboxed: it needs to read other processes and run `lsof`, `log`, `pkgutil` and `launchctl`.

Hover descriptions appear after 0.25 s and stay until you move away. The window is built so live updates (the 2-second list refresh, live stats, streaming log lines) redraw only the views that show them; anything else redrawing would dismiss the tooltip under the pointer.

Diagnostics (launch arguments, off by default):

```bash
build/AppScope.app/Contents/MacOS/AppScope -AppScopeDebugRenders YES -AppScopeSelect <pid> -AppScopeTab output
```

`-AppScopeDebugRenders YES` prints every 5 s how often each part of the window redrew; `-AppScopeSelect` opens with a process selected and `-AppScopeTab` on a given tab, for checks without clicking.

## `appscope list`

```bash
appscope list                       # all processes, busiest first
appscope list -n 20 --sort mem      # top 20 by memory
appscope list -f zoom               # match name, path, bundle ID, user, or exact PID
appscope list --mine --tree         # your processes as a parent/child tree
appscope list -t -f "Claude Helper" # tree of matches plus the processes that launched them
appscope list --by-app -f Slack     # one row per app, its helpers under it with their roles
appscope list --watch --every 1     # live refresh, like top
appscope list --json > procs.json   # every field, for scripts
sudo appscope list                  # CPU/memory for root and system processes too
```

| Column | Meaning |
|---|---|
| CPU% | Percent of one core over the sample window (can exceed 100, like Activity Monitor) |
| MEM | Physical footprint (Activity Monitor's "Memory"), falling back to resident size |
| THR | Thread count |
| NAME | `[Rosetta]` marks Intel binaries running under translation |

`-` means macOS denied that detail. Without `sudo`, root and system processes show their path and owner but not CPU or memory.

## Privileged helper

Root daemons and other users' processes show no CPU, memory, arguments, open files or sockets to a normal user. A Developer ID signed AppScope.app carries a small launchd daemon, `appscope-helper`, that reads those as root. Turn it on in AppScope › Settings › General › Privileged helper, then approve AppScope under "Allow in the Background" in System Settings › General › Login Items & Extensions (the button opens it). The `appscope` command inside the app (`AppScope.app/Contents/Helpers/appscope`) uses it too.

The helper answers only code signed by the same team as AppScope.app, returns task counters, arguments and working directory, `lsof` for given PIDs and `launchctl print system/<label>`, and nothing else: no environment, no other commands. It exits after two idle minutes; launchd starts it again on the next request. Build a signed copy with `make app SIGN_IDENTITY="Developer ID Application: <name> (<team>)"`; an ad-hoc build shows the helper as not available.

## `appscope tui`

A full-screen process list for SSH sessions and terminals without a GUI: arrows (or `j`/`k`) move, `/` filters, `s` changes the sort and `r` reverses it, `m` shows only your processes. Enter opens the selected process's install profile; `l` its last 10 minutes of logs (unified log, stdout/stderr files, log files, crash reports). Esc goes back, `q` or Ctrl-C quits and restores the terminal. `--sort`, `--filter`, `--mine` and `--every <sec>` set where it starts. The list refreshes every 2 seconds and keeps the selection on its process when the order changes.

## `appscope profile`

```bash
appscope profile 1757                     # by PID
appscope profile inSync                   # by name or bundle ID (picks the app's main process)
appscope profile --path "/Applications/Self Service.app"   # installed app, running or not
appscope profile Outlook --all-deps       # every library, including system and indirect ones
appscope profile Claude --json > claude.json
sudo appscope profile <pid>               # arguments, open files and sockets of root processes
```

| Section | What it shows |
|---|---|
| Identity | Executable, bundle, architecture (and Rosetta), user, parent, start time, CPU/memory, arguments, working dir |
| Installation | Part of macOS / App Store / Homebrew / `.pkg` receipt / downloaded (quarantine: which app, when, from where) / unknown; translocation; managed preferences |
| Code signature | Valid or not, signer type (Apple, App Store, Developer ID, ad-hoc…), Team ID, notarization, hardened runtime, entitlements, and whether the running copy still matches its signature |
| Dependencies | Every linked library resolved the way dyld does (`@rpath`, `@executable_path`, `@loader_path`), walked through bundled and third-party libraries; anything missing is flagged with what needs it |
| launchd | The job (plist) that launches this executable, its domain, live state and PID, RunAtLoad/KeepAlive, last exit |
| Network | Listening ports and connections |
| Logs & files | Where stdout/stderr go, open log files, launchd log paths, log folders, preferences, App Support, containers, caches, crash reports |

Package receipts are matched three ways: `pkgutil --file-info`, then the receipt database by package contents (catches apps that updated themselves), then packages that installed to a staging folder and were moved (Microsoft AutoUpdate).

## `appscope logs`

```bash
appscope logs Claude                          # last 10 minutes, everything merged in time order
appscope logs Claude --since 3h -l error      # errors and crashes only
appscope logs inSync -f                       # follow live (Ctrl-C to stop)
appscope logs 912 -f --source files           # just its log files and stdout/stderr
appscope logs Claude --no-apple -g "gateway"  # hide Apple framework chatter, grep the rest
appscope logs Claude --by-name --since 1d     # include earlier instances (before a crash/restart)
appscope logs Claude --since 1h --json > claude-logs.ndjson
appscope logs Claude --sources                # just show what would be read
```

| Source | Tag | How |
|---|---|---|
| Unified log (os_log, NSLog, Logger) | `unified` | `/usr/bin/log show` / `log stream`, filtered by PID (or name with `--by-name`) |
| stdout / stderr redirected to files | `stdout`, `stderr` | `lsof` fd 1 and 2 |
| launchd `StandardOutPath` / `StandardErrorPath` | `launchd:out`, `launchd:err` | the job plist |
| Log files it has open **for writing** | file name | `lsof` (files it only reads, e.g. a backup agent scanning other apps, are ignored) |
| Recently written logs in its log folders | file name | `~/Library/Logs/<app>`, `/Library/Logs/<app>` |
| Crash, hang and resource reports | `crash` | `DiagnosticReports`, summarized (exception, signal, termination reason, PID) |

Timestamps and levels for plain-text files are inferred from common formats (ISO-8601, syslog, nginx/Apache access logs, `[error]`, `level=warn`, HTTP 4xx/5xx). Lines with no timestamp are marked `~`. Indented continuation lines (stack traces) fold into the entry above. With `--follow`, files are tailed through truncation and rotation, new log files and crash reports are picked up, and the command ends 30 seconds after the process exits so a crash report can still arrive.

If output goes to a terminal (`/dev/ttys…`), earlier output there can't be read back; `appscope run` (M4) will capture it from launch.

The unified log needs `/usr/bin/log`, which refuses to run inside some sandboxes and may need an admin account; the other sources still work and the problem is reported.

## `appscope check`: per-app check profiles

A check profile is a small YAML file that says what "installed and running correctly" means for
one app. `expect:` lines fail the check; `prefer:` lines only warn. Keep a folder of them in git
and point every Mac at it with `appscope config checks-dir` or MDM (`CheckProfilesDirectory`).

```yaml
name: Druva inSync
match:
  bundle_id: com.druva.inSync      # or name: <process>, or path: /Applications/X.app
expect:
  running: true
  version: ">= 8.1"
  team_id: JN6HK3RMAP
  notarized: true
  installed_by: package
  launchd: { label: com.druva.inSyncAgent, running: true }
  listening: [7010]
prefer:
  no_crashes_within: 24h
  max_memory: 1G
```

```bash
appscope check --init "Druva inSync" --write   # a profile from a known-good install, to review
appscope check                                 # every profile in the checks folder
appscope check druva-insync --junit out.xml    # one profile, plus JUnit XML for CI
appscope check 812                             # one process: built-in checks + matching profiles
appscope check --lint                          # validate profiles (line-numbered errors, typo hints)
appscope check --keys                          # every check a profile can use
```

Exit status: **0** passed (warnings allowed; `--strict` fails them too), **1** a check failed,
**2** a profile couldn't be read, there are none, or the process to check doesn't exist (a profile that can't be read makes the whole run 2, even when another profile failed), **64** usage error. A required (`expect:`) check that can't be evaluated, such as notarization of an ad-hoc signed app or sockets of a root daemon without sudo, fails with "couldn't check"; under `prefer:` it is informational. `--json` prints a
machine-readable report. When the app isn't running, profiles are checked against its installed
copy (found by path or by Launch Services for the bundle ID), and checks that need a process
(ports, memory, CPU) show as not checked rather than failing. A profile's check replaces the
built-in one on the same topic (for example `notarized`), and `skip: [hardened]` drops built-ins.
See [checks/](checks/) for a template with every key and two examples.

## Deploying an app's setup: `appscope export-config`

Exports what a working install looks like so other Macs can get the same setup, and checks afterwards that they did. Every export includes `guide.html`, which explains each file for that app: what it holds, what it is for, what it can't do, and the steps for Jamf Pro, Intune, another MDM or no MDM. [docs/guide/index.html](docs/guide/index.html) is the interactive one-page guide: why use AppScope, the six steps on real screenshots (Next or the arrow keys walk through them, for presenting), and four tasks that drive a working copy of the window. `--no-guide` skips `guide.html` (README.txt is still written).

The AppScope guide (**Help › AppScope Guide** in the app, `appscope guide --open` in a terminal) covers the whole tool: what each export choice is for, how seven kinds of apps (native, Electron, App Store, security agents, video apps, menu bar agents, command-line tools) export and deploy with Jamf Pro and Intune, a worked example, and signing (profile, package, notarization) with the links to get each certificate. In Export Configuration the ⓘ beside each section shows the same help with links to the Jamf, Intune and Apple documentation.

```bash
appscope export-config Claude --list                       # what was found, and what would be exported
appscope export-config Claude                              # write everything to <captures>/Claude/Deploy/<date_time>/
appscope export-config Claude --pkg                        # also an installer package for every user of each Mac
appscope export-config Claude --pkg --with-app             # ...with this Mac's copy of the app in it
appscope export-config Zoom --set-once --privacy desktop,documents --mobileconfig zoom.mobileconfig
```

| File | What it's for |
|---|---|
| `<bundle-id>.mobileconfig` | Configuration profile: the app's preferences (managed, or `--set-once` so users can change them), plus a **privacy (PPPC)** payload pinned to its code signature, **managed login items** for its launchd jobs (and the package's login agent), a **system-extension** policy if it ships one, and optionally **notifications**. Upload to Jamf (Configuration Profiles › Upload) or Intune (Templates › Custom). Unsigned unless `--sign <identity>`; Jamf and Intune sign on delivery. |
| `<bundle-id>.plist` | The preferences alone: Jamf "Application & Custom Settings", Intune "Preference file", or `defaults import`. |
| `apply-settings.sh` | Settings a profile **can't** set because the app keeps them in files (JSON, YAML, INI…), common for Electron apps such as Claude, plus the preferences as the user's own values. Run as root from a Jamf policy (it understands Jamf's arguments; parameter 4 may be `--once`) or an Intune shell script; it re-runs itself as the user. JSON is deep-merged into the target's file, so its other keys and its own secrets stay. Paths in the source user's home folder are written as each target user's home. `--once` skips users it already ran for. |
| `<App>-settings-<export>.pkg` | With `--pkg`: installs `apply-settings.sh` and a login agent, so the user logged in now gets the setup at once and every other user at their first login; `uninstall.sh` beside it removes both. `--with-app` adds this Mac's copy of the app (check the vendor's license). Signed with a Developer ID Installer identity when one is in the keychain or given with `--pkg-sign`; unsigned works for Jamf and Intune's "macOS app (PKG)" type, while Intune's line-of-business type needs it signed ([create the certificate](https://developer.apple.com/account/resources/certificates/add)). |
| `jamf-extension-attribute.sh`, `intune-custom-attribute.sh` | Check scripts for every target Mac, needing nothing but macOS: app present at the same path, bundle ID, version at least the exported one, signature and team, notarization, profile installed, preferences as the user sees them, config files present. Print `PASS`, `NOT INSTALLED`, or `FAIL:` and what differs. |
| `check-profile.yaml` | An `appscope check` profile for the same install, for Macs that have AppScope. |
| `guide.html`, `README.txt`, `deploy-plan.json` | The guide (skip it with `--no-guide`), the same as text, and everything found (secrets blanked, home folder shown as `~`). |

What's left out by default: values that look like secrets (tokens, passwords, keys: `--include-secrets` to keep them), per-Mac state (window positions, timestamps, device names, install IDs, account and device IDs, temporary folders, PIDs), preferences that name this user's home folder (a profile can't rewrite them per user), keys macOS frameworks write (`NS…`, `Apple…`, Sparkle's `SU…`), and config files the app rewrites while it runs (`last-run-marks.json`, downloads in progress, temp lists: the list shows the reason). `--add`, `--only` and `--skip` change the preference choice, `--add-file` and `--skip-file` the files. Privacy services come from the app's usage descriptions (Desktop, Documents, Downloads, Calendar…). MDM can't grant Camera or Microphone (only deny), and can only let standard users approve Screen Recording, so those are off unless you ask. In the app, **Export Configuration…** shows the same choices as checkboxes, explains each output before you write it, offers the package, and opens `guide.html` afterwards.

## Install monitoring: `appscope install` and `appscope watch`

```bash
appscope install --preflight ~/Downloads/Vendor.pkg   # signature, notarization, Gatekeeper, components, scripts; installs nothing
sudo appscope install ~/Downloads/Vendor.pkg           # installer -pkg, recorded
appscope install ~/Downloads/Vendor.dmg                # mounts it; installs the .pkg inside (Installer.app) or copies the .app
appscope watch                                         # report installs AppScope didn't start (Self Service, MDM, drag-installs)
```

An install takes a **before** snapshot (package receipts, apps, launchd jobs, privileged helpers, CLI tools, kernel and system extensions, configuration profiles, loaded jobs, preference files), records every file change while it runs (FSEvents), waits for post-install work, takes an **after** snapshot, and writes `<captures>/<app>/Install/<date_time>/`:

- `report.html` / `report.txt` / `report.json`: the preflight, what changed, each installed app's signature, architectures, libraries, launchd job and health checks
- `files-changed.txt`: every file created, changed or removed, grouped by app or folder. FSEvents can't say which process wrote a file, so changes that don't match the install's apps, packages, bundle IDs or vendor are listed separately as other activity during the install.
- `install.log`: the installer's lines from `/var/log/install.log`
- `scripts/`: the package's pre/postinstall scripts, for review
- `apps/<App>/`: the same files as `export-config` for each installed app (.mobileconfig, .plist, deploy script, check profile), and `check-profiles/`

Without root, packages install through Installer.app (you authenticate there) and some system locations can't be read; the report says so. `scripts/make-test-installers.sh` builds a harmless sample .pkg and .dmg to try this with, and `scripts/remove-test-installs.sh` removes what they install.

## Evidence: `bundle`, `snapshot`, `run`, and exports

Evidence is not redacted: a bundle holds the process's arguments (`profile.json`), launchd plists (which can carry `EnvironmentVariables`), raw log tails, usernames, host names and paths. Only `export-config` blanks secrets. Read a bundle before sharing it outside your team.

Everything is saved under the **captures directory**, in a folder per app (the outermost `.app`, so `Claude Helper (Renderer)` goes in `Claude/`), one timestamped folder per capture, plus a `.zip` of it:

```
<captures dir>/<app>/<yyyy-MM-dd_HHmmss>/      and  <yyyy-MM-dd_HHmmss>.zip
  summary.txt  profile.json  logs.txt  logs.ndjson  files/  crash-reports/  config/  manifest.json
```

`manifest.json` records the tool (with `AppScope.productName` / `organization`), host, macOS build, user, target, time window, the appscope command line, and every file's size and SHA-256. Zips carry no macOS-only metadata (`._` files, extended attributes).

```bash
appscope snapshot                       # the frontmost app
appscope snapshot --delay 5             # …after giving you 5 s to switch to it
appscope snapshot Outlook               # a named app (same as `bundle`)
appscope bundle inSync --since 2h       # profile + logs + raw logs + crash reports + config
appscope logs Claude --since 1h --save  # logs and crash reports only
appscope logs inSync -f --save          # keep saving until Ctrl-C (or the process exits)
appscope logs Claude -o claude.ndjson   # export: .txt/.log, .json, .ndjson, .zip
appscope profile Claude -o claude.txt   # export: .txt or .json
appscope logs Claude --copy             # to the clipboard (also: profile --copy)
```

### Captures directory

```bash
appscope config captures-dir                     # where captures go, and why
appscope config captures-dir /Volumes/Evidence   # save a new location (relative paths are made absolute)
appscope config captures-dir --reset             # back to ~/AppScope/Captures
```

Order: `--out <dir>` → `$APPSCOPE_CAPTURES` → the saved setting → `~/AppScope/Captures`. The setting is key `CapturesDirectory` in the `com.aes256.appscope` preferences domain (`AppScope.preferencesDomain`), so an MDM configuration profile can set it for every Mac. A managed value can't be changed with `config`.

### `appscope run`: capture output from the start

A running process's past terminal output can't be read back, so `run` starts the command on a pseudo-terminal and records everything while you watch and type normally:

```bash
appscope run -- ./server --port 8080             # Ctrl-C reaches the server as usual
appscope run --name nightly -- ./install.sh      # folder name
echo yes | appscope run -- ./setup               # piped input works (and isn't echoed into the capture)
appscope run --relaunch 4821                     # stop a running process, restart it under capture (asks first)
```

It saves `output.txt` (timestamped, escape codes removed, progress bars collapsed), `output.raw` (exact bytes; `cat` it to replay), `output.ndjson`, the command's unified log, any crash report (matched by PID), and a manifest with the exit status. appscope exits with the command's status (128 + signal if it was killed). If the command won't stop: a second Ctrl-C/SIGTERM kills it, a third stops waiting.

`--relaunch` refuses processes that launchd would restart (KeepAlive jobs) and prints the `launchctl` commands to use instead. stdout and stderr share the terminal, so they're captured together.

## Layout

```
Sources/AppScopeKit/   shared core (CLI and app)
  LibProc.swift         sysctl + libproc wrappers
  ProcessSampler.swift  snapshots + CPU % between samples
  BundleResolver.swift  executable → enclosing .app/.xpc + Info.plist
  ProcessQuery.swift    filtering and sorting
  ProcessTree.swift     parent/child rows
  Formatting.swift      sizes, durations, text table
  Profiler.swift        InstallProfile: combines everything below
  MachO.swift           architectures, linked dylibs, rpaths (headers only)
  Dependencies.swift    dyld-style resolution and the missing-library walk
  CodeSignature.swift   Security framework: validity, signer, notarization, running copy
  InstallSource.swift   pkg receipts, Homebrew, App Store, quarantine, managed prefs
  Launchd.swift         job plist lookup + launchctl print
  OpenFiles.swift       lsof: open files and sockets
  FileLinks.swift       logs, crash reports, prefs, containers
  Shell.swift           runs system tools with a timeout
  LogCollector.swift    picks log sources for a PID; merged history and --follow
  UnifiedLog.swift      log show / log stream (NDJSON)
  FileTailer.swift      file history + tail -F (rotation, truncation, exact hand-off)
  LogLineParser.swift   timestamp and level heuristics, --since parsing
  CrashReports.swift    .ips / .crash / .diag summaries
  LogEvent.swift        event, level, and source types
  Evidence.swift        evidence folder, manifest (SHA-256), zip
  EvidenceContents.swift  standard folder contents (logs, raw files, crash reports, config)
  LogExport.swift       shared text layout, JSON/NDJSON, clipboard
  Settings.swift        saved/managed settings, captures-directory resolution
  HealthChecks.swift    built-in checks
  YAML.swift            the YAML subset check profiles use (no dependencies)
  CheckProfile.swift    check profile format, parsing, validation, version requirements
  CheckRunner.swift     evaluation, finding the app, checks folder, baseline (--init)
  CheckReportFormat.swift  text, JSON, and JUnit XML reports
  PlistValue.swift      Codable property-list values
  AppSettings.swift     an app's preferences and config files, classified (setting / secret / per-Mac state)
  DeployProfile.swift   .mobileconfig (prefs, PPPC, login items, system extensions, notifications), .plist, deploy script
  SystemSnapshot.swift  before/after state of everything installers touch, and the diff
  FileChangeRecorder.swift  FSEvents recording of every file change
  PackagePreflight.swift  pkg/dmg inspection: signature, Gatekeeper, components, BOM, scripts
  InstallSession.swift  guided install, report model, and the passive install watcher
  InstallReportWriter.swift  report folder: HTML, text, JSON, files, scripts, per-app profiles
  PTYSession.swift      forkpty-based command runner
  TerminalText.swift    escape-code stripping, line assembly
  LaunchInfo.swift      argv/env/cwd of a running process (for --relaunch)
  EvidenceBundle.swift  full capture (bundle/snapshot/app "Save to Evidence Folder")
  HealthChecks.swift    built-in pass/warn/fail checks
  ProfileText.swift     text rendering of a profile; Style.swift: ANSI styling
  TUI.swift             `appscope tui` keys, state and screen drawing (the CLI owns the terminal)
  PrivilegedHelper.swift  XPC interface, the helper's service, and the client the rest of the library falls back to
Sources/appscope-helper/  the launchd daemon (root) that exports HelperService
Sources/appscope/      CLI (dependency-free argument parsing)
Sources/AppScopeApp/   SwiftUI app (packaged by `make app` with Packaging/Info.plist)
Tests/AppScopeKitTests Swift Testing suite
```
