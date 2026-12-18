# AppScope — Process Inspector for macOS

**Owner:** Platform Engineering (internal tool).

**Users:** platform engineers checking that applications on a Mac are installed correctly and running correctly.
**Purpose:** a task-manager-style list of processes. Click one to see its live output and logs, copy or export them (or save them to a set folder with one click), and get a full **install profile**: where it lives, how it got there, what it depends on, and where its logs are.

Two ways to use it, built on one shared core:

| Surface | When to use it |
|---|---|
| **AppScope.app** (SwiftUI) | On a desktop, clicking around |
| **`appscope` CLI / TUI** | Over SSH, in scripts, in CI, or when there's no GUI |

---

## 1. What "view its current terminal" can actually mean on macOS

macOS won't let one process read another process's terminal output after the fact. AppScope pulls output from every source it *can* reach and shows them all in one **Output** tab, each line tagged with where it came from:

| Source | How | Notes |
|---|---|---|
| **Unified log** (`os_log`, `NSLog`, most Apple and modern apps) | `log stream --process <pid>` / `OSLogStore` | The richest source for most GUI apps and daemons. Some private fields are redacted unless a logging profile is installed. |
| **stdout/stderr redirected to files** | `lsof -p <pid>` → resolve fd 1 and fd 2 → tail the file | Covers launchd jobs that use `StandardOutPath`/`StandardErrorPath`, `nohup`, and Docker-style redirects. |
| **launchd job output** | `launchctl print gui/<uid>/<label>` or `system/<label>` → read the stdout/stderr paths | Ties a PID back to its LaunchAgent or LaunchDaemon. |
| **Open log files** | `lsof` files whose path or extension looks like a log (`*.log`, `/Logs/`, `/var/log/`) | Catches apps that write their own logs. |
| **Well-known log locations** | `~/Library/Logs/<App>`, `/Library/Logs/<App>`, `/var/log`, `~/Library/Logs/DiagnosticReports` (crashes, hangs) | Matched by bundle ID or executable name. |
| **Attached TTY** (process running in a terminal) | Shows the TTY and the owning terminal app. Past output **can't** be read back. | Offers **"Relaunch under AppScope"**, which restarts the command inside a captured PTY so everything from then on is recorded. |
| **Processes AppScope launched** | Own PTY, full capture | The most reliable option for test runs. |

> Out of scope: DTrace or syscall tracing of `write()`. It needs SIP disabled, which isn't acceptable on managed fleet machines.

**Output actions:** live tail, pause, search/filter (regex), level filter (error/warn/info/debug), **Copy**, **Export** (`.log`, `.txt`, `.json`, `.zip` bundle), and **Save to Evidence Folder**: one click writes to a preset folder (default `~/AppScope/Captures/<app>/<timestamp>/`, configurable, can also be pushed by MDM profile).

---

## 2. The install profile (what you get when you click a process)

**Identity**
- PID, PPID, process tree (parent chain up to launchd), user, start time, uptime, arguments
- Executable path, `.app` bundle path, bundle ID, version, build (from `Info.plist`)
- Architecture (arm64 / x86_64 / running under Rosetta)

**How it was installed**
- **Package receipt:** `pkgutil --file-info <path>` → package ID, version, install date
- **Homebrew:** path is under `/opt/homebrew` or `/usr/local/Cellar` → formula/cask name, version
- **Mac App Store:** has a `_MASReceipt`
- **MDM / managed:** matching profile in `profiles show`, managed prefs in `/Library/Managed Preferences`
- **Drag-install / unknown:** fallback, with quarantine attribute and download source (`xattr com.apple.quarantine`, `kMDItemWhereFroms`)

**Trust and security**
- Code signature: `codesign -dvvv` → Team ID, signing authority, hardened runtime, entitlements
- Gatekeeper / notarization: `spctl -a -vv`, `stapler validate`
- Granted TCC permissions, where readable (Full Disk Access, Accessibility, and so on)

**Dependencies**
- Linked dylibs and frameworks: `otool -L` (static) plus the libraries actually loaded at runtime (from `vmmap` or `lsof` `txt` entries). Each is flagged *missing*, *system*, *bundled*, or *third-party*.
- Embedded frameworks, helpers, XPC services, login items inside the bundle
- Runtime dependencies: interpreter (python/node/java/ruby) plus its version and location, when the process is a script host
- **Missing dependency check:** a red flag when a linked `@rpath` library doesn't resolve

**Runtime state**
- CPU %, memory (RSS / footprint), threads, open file count, energy impact
- Network: listening ports and live connections (`lsof -i -P -n -p <pid>`)
- Environment variables (own-user processes; root needs a helper)
- Open files list

**Links (clickable)**
- Reveal in Finder (app, executable, each log, launchd plist, prefs plist)
- Open log in Console.app
- Preferences: `~/Library/Preferences/<bundleid>.plist`, containers, Application Support folder
- Crash reports for this app

**Health checks (the "is it installed right?" part)**
A pass/warn/fail checklist per app, e.g.:
- Signed and notarized ✓
- Running from `/Applications`, not from a DMG or Downloads (app translocation) ✓
- All linked libraries resolve ✓
- launchd job loaded and its plist matches the binary on disk ✓
- No crash reports in the last 24h ✓
- Expected port is listening ✓ (user-defined)
- Version matches expected ✓ (user-defined)

Expected values live in **check profiles**: YAML files per app that a team can commit and share, e.g. `checks/zoom.yaml`. These are the real value for platform engineering.

---

## 3. Architecture

```
┌─────────────────────────┐   ┌─────────────────────────┐
│  AppScope.app (SwiftUI)│   │ appscope CLI / TUI     │
└────────────┬────────────┘   └────────────┬────────────┘
             └──────────────┬──────────────┘
                   ┌────────▼────────┐
                   │  AppScopeKit   │  Swift package
                   │  ─ ProcessList  │  libproc / sysctl (proc_listpids, proc_pidinfo, proc_pidpath)
                   │  ─ Profiler     │  Bundle, pkgutil, brew, codesign, otool
                   │  ─ OutputHub    │  log stream, file tailers, PTY capture
                   │  ─ HealthChecks │  YAML check profiles
                   │  ─ Exporter     │  txt/json/zip/evidence folder
                   └────────┬────────┘
                   ┌────────▼────────┐
                   │ Privileged      │  optional, SMAppService daemon
                   │ helper (XPC)    │  for root-owned processes
                   └─────────────────┘
```

**Why Swift:** it's Mac-only, so native APIs (libproc, `OSLogStore`, `Bundle`, `SecCode`) beat shelling out, and one language covers the library, CLI and app. Commands like `pkgutil`/`otool`/`spctl` are wrapped behind a `ShellRunner` with timeouts, so they're easy to swap for native calls later.

- **CLI:** Swift ArgumentParser. **TUI:** SwiftTUI or a plain ANSI renderer.
- **Distribution:** Developer ID-signed, notarized `.pkg` for MDM (Jamf/Kandji/Intune) plus a Homebrew tap for the CLI.
- **Minimum OS:** macOS 13 Ventura (needed for `SMAppService`).

**Permissions model**
- Works without admin for your own user's processes.
- Seeing root/other-user processes in full needs the optional privileged helper (one-time admin approval).
- Full Disk Access is optional; it unlocks some log paths and TCC data. The UI explains what each permission adds.

---

## 4. CLI sketch

```bash
appscope list --sort cpu --filter zoom
appscope profile 4821                  # full install profile
appscope profile --bundle us.zoom.xos --json > zoom.json
appscope logs 4821 --follow --level error
appscope logs 4821 --since 1h --save   # → evidence folder
appscope check --profile checks/zoom.yaml   # exit code 0/1 for CI
appscope run -- ./myservice --port 8080     # launch under PTY capture
appscope bundle 4821                  # zip: profile + logs + crash reports
appscope tui
```

---

## 5. Milestones

| # | Milestone | Deliverable | Done when | Est. |
|---|---|---|---|---|
| **M0** | **Spike and scaffolding** | Swift package (`AppScopeKit`, `appscope`, `AppScope.app`), CI build, signing set up | `appscope list` prints PIDs, names, and paths | 3–4 days |
| **M1** | **Process list (CLI)** | Live process table: CPU, memory, user, path, tree view, filtering, sorting | Matches Activity Monitor for own-user processes | 1 week |
| **M2** | **Install profile (CLI)** | Identity, install source (pkg/brew/MAS/MDM/manual), code signing, dylib deps, launchd link, ports, file links; `--json` output | `appscope profile` is correct for 10 reference apps (see §6) | 1.5–2 weeks |
| **M3** | **Output and logs (CLI)** | Unified log stream, fd 1/2 file tail, launchd output paths, open log discovery, crash reports, merged and tagged stream | `appscope logs -f` shows live errors from a deliberately failing test app | 1.5 weeks |
| **M4** | **Capture and export** | Copy, export (txt/json/zip), evidence folder with naming scheme, `appscope run` PTY capture, "relaunch under capture" | One command produces a shareable evidence zip | 1 week |
| **M5** | **GUI app v1** | SwiftUI: process sidebar, Overview / Output / Dependencies / Logs / Health tabs, search, export buttons, Reveal in Finder | A platform engineer can do M1–M4 without the terminal | 2–3 weeks |
| **M6** | **Health checks** | YAML check profiles, pass/warn/fail in UI and CLI, `appscope check` exit codes for CI/MDM scripts | A failing check shows red in the UI and exits 1 in the CLI | 1–1.5 weeks |
| **M7** | **Privileged helper** | `SMAppService` daemon over XPC for root processes, system log access | Can profile `/Library/LaunchDaemons` jobs | 1 week |
| **M8** | **TUI and polish** | `appscope tui`, preferences, MDM-configurable evidence folder and check-profile path, docs | Works over SSH on a headless Mac | 1 week |
| **M9** | **Release** | Notarized `.pkg`, Homebrew tap, Jamf/Kandji deployment guide, user guide | Installed on 3 test Macs via MDM | 3–4 days |

**Total:** about 12–15 weeks for one engineer. **The MVP is M0–M5** (about 8 weeks), which delivers the GUI you described. M6 onward is the platform-engineering payoff.

---

## 6. Reference test apps (acceptance set)

Each type exercises a different install source and log source:

1. A Mac App Store app (MAS receipt, sandbox container)
2. A Homebrew CLI (`brew` formula), e.g. `nginx` running as a service
3. A Homebrew cask GUI app
4. A `.pkg`-installed agent with a LaunchDaemon (e.g. an EDR/MDM agent)
5. An Electron app (bundled frameworks, helper processes)
6. A Python/Node script host process
7. An app run from a DMG (translocation should be flagged)
8. An intentionally broken app: missing dylib, crash on launch
9. A process launched in Terminal (TTY case)
10. Claude Desktop (useful for your current testing)

---

## 7. Risks and open questions

| Risk | Mitigation |
|---|---|
| Can't retroactively read a TTY's output | Be upfront in the UI; offer relaunch-under-capture |
| Unified log redacts `<private>` values | Document how to install a logging profile; flag redacted lines |
| `log stream` can be heavy | Filter by PID server-side, cap the buffer, pause when the tab is hidden |
| Root processes need a helper | Make the helper optional and clearly explained |
| Hardened/SIP-protected processes hide info | Show "restricted by macOS" instead of empty fields |

**Open questions for you:**
1. Should the evidence folder sync anywhere (a network share or S3), or is local enough?
2. Do you want check profiles to be centrally managed (pushed by MDM), or ad hoc per engineer?
3. Swift/SwiftUI OK, or does your team prefer something like Python + a web UI for easier hacking?
4. Should captures be automatically scrubbed for secrets (tokens, emails) before export?
