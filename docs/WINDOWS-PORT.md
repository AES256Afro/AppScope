# AppScope for Windows: build handoff

This document is everything needed to build the Windows version of AppScope from scratch, without access to the macOS source. It describes what the Mac version does (v0.1.0), how each feature maps to Windows, the formats both versions should share, the lessons the Mac build paid for, and a milestone plan.

Related files (paths relative to the project root):

| File | Use |
|---|---|
| `README.md` | The Mac version's user documentation: every command, option, and output folder |
| `PLAN.md` | The original Mac plan (milestones, architecture, risks) |
| `branding/ABOUT.md`, `branding/BRANDING.md` | Why the tool exists; names, colors, type, logo rules |
| `branding/` | Icon and wordmark SVG/PNG (rasterize the SVGs to .ico for Windows) |
| `ui-mockup.html` | The UI layout the Mac app follows |
| `checks/` | Check profile template and examples (YAML format to share) |

Give your Claude this whole project folder and the starter prompt at the end of this document.

---

## 1. What AppScope is

A tool for platform engineers to answer, for any app on a machine: **is it installed correctly, is it running correctly, and how do I prove it or reproduce the setup elsewhere?** It works like a task manager: pick a process, and see where and how it's installed, who signed it, what it depends on, how it's launched, what it's logging, what ports it holds, and whether it passes health checks. Then copy, export, or save evidence, export its configuration for MDM, or install something while recording every change it makes.

Two front ends over one core library:

- a **CLI** (`appscope`) for terminals, SSH, scripts, CI, and MDM detection scripts
- a **desktop app** with a process list on the left and tabs for the selected process on the right

Everything runs locally: no server, no telemetry, no network calls. Output goes to local folders.

### Feature inventory (Mac v0.1.0)

| Area | Mac feature | Mac CLI |
|---|---|---|
| Process list | Live table: name, PID, CPU %, memory, user, path; sort, filter, tree, "my processes" | `appscope list` |
| Install profile | Identity, install source, location, code signature, dependencies, launch job, ports, open files, log/config/data paths, crash summary | `appscope profile <pid\|name>` / `--path <app>` |
| Logs | One merged, time-ordered stream: system log for the PID, stdout/stderr targets, app log files, crash reports; follow, since, level, grep | `appscope logs` |
| Evidence | Folder + zip: profile, logs, raw log files, crash reports, config files, manifest with SHA-256 | `appscope bundle`, `appscope snapshot` |
| Capture from start | Run a command on a pseudo-terminal and record exactly what it prints | `appscope run -- <cmd>` / `--relaunch` |
| Health checks | Built-in checks plus per-app YAML check profiles; exit codes for CI/MDM; JUnit output | `appscope check` |
| Config export | App's settings + permissions as MDM profile, plain settings file, deploy script for file-based settings, and a check profile | `appscope export-config` |
| Install monitoring | Preflight an installer; install it while recording a before/after snapshot and every file change; report + per-app MDM export | `appscope install` |
| Passive watch | Notice installs AppScope didn't start; write the same report | `appscope watch` |
| Settings | Captures folder, checks folder, branding, appearance; all MDM-manageable | `appscope config` |
| Branding | Product name, owner, label, brand/accent colors, logo, light/dark/system | `appscope config brand.*` |

Screenshots are not included in this package; regenerate them from the Mac build with `scripts/take-screenshots.sh`.

---

## 2. Recommended stack

| Choice | Recommendation | Why |
|---|---|---|
| Language/runtime | **C# on .NET 8 (LTS)** | First-class Win32 interop, WMI, Event Log, Authenticode; one language for core, CLI, and UI |
| Win32 interop | **Microsoft.Windows.CsWin32** source generator | Typed P/Invoke for every API below without hand-written signatures |
| CLI parsing | **System.CommandLine** | Subcommands, help text, validation |
| UI | **WPF** (with a Fluent theme such as WPF-UI) or **WinUI 3** | WPF: simplest to package as a plain MSI and deploy through Intune/SCCM; WinUI 3: more modern look, more packaging friction. Pick WPF unless the Fluent look matters more than deployment simplicity |
| YAML | **YamlDotNet** | Check profiles. (The Mac build wrote its own tiny YAML reader because package downloads were blocked; check whether NuGet is reachable from your build machine first. If not, vendor the package or port a minimal reader.) |
| Tests | **xUnit** | |
| Installer | **WiX v4** MSI, code-signed; wrap as `.intunewin` for Intune | |
| Target OS | Windows 10 22H2+ and Windows 11, x64 and ARM64 | |

Solution layout:

```
AppScope.sln
  src/AppScope.Core/       all logic (no UI): processes, profiles, logs, checks, export, install monitoring
  src/AppScope.Cli/        appscope.exe
  src/AppScope.App/        AppScope.exe (desktop)
  tests/AppScope.Core.Tests/
  checks/                  shared check profile examples
  scripts/                 test fixture builders, screenshot script
  installer/               WiX project
```

Keep the core free of UI and console code, exactly like the Mac version (`AppScopeKit` was shared by the CLI and the app; both front ends are thin).

### Elevation

Like `sudo` on the Mac, many details need admin rights on Windows (other users' and system processes, services' config, the USN journal, ETW kernel providers, HKLM writes). Ship the app manifest as `asInvoker`, show what needs elevation ("needs admin" badges, like the Mac's "needs admin for CPU/memory"), and offer **Restart as Administrator**. The CLI should work unelevated and say what it couldn't read (`notes` in every report).

---

## 3. Feature mapping, macOS → Windows

### 3.1 Process list

| Data | Mac source | Windows source |
|---|---|---|
| Enumerate processes | `sysctl KERN_PROC_ALL` | `CreateToolhelp32Snapshot` / `NtQuerySystemInformation(SystemProcessInformation)` (gives everything in one call) |
| Executable path | `proc_pidpath` | `QueryFullProcessImageNameW` (needs `PROCESS_QUERY_LIMITED_INFORMATION`, works for most processes unelevated) |
| Command line | `KERN_PROCARGS2` | `NtQueryInformationProcess(ProcessCommandLineInformation)` (Windows 8.1+), else WMI `Win32_Process.CommandLine` |
| Environment | `KERN_PROCARGS2` | Read the PEB via `NtQueryInformationProcess` + `ReadProcessMemory` (same-user or admin); optional |
| CPU % | delta of task times | `GetProcessTimes` delta between two samples ÷ (interval × logical CPUs) |
| Memory | phys footprint | `GetProcessMemoryInfo` → `PrivateUsage` (primary, matches Task Manager "Memory") and `WorkingSetSize` |
| User | uid | `OpenProcessToken` → `GetTokenInformation(TokenUser)` → `LookupAccountSid` |
| Start time | `p_starttime` | `GetProcessTimes` creation time |
| Parent | ppid | `PROCESSENTRY32.th32ParentProcessID` (parent may have exited and PID been reused: check parent start time < child start time) |
| Architecture / emulation | Rosetta via `sysctl.proc_translated` | `IsWow64Process2` (x86 on x64, x64/x86 on ARM64); report "emulated" like the Mac reports Rosetta |
| App grouping | outermost `.app` bundle | Group by install folder (e.g. everything under `C:\Program Files\Vendor\App\`), by MSIX package family, and by parent tree; Electron/Chromium apps run many child processes of the same exe (`--type=renderer` etc.) |
| "Restricted" | can't read | access denied on open: show "needs admin", like the Mac |

Refresh every 2 seconds. Sort by CPU descending by default. Filter by name, path, publisher, user, or exact PID. Prefer an exact-case name match when a name resolves to several processes ("Claude" the app vs `claude` the CLI; the Mac learned this the hard way).

### 3.2 Identity

| Mac | Windows |
|---|---|
| `Info.plist`: bundle ID, name, version, build | Version resource (`GetFileVersionInfo` / `FileVersionInfo`): ProductName, CompanyName, FileVersion, ProductVersion, FileDescription, OriginalFilename |
| Bundle ID (`com.vendor.app`) | No single equivalent. Use, in order: **MSIX package family name** (`GetPackageFamilyName` for packaged processes), **MSI ProductCode / UpgradeCode** (from the install source), **AppUserModelID** if set, else **publisher + product name + exe name**. Store as `identity.id` with an `idType` (`msix`, `msi`, `aumid`, `exe`) |
| App icon | Extract from exe (`SHGetFileInfo` / `ExtractIconEx`) |

### 3.3 Install source ("how did it get here?")

The Mac checks package receipts, Homebrew, App Store, quarantine attributes, MDM-managed preferences. Windows equivalents, checked in this order:

| Source | How to detect |
|---|---|
| **MSIX / Store** | Process is packaged (`GetCurrentPackageFullName` equivalent via `GetPackageFullName(hProcess)`), or path under `C:\Program Files\WindowsApps`. Details from `Windows.Management.Deployment.PackageManager.FindPackageForUser`: publisher, version, install date, signature kind (Store, Enterprise, Developer) |
| **MSI** | `MsiEnumProductsEx` + `MsiGetProductInfoEx` (InstallLocation, InstallDate, Publisher, VersionString, LocalPackage); match by the exe being under InstallLocation, or `MsiGetComponentPath` for the file. Gives ProductCode and UpgradeCode |
| **Uninstall registry** (EXE installers: NSIS, Inno, InstallShield, Squirrel) | `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*`, the `WOW6432Node` copy, and `HKCU\...\Uninstall\*`: DisplayName, DisplayVersion, Publisher, InstallLocation, InstallDate, UninstallString, QuietUninstallString. Per-user installs (HKCU, `%LOCALAPPDATA%\Programs`) are common for Electron apps (Squirrel: `%LOCALAPPDATA%\<App>\Update.exe`) |
| **Intune Win32 app** | `HKLM\SOFTWARE\Microsoft\IntuneManagementExtension\Win32Apps\<user SID>\<app id>` and the IME logs (`C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\IntuneManagementExtension.log`, `AppWorkload.log`) |
| **ConfigMgr (SCCM)** | WMI `root\ccm\ClientSDK` `CCM_Application` (if the client is installed) |
| **winget** | `winget list --source winget` output, or winget's installed-package index; also match `winget export` JSON |
| **Chocolatey / Scoop** | `C:\ProgramData\chocolatey\lib\<id>\<id>.nuspec`; `%USERPROFILE%\scoop\apps\<app>\current` |
| **Downloaded and run** (Mac: quarantine attribute) | **Mark of the Web**: the `Zone.Identifier` alternate data stream on the exe or its installer (`ZoneId=3`, `HostUrl`, `ReferrerUrl`). Report the download URL like the Mac reports "where from" |
| **Portable / unknown** | None of the above: report the folder and that nothing registered it |
| **Managed settings** (Mac: `/Library/Managed Preferences`) | Policy keys `HKLM\SOFTWARE\Policies\<Vendor>\<App>` and `HKCU\SOFTWARE\Policies\...`; Intune/CSP-delivered settings under `HKLM\SOFTWARE\Microsoft\PolicyManager\current\device\...` |

Location check (Mac: "installed in a stable location", warns for Downloads, mounted images, translocation): pass for `C:\Program Files*`, `C:\Program Files\WindowsApps`; info for `%LOCALAPPDATA%\Programs` (per-user install, normal for some apps); warn for `Downloads`, `Desktop`, `%TEMP%`, removable drives, network shares.

### 3.4 Code signature

| Mac | Windows |
|---|---|
| `SecStaticCodeCheckValidity` | `WinVerifyTrust` with `WINTRUST_ACTION_GENERIC_VERIFY_V2` (embedded signature) |
| (system binaries sealed by Apple) | Many Windows binaries are **catalog-signed**, not embedded: `CryptCATAdminAcquireContext2` → `CryptCATAdminCalcHashFromFileHandle2` → `CryptCATAdminEnumCatalogFromHash`, then verify the catalog with `WinVerifyTrust` (`WTD_CHOICE_CATALOG`). Without this, Windows system files look unsigned |
| Signer / team ID | Leaf certificate subject (CN, O), thumbprint (SHA-1 and SHA-256), issuer chain; publisher name is the "team ID" equivalent for check profiles |
| Notarized | No equivalent. Report instead: **Microsoft-signed** (chain to Microsoft roots), **EV certificate** (EV policy OID in leaf), **timestamped** (counter-signature present; signatures stay valid after cert expiry only if timestamped), **cert expired / revoked** |
| Hardened runtime | Report exploit mitigations from the PE header instead: ASLR (`DYNAMIC_BASE`), DEP (`NX_COMPAT`), CFG (`GUARD_CF`), CET shadow stack compatibility |
| Running copy matches disk | Compare the image path's current hash with the hash at process start isn't possible directly; check that the file on disk is still signed and that its last-write time is before the process start time ("replaced since launch" warning) |
| Gatekeeper | **SmartScreen** reputation isn't queryable; report **WDAC / Smart App Control** status (`CiTool --list-policies` on Win 11 22H2+, or `Get-CimInstance -Namespace root\Microsoft\Windows\CI`) and AppLocker policy (`Get-AppLockerPolicy -Effective`) where it applies |

### 3.5 Dependencies

| Mac | Windows |
|---|---|
| Mach-O load commands, `@rpath` resolution, dyld shared cache | **PE import table and delay-load import table** (parse with `System.Reflection.PortableExecutable.PEReader` or by hand). Resolve with the DLL search order: KnownDLLs (`HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\KnownDLLs`), the app's folder, `System32`, `SysWOW64` for 32-bit, `Windows`, then `PATH` |
| Missing library = can't launch | Same check. **API sets** (`api-ms-win-*`, `ext-ms-*`) are virtual: resolve them through the API set schema or treat them as present (don't report them missing). Side-by-side assemblies (manifest dependencies, VC++ runtimes in `WinSxS`) need manifest parsing; at minimum detect missing **VC++ redistributables** (`vcruntime140.dll`, `msvcp140.dll`) and **.NET runtimes** (CLR header present → read `*.runtimeconfig.json`, check `dotnet --list-runtimes` or the registry) |
| Libraries loaded now | `EnumProcessModulesEx` + `GetModuleFileNameEx` for the running process |

### 3.6 Launch jobs (Mac: launchd)

Report every way the app starts without the user:

| Mechanism | API |
|---|---|
| Services | Service Control Manager: `EnumServicesStatusEx`, `QueryServiceConfig` (binary path, start type, account), `QueryServiceStatusEx` (state, **PID**: match to the selected process), `QueryServiceConfig2` (description, failure actions, delayed start) |
| Scheduled tasks | Task Scheduler COM (`ITaskService` → folders → tasks: actions, triggers, principal, last result, next run) |
| Run keys | `HKLM`/`HKCU\Software\Microsoft\Windows\CurrentVersion\Run`, `RunOnce`, and `WOW6432Node` variants |
| Startup folders | `shell:startup`, `shell:common startup` |
| Startup approval state | `HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run` (whether the user disabled it in Task Manager) |
| Drivers | `EnumServicesStatusEx(SERVICE_DRIVER)`, `pnputil /enum-drivers` |

Health check equivalents: "service installed", "service running", "start type is Automatic", "this process is the service's PID", "last task run succeeded" (task last result 0).

### 3.7 Logs (Mac: unified log, stdout/stderr, log files, crash reports)

| Mac | Windows |
|---|---|
| Unified log for the PID | **Event Log**: `EvtQuery` / `EvtSubscribe` (or .NET `EventLogReader`/`EventLogWatcher`). Query Application and System for the app's provider names (from the exe name and the registered event sources under `HKLM\SYSTEM\CurrentControlSet\Services\EventLog\Application`), and the app's own channels (`Applications and Services Logs`). Filter by `ProcessID` in the event's System data where present |
| stdout/stderr targets | Services and tasks often redirect to files: read the service/task config. For console processes, Windows doesn't expose another process's stdout; say so (the Mac says the same about already-written output) |
| Log files it has open | Windows has no `lsof`. Options, best first: (1) **Restart Manager** (`RmStartSession`, `RmRegisterResources` with candidate files, `RmGetList`) tells you which processes have a file open, so check candidate log files found below; (2) enumerate handles with `NtQuerySystemInformation(SystemExtendedHandleInformation)` + `NtQueryObject` (works, but fragile: do it on a worker thread with timeouts, some handle types hang `NtQueryObject`); (3) optionally use Sysinternals `handle64.exe` if present |
| Log folders | `%LOCALAPPDATA%\<Vendor>\<App>\logs`, `%APPDATA%\<App>\logs`, `%PROGRAMDATA%\<Vendor>\<App>\Logs`, the install folder's `logs`; files named `*.log`, `*.txt` written in the window |
| Crash reports | **Windows Error Reporting**: Event ID 1000 (Application Error) and 1001 (Windows Error Reporting) in the Application log; report folders `C:\ProgramData\Microsoft\Windows\WER\ReportArchive` and `ReportQueue` (`Report.wer` is UTF-16 key=value); local dumps `%LOCALAPPDATA%\CrashDumps` (if `LocalDumps` is configured); .NET runtime crashes: Event ID 1026 (.NET Runtime) |
| Hangs | Event ID 1002 (Application Hang) |

Merge all sources into one time-ordered stream with a source tag on each line, exactly like the Mac (`LogEvent`: time, source, level, message, inferred-time flag). File lines without timestamps take the file's previous timestamp and are marked `~`. Follow mode tails files across rotation and truncation (track file ID, not just name) and subscribes to the Event Log. When moving from history to follow, resume at the exact byte offset so no line is lost or doubled (a real Mac bug that was fixed).

Levels: map Event Log levels (Critical, Error, Warning, Information, Verbose) and text heuristics (`ERROR`, `WARN`, `[E]`…) to `debug | info | notice | warning | error | fault`.

### 3.8 Network

`GetExtendedTcpTable(TCP_TABLE_OWNER_PID_ALL)` and `GetExtendedUdpTable(UDP_TABLE_OWNER_PID)`, IPv4 and IPv6, filtered by the process's PID **and the app's other processes** (Electron/Chromium apps do their networking in a utility process; the Mac version had to add "helper processes" for exactly this). For listening ports, show the matching Windows Firewall rule if any (`INetFwPolicy2` COM, or `Get-NetFirewallApplicationFilter`).

### 3.9 Capture from the start (Mac: `appscope run` on a PTY)

**ConPTY** (`CreatePseudoConsole`, Windows 10 1809+): start the command attached to a pseudo console, mirror its output to the user's console, record raw bytes and cleaned text (strip VT escape sequences, collapse carriage-return progress bars), pass input through, and exit with the child's exit code. On Ctrl-C: first send it to the child, second terminate it, third stop waiting (same escalation the Mac uses). `--relaunch`: refuse for services (print the `sc stop` / `sc start` commands instead), otherwise stop the process and restart it with the same command line and working directory.

### 3.10 Health checks

Built-in checks (IDs shared with the Mac where the meaning is the same):

| ID | Windows meaning |
|---|---|
| `signature` | Valid Authenticode or catalog signature |
| `publisher` | Signer subject (info) |
| `timestamped` | Signature is timestamped (warn if not) |
| `mitigations` | ASLR, DEP, CFG enabled (warn if missing) |
| `running-copy` | Exe not replaced since the process started |
| `libraries` | All imported DLLs resolve (fail) |
| `location` | Stable install location (warn for Downloads, Temp, removable) |
| `architecture` | Native for this CPU (warn if emulated) |
| `service` | Its service is running and set to the expected start type |
| `crashes` | No WER crash in the last 24 h (warn) |
| `install-source` | How it was installed (info) |

Statuses: `pass | info | warn | fail`; the worst one wins.

### 3.11 Config export (Mac: .mobileconfig)

This is the biggest conceptual difference. macOS has one format (configuration profiles) and apps read preferences through one API. On Windows, settings live in the registry, in files, or in vendor formats, and Intune delivers them several ways. Export everything that applies, each in the format an admin can actually use:

| Output | What | Use in Intune / elsewhere |
|---|---|---|
| `settings.reg` | The app's registry settings (`HKCU\Software\<Vendor>\<App>`, `HKLM\SOFTWARE\<Vendor>\<App>`, and `WOW6432Node`), filtered (see below) | Import with `reg import`; GPO Preferences; reference for Settings Catalog |
| `Set-AppSettings.ps1` + `Detect-AppSettings.ps1` | Remediation pair: detection exits 1 if any value differs, remediation writes them. Writes HKCU for the logged-on user when run as SYSTEM (load the user hive or use the active user's SID) | **Intune Remediations** (proactive remediations), or a Win32 app's install script |
| `Deploy-ConfigFiles.ps1` | File-based settings (JSON, INI, YAML, XML in `%APPDATA%`, `%LOCALAPPDATA%`, `%PROGRAMDATA%`): **JSON is deep-merged** into the target's file, never overwritten; others replaced with a backup | Intune Win32 app / script |
| `policy.xml` (OMA-URI list) | If the vendor ships ADMX templates or the app reads `HKLM\SOFTWARE\Policies\...`: the policy values as custom OMA-URI settings (`./Device/Vendor/MSFT/Policy/Config/<ADMX-ingested area>/<policy>`) | Intune custom profile |
| `firewall-rules.json` | Inbound rules for the ports it listens on | Intune Endpoint Security › Firewall rules |
| `detection.ps1` / detection rule | MSI ProductCode, or file + version, or registry key: the Win32 app detection rule for this install | Intune Win32 app |
| `winget-configuration.dsc.yaml` | Optional: winget configuration (DSC) that installs the package by winget ID and sets its registry values | `winget configure` |
| `check-profile.yaml` | AppScope check profile for this install | `appscope check` on other machines |
| `README.txt`, `deploy-plan.json` | Upload steps; everything found, secrets blanked | |

Privacy permissions (Mac: PPPC): Windows has app capability consent for camera, microphone, location, etc. Packaged (MSIX/Store) apps can be force-allowed by package family name through the Privacy CSP (`Privacy/LetAppsAccessCamera_ForceAllowTheseApps` and siblings). Classic desktop apps can't be granted individually by policy (only the global "let desktop apps access…" switch). Report the app's current consent state (`HKCU\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\<capability>\NonPackaged\<path with # for \>`) and generate the CSP settings only for packaged apps; say plainly when it can't be done.

**Classifying settings** (port this logic; it was tuned on real apps):

- **Secret** (left out unless `--include-secrets`): key names containing token, password, passwd, secret, apikey/api_key, credential, auth (but not "author"), cookie, session, privatekey, bearer, jwt, refresh, license; and values that look like tokens (`sk-…`, `ghp_…`, `xox…`, `eyJ…` JWTs, 32+ characters of mixed letters and digits without spaces).
- **Per-machine state** (left out by default): window positions and sizes (`WindowPlacement`, `*Bounds`, `*Position`), MRU lists (`MRU`, `Recent*`, `History`), timestamps (`*Time`, `*Date`, `LastRun`, `LastCheck`, `FirstRun`, `*_at`, `*Ms`, epoch values), IDs (`InstallId`, `DeviceId`, `MachineId`, `ClientId`, `UserId`, `TelemetryId`, GUID-shaped values), update state (`Updater*`, `Staged*`, `LastSeenVersion`), PIDs, device and host names, paths inside the current user's profile, and large binary values.
- **Setting**: everything else.
- In JSON files, apply the same rules per key path; drop whole objects whose name is state-like (`updaterRunningInstance`). Include a file only if real settings remain.
- When deploying JSON, **merge** into the target's file and **leave secrets out entirely**, so the target keeps its own tokens. Writing "REDACTED" over a real token would break the app (the Mac design avoided this deliberately).

### 3.12 Install monitoring (Mac: `appscope install` / `watch`)

**Preflight** (read the installer before running it):

| Installer | How to read it |
|---|---|
| `.msi` | `MsiOpenDatabase` + SQL queries: `Property` (ProductCode, ProductVersion, Manufacturer, UpgradeCode, ALLUSERS), `File` (count and size), `Directory` (where it installs), `Registry` (keys it writes), `ServiceInstall`, `Shortcut`, **`CustomAction`** (scripts and EXEs it runs: list them like the Mac lists pkg scripts; types 1/2/5/6/17/18/34/50/… run code), `LaunchCondition`. Also check whether its ProductCode or UpgradeCode is already installed (that means repair or upgrade, not a fresh install: the Windows analogue of the Mac's "bundle relocation" surprise; report it before installing) |
| `.msix` / `.appx` / bundles | `AppxManifest.xml` inside the zip: identity, publisher, version, capabilities (`runFullTrust`, `broadFileSystemAccess`, device capabilities), extensions (services, startup tasks, COM servers) |
| `.exe` installers | Detect the framework from resources and overlay signatures: **NSIS** (`Nullsoft` strings), **Inno Setup** (`Inno Setup Setup Data`), **InstallShield**, **WiX Burn** bundles (`.wixburn` section; can extract the embedded MSIs), **Squirrel** (`Update.exe`, `RELEASES`). Report the known silent switch for each (NSIS `/S`, Inno `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART`, Burn `/quiet`) |
| `.intunewin` | Encrypted; read only the `Detection.xml` metadata |
| All | Authenticode signature of the installer, Mark of the Web, size, SHA-256 |

**Install** methods: MSI → `msiexec /i <file> /qn /norestart /L*v <log>` (elevated); EXE → with the detected silent switch, or interactive; MSIX → `Add-AppxPackage` (PackageManager API). Without elevation, run interactively and let UAC prompt. Exit codes: treat MSI `0` and `3010` (success, reboot required) as success; report `1641` (reboot started) and `1618` (another install in progress).

**Before/after snapshot** (all of these are cheap except the registry):

- Uninstall entries (HKLM, WOW6432Node, HKCU), MSI products (`MsiEnumProductsEx`), MSIX packages for all users
- Services (name, binary path, start type, account), drivers
- Scheduled tasks (path, actions, hash of XML)
- Run/RunOnce keys, startup folders
- `C:\Program Files`, `C:\Program Files (x86)`, `%LOCALAPPDATA%\Programs`, `%PROGRAMDATA%` top-level folders
- Start Menu shortcuts (all users and current user)
- Firewall rules
- Machine and user `PATH`, other environment variables
- File type associations and URL protocol handlers (`HKCR` / `HKCU\Software\Classes` keys the install adds)
- Browser extensions forced by policy (`HKLM\SOFTWARE\Policies\Google\Chrome\ExtensionInstallForcelist`, Edge equivalent)
- Certificates added to `LocalMachine\Root` / `My` (installers sometimes add roots: flag loudly)
- Registry: snapshot `HKLM\SOFTWARE` and `HKCU\Software` as key → (last-write time, hash of values), then diff and expand only changed keys. A full registry snapshot is big; the last-write-time shortcut keeps it to a few seconds

**Recording every file change** (Mac: FSEvents):

- **USN change journal** (`FSCTL_QUERY_USN_JOURNAL`, `FSCTL_READ_USN_JOURNAL` on `\\.\C:`; needs admin) is the best fit: like FSEvents it records **history**, so you can read from the USN taken at the start (and passive watch can look back). Resolve file reference numbers to paths with `OpenFileById` + `GetFinalPathNameByHandle` (cache parent directories).
- Without admin: `ReadDirectoryChangesW` on the folders installers usually touch (Program Files, ProgramData, the user's AppData). Misses some changes; say so in the report.
- **Attribution:** FSEvents can't say which process wrote a file, so the Mac attributes by path (matches the installed apps, package IDs, product names, vendor). Do the same, and if elevated, do better: **ETW** (`Microsoft-Windows-Kernel-File` and `Microsoft-Windows-Kernel-Process` providers via `Microsoft.Diagnostics.Tracing.TraceEvent`) gives the writing PID, so you can attribute to the installer's process tree (`msiexec`, its custom-action servers, child EXEs) exactly.
- **Noise to filter** (the Mac's equivalents were tuned on a real machine): `C:\Windows\Installer\` (cached MSIs, still worth one line), `C:\Config.Msi\` (rollback staging), `%TEMP%`, `C:\Windows\Temp`, `C:\Windows\Prefetch`, `C:\Windows\SoftwareDistribution`, `C:\Windows\WinSxS\Temp`, `C:\$Recycle.Bin`, `System Volume Information`, `pagefile.sys`/`swapfile.sys`, browser caches, `%LOCALAPPDATA%\Microsoft\Windows\Explorer` (thumbnail cache), Windows Search index, Defender scan history, OneDrive cache. List everything else that isn't attributed under "Other activity during the install", not mixed into the results.

**Report** (same layout as the Mac, so reports are comparable): `report.html`, `report.txt`, `report.json`, `files-changed.txt` (grouped by app or folder; other activity at the end), `install.log` (the MSI verbose log, or the EXE's own log), `custom-actions/` (scripts extracted from the MSI's Binary table for review), `apps/<App>/` (the §3.11 export for each installed app), `check-profiles/`.

**Passive watch** (Mac: `appscope watch`): triggers, cheapest first:

- Event Log, Application, source **MsiInstaller**: Event IDs 1040 (install started), 11707 (installed), 11724 (removed), 1033/1034 (product installed/removed, with status)
- `Microsoft-Windows-AppXDeploymentServer/Operational` for MSIX
- Process start of `msiexec.exe`, known installer frameworks, or any process with `setup`/`install` in its name (WMI `Win32_ProcessStartTrace`, or ETW)
- A cheap fingerprint of the snapshot locations every few seconds (counts and last-write times), like the Mac

Mark the install finished when no installer process is running and nothing has changed for 15 seconds. Don't treat long-lived system services as "installer running" (on the Mac, PackageKit's `package_script_service` lingers after installs and made watch mode never finish; on Windows, `msiexec.exe /V` is the MSI service and stays running for minutes after an install: key off client `msiexec` processes and the MsiInstaller events instead).

---

## 4. Shared formats

Keep these identical across platforms so one team's tooling reads both.

### 4.1 Folders and settings

| Setting | Mac | Windows |
|---|---|---|
| Captures folder (default) | `~/AppScope/Captures` | `%USERPROFILE%\AppScope\Captures` |
| Checks folder (default) | `~/AppScope/Checks` | `%USERPROFILE%\AppScope\Checks` |
| Saved settings | preferences domain `com.example.appscope` (placeholder) | `HKCU\Software\Example\AppScope` (placeholder) |
| Managed settings (MDM) | configuration profile for the same domain | `HKLM\SOFTWARE\Policies\Example\AppScope` (ship an **ADMX/ADML** so admins can set it through Intune ADMX ingestion or GPO); a managed value always wins and the UI shows it locked |
| Precedence | flag → environment variable → managed → saved → default | same: `--out`/`--checks` → `APPSCOPE_CAPTURES`/`APPSCOPE_CHECKS` → policy → saved → default |

Setting keys (same names on both): `CapturesDirectory`, `CheckProfilesDirectory`, `BrandProductName`, `BrandOrganization`, `BrandLabel` (`none` hides it), `BrandPrimaryColor`, `BrandAccentColor` (hex `#RRGGBB`), `BrandLogoPath`, `Appearance` (`system | light | dark`). CLI names: `captures-dir`, `checks-dir`, `brand.name`, `brand.org`, `brand.label`, `brand.color`, `brand.accent`, `brand.logo`, `appearance`.

The bundle ID, preferences domain, and org name are **placeholders** on the Mac too; settle the real ones once for both.

### 4.2 Evidence folder

```
<captures>\<App>\<yyyy-MM-dd_HHmmss>\        (-2, -3 if taken)
  summary.txt     profile as shown
  profile.json    all fields
  logs.txt        merged logs, one line each: time, level, source, message
  logs.ndjson     same, one JSON object per line
  files\          raw copies of each log file read (last 10 MB of each)
  crash-reports\  WER reports and dumps in the window
  config\         service/task definitions, app config files
  manifest.json   files with sizes and SHA-256, host, OS, user, tool version, command used
<captures>\<App>\<yyyy-MM-dd_HHmmss>.zip
```

`manifest.json` fields: `tool {name, product, organization, version}`, `host {hostname, model, os, build, architecture, user}`, `createdAt`, `command`, `target {pid, name, path}`, `files [{path, bytes, sha256, note}]`. Write zips without OS metadata (no resource forks on Mac; no ADS on Windows).

Folder name for an app: the product folder name (`Claude`), not the helper process name (`Claude Helper (Renderer)`).

### 4.3 Check profiles (YAML)

Same file format on both platforms, with a `platform` key so one folder can hold both. Mac profiles have no `platform` key; treat a missing key as `macos`, and have the Windows build skip non-Windows profiles (and vice versa) rather than failing.

```yaml
name: Zoom Workplace
platform: windows
description: Video conferencing; owned by Collaboration Services
match:                                # any of these; all given must match
  product_code: "{XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX}"
  # upgrade_code: "{…}"
  # package_family: Vendor.App_xxxxxxxxxxxxx   (MSIX)
  # name: Zoom.exe                            (process name)
  # path: "C:\\Program Files\\Zoom\\bin\\*"    (* and ? wildcards)
expect:                               # a miss is FAIL; exit 1
  running: true
  version: ">= 6.0, < 7"
  publisher: "Zoom Video Communications, Inc."   # signer subject O= or CN=
  # thumbprint: "AB12…"                          # pin a specific cert
  signed: true
  installed_by: msi                   # msi, msix, store, exe, winget, chocolatey, scoop, intune, sccm, portable
  location: "C:\\Program Files\\Zoom\\*"
  service: { name: ZoomCptService, start_type: automatic, running: true }
  # scheduled_task: "\\Zoom\\ZoomUpdate"
  listening: [tcp/443, udp/8801]
  architecture: native                # native (not emulated), x64, arm64, x86
  libraries_resolve: true
  registry: { key: "HKLM\\SOFTWARE\\Policies\\Zoom\\Zoom Meetings\\General", value: EnableSilentAutoUpdate, equals: 1 }
  files: ["%PROGRAMDATA%\\Zoom\\config.json"]
prefer:                               # a miss is WARN; exit 0 unless --strict
  mitigations: true
  timestamped: true
  no_crashes_within: 24h              # s, m, h, d, w
  max_memory: 1G                      # K, M, G
  max_cpu: 50                         # percent
skip: [mitigations]                   # built-in check IDs to leave out
```

Rules (port exactly, they're tested on the Mac):

- Version requirements: comma = AND; operators `= != > >= < <=`; `6.0.*` for a series; compare numerically per component (`6.10 > 6.9`, `6.0 == 6.0.0`); ignore a trailing build in parentheses (`6.0.3 (12345)`).
- Durations `90s 30m 24h 7d 2w` (bare number = hours); sizes `512M 1.5G 800KB 2GiB`; ports `7010`, `tcp/443`, `udp/5353`.
- Errors carry the file and line, and suggest the nearest key for typos: `zoom.yaml line 5: unknown check 'verison' (did you mean 'version'?)`.
- A profile check on the same topic **replaces** the built-in one (no duplicate signature rows).
- If the app isn't running, check the installed copy (find it by path, ProductCode, or package family); checks that need a process (ports, memory, CPU) report `info: not running, so this can't be checked` instead of failing.
- `running: false` passes when nothing matches.
- `appscope check --init <app> --write` writes a profile from a known-good install: version becomes `>= current`, memory gets 2× headroom, only fixed ports (below 49152) are included.

Exit status: **0** passed (warnings allowed), **1** a check failed (or warned with `--strict`), **2** a profile couldn't be read or none exist, **64** usage error. Output: text, `--json` (envelope with `status`, `exitStatus`, `reports[]`), `--junit <file>` (one testsuite per profile, one testcase per check; warnings pass with a system-out note unless `--strict`; `info` = skipped).

### 4.4 Report JSON shapes

Use the same field names as the Mac so scripts and dashboards work on both:

- `CheckResult`: `id`, `title`, `status` (`pass|info|warn|fail`), `detail`, `source` (profile name, absent for built-in)
- `CheckReport`: `profile`, `file`, `pid`, `path`, `appName`, `results[]`, `error`, `checkedAt`, `seconds`
- `InstallReport`: `title`, `source`, `method` (`installer|gui|copy|observed`; on Windows add `msiexec|exe|msix`), `startedAt`, `endedAt`, `succeeded`, `exitStatus`, `installerOutput[]`, `preflight`, `changes`, `files[] {path, action: created|modified|removed|renamed, isDirectory}`, `fileCount`, `otherFiles[]`, `otherFileCount`, `filesRecorded`, `installLog[]`, `relocations[]` (Windows: use for "upgrade/repair of an existing product"), `apps[]`, `host`, `user`, `os`, `appscopeVersion`, `notes[]`
- `LogEvent` (NDJSON): `time`, `timeInferred`, `level`, `source {kind, name, path}`, `message`, `pid`, `process`

Dates: ISO 8601 with offset. JSON: pretty-printed, sorted keys, unescaped slashes.

---

## 5. CLI specification

Same commands and options as the Mac (see `README.md` for the full text of each `--help`). Windows-specific differences are noted.

```
appscope list [-s cpu|mem|pid|name|user|uptime] [--asc|--desc] [-f <text>] [-u <user>] [--mine]
              [-n <N>] [-t|--tree] [--json] [--wide] [-w|--watch] [--every <sec>] [--interval <sec>]
appscope profile <pid|name> | --path <exe or folder>  [--json] [--all-deps] [--no-files] [-o file.txt|.json] [--copy]
appscope logs <pid|name> [-f] [--since 10m|2h|1d|'2026-10-28 07:00'|07:00] [-n N] [-l level] [-g regex]
              [--source eventlog,files,crash] [--no-windows] [--by-name] [--json] [--sources]
              [-o file.txt|.log|.json|.ndjson|.zip] [--save] [--out dir] [--no-zip] [--copy]
appscope bundle <pid|name> [--since 1h] [-l level] [--out dir] [--no-zip] [--json]
appscope snapshot [<pid|name>] [--delay 3]        # default: the foreground window's process
appscope run [--name n] [--cwd dir] [--out dir] [--no-zip] [-q] -- <command> [args]
appscope run --relaunch <pid|name> [-y] [--force]
appscope check [<profile|pid|name>] [--checks dir] [--json] [--junit file] [--strict] [--no-builtin] [-q]
appscope check --init <target> [--write] | --list | --lint [files] | --keys
appscope export-config <pid|name> | --path <app> [--list [--json]] [-o dir] [--reg file] [--only keys]
              [--add keys] [--skip keys] [--include-secrets] [--no-files] [--hkcu-only|--hklm-only]
appscope install <file.msi|.msix|.exe> [--preflight] [--silent|--interactive] [--args "<installer args>"]
              [--json] [-o dir] [--no-files] [--no-export] [--settle 5]
appscope watch [--quiet 15] [--no-export] [-o dir]
appscope config [<setting> [<value>|--reset]] | --reset-branding
appscope version | help [<command>]
```

Windows notes: `--no-apple` becomes `--no-windows` (hide events from Windows/Microsoft providers). `snapshot` with no target uses `GetForegroundWindow` → `GetWindowThreadProcessId`, and refuses if the foreground is AppScope itself, the desktop (`explorer.exe` shell window), or the lock screen (the Mac refuses `loginwindow` for the same reason); with `--delay`, count down so the user can switch apps. Color output only when stdout is a console and `NO_COLOR` isn't set; enable VT processing on the console (`ENABLE_VIRTUAL_TERMINAL_PROCESSING`).

Usage errors print `error: <message>` and `Run 'appscope <command> --help' for usage.` and exit 64.

---

## 6. Desktop app specification

Follow `ui-mockup.html` (and screenshots, if you regenerate them).

Window: **brand bar** across the top (brand color background, logo mark, product name, owner, optional label at the right, accent-color rule underneath); the title bar in the brand color; a footer with the captures folder and version.

Toolbar (each with a hover description and shortcut): My Processes toggle · Refresh (Ctrl+R) · Install & Monitor (Ctrl+Alt+I) · Watch for Installs toggle (Ctrl+Alt+W) · Run All Checks (Ctrl+Shift+K) · Snapshot Foreground App (Ctrl+Shift+S, 3-second countdown) · Snapshot (Ctrl+S) · search box ("Filter processes (name, PID, publisher)").

Left: process table (icon + name, PID, CPU %, Memory), sortable, with a health dot for processes inspected this session, and a count line ("884 of 884 processes · 340 need admin").

Right, for the selected process: header (icon, product name, PID · user · path; badges: signature status, architecture, check summary that jumps to Health) and tabs:

| Tab | Content |
|---|---|
| Overview | Cards: Identity, Installation, Code Signature, Resources (live: CPU, memory, threads, handles, dependencies, network). Buttons: Export Configuration…, Copy, Export… |
| Output | Merged live logs; level filter, search/regex, source chips, hide Windows/Microsoft events, Pause, Copy, Export… (.txt/.json/.ndjson/.zip), Save to Evidence Folder |
| Dependencies | Every imported DLL: name, resolved path, kind (system/app/missing), who imports it; missing first |
| Logs & Files | Log files, folders, settings (registry keys and config files), data folders, service/task definitions, crash reports; Open and Show in Explorer |
| Network | Listening ports and connections for this process and the app's other processes; Refresh |
| Health | Built-in checks, then each matching check profile's results (Edit, Show in Explorer, Re-run); if none: "Create Profile from This Process" and "Show Checks Folder"; unreadable profiles listed with their errors |

Sheets/dialogs: **Export Configuration** (checkboxes for each setting with its value and why state/secret items are excluded; config files with what's left out; privacy/capability state; options; Save… / Export All…), **Run All Checks** (each profile, expandable, with the exit status the CLI would return; Export Report as JUnit/JSON/text), **Install & Monitor** (preflight card, then progress, then a summary with Open Report / Show Folder), **Settings** (General: captures and checks folders; Branding: names, colors, logo, live preview, reset; Appearance: System/Light/Dark with previews). Managed settings show a lock and "Set by your organization".

Every control gets a **hover description** that appears after about 0.25 s and stays until the pointer leaves.

Launch options for testing and screenshots (the Mac has these; keep them): `--select <pid>`, `--tab <name>`, `--sheet deploy|checks|settings|install:<path>`, `--settings-tab <name>`, `--filter <text>`, `--appearance light|dark`, `--debug-renders`.

---

## 7. Lessons from the Mac build (avoid these)

1. **Never block shared worker threads waiting on child processes.** The Mac's process runner blocked a pooled thread while the pipe readers sat queued on the same pool; under load (the test run, several background tasks) everything deadlocked. In .NET: use `Process` with async reads (`BeginOutputReadLine` or `StandardOutput.ReadToEndAsync`) and `WaitForExitAsync`, always with a timeout and kill on timeout; never `.Result`/`.Wait()` on the thread pool; run tool calls (`msiexec`, `winget`, `reg`, `schtasks`) through one helper that does this right.
2. **Live updates must not redraw the whole window.** A 2-second list refresh that re-rendered everything made hover descriptions vanish and cost CPU. Keep live data (process rows, live stats, streaming log lines) in separate observable objects so only the views that show them update; virtualize the process list with fixed row heights; don't re-sort or re-bind the whole collection when values didn't change. Measure idle CPU (target ≤ 3 %).
3. **Tooltips:** the standard tooltip service can be reset by unrelated redraws. If hover descriptions disappear, use a custom popup tied to pointer enter/leave on each control.
4. **Pick the right process for an app.** Choose the main executable (in the install folder, launched by the shell or a service), not crash handlers or renderers; the Mac's first screenshots selected Claude's crashpad handler by mistake. Prefer exact-case name matches.
5. **Settings files: merge, don't overwrite; never write placeholders over secrets.**
6. **Filter per-machine state and framework keys** out of exports by default (§3.11), or you deploy one machine's identity to every machine.
7. **Attribute install changes, and separate the rest.** Other apps write files during any install. Show "from this install" and "other activity" separately.
8. **Detect "it installed somewhere else / upgraded an existing copy".** On the Mac, PackageKit silently upgraded a stray copy of the app with the same bundle ID instead of installing to /Applications. On Windows, check ProductCode/UpgradeCode and existing Uninstall entries before installing, and report where files actually landed.
9. **Lingering system services aren't "an install in progress"** (§3.12).
10. **Deduplicate log lines** (installers log many lines twice) and don't drop or double lines when switching from history to follow.
11. **Always add file extensions on save** (`.mobileconfig` without its extension made macOS archive it on double-click; on Windows, a `.reg` or `.ps1` without its extension won't run or open correctly).
12. **Exit codes are part of the interface** (0/1/2/64); CI and MDM scripts depend on them.
13. **Make tests runnable in restricted environments:** write temp files to a project folder, not only `%TEMP%`; skip tests cleanly when a capability isn't available (ConPTY, Event Log access, elevation).
14. **Build harmless test installers** (the Mac has `make-test-installers.sh` / `remove-test-installs.sh`): a WiX MSI that installs a tiny app, a service set to manual, a scheduled task (disabled), registry settings, and a custom action that writes a file; an NSIS or Inno EXE; an MSIX signed with a test cert; plus a cleanup script. Test install monitoring against these, not real apps.
15. **Privacy of screenshots and reports:** reports include usernames, hostnames, paths, and the machine's process inventory (security agents included). Filter the process list for screenshots (`--filter`), and note in report READMEs what they contain before sharing.

---

## 8. Milestones

Mirrors the Mac plan; sizes assume one engineer working with Claude.

| # | Milestone | Done when |
|---|---|---|
| W0 | Solution, CI build, signing, CsWin32 set up | `appscope list` prints PIDs, names, paths |
| W1 | Process list (CLI): CPU, memory, user, tree, filter, sort, watch, JSON | Matches Task Manager for the user's own processes |
| W2 | Install profile: identity, install source (§3.3), signature (§3.4), DLL dependencies, launch mechanisms, ports, file links; `--json` | Correct for the reference set (§9) |
| W3 | Logs: Event Log, log files (with Restart Manager), WER; merged, follow, since, level, grep | `appscope logs -f` shows live errors from a deliberately failing test app |
| W4 | Evidence: export txt/json/ndjson/zip, `bundle`, `snapshot`, `run` on ConPTY, `--relaunch` | One command produces a shareable evidence zip |
| W5 | Desktop app v1: list + six tabs, export and snapshot buttons, branding, settings, light/dark | An engineer can do W1–W4 without the terminal |
| W6 | Health checks: built-ins, YAML check profiles, `check` with exit codes, JUnit, `--init`, Health tab, Run All Checks | A failing check shows red in the app and exits 1 in the CLI |
| W7 | Config export: registry/JSON/INI settings, classification, .reg, remediation scripts, file deploy script, detection rule, firewall rules, check profile; Export Configuration dialog | Exported settings applied on a second machine reproduce the setup; detection script returns 0 there |
| W8 | Install monitoring: preflight (MSI/MSIX/EXE), snapshot, USN/ETW recording, attribution, report, per-app export; watch mode | Installing the test MSI produces a report listing exactly its files, registry keys, service, and task |
| W9 | Admin mode (elevated relaunch), ADMX for managed settings, TUI (optional), docs | Works fully for services and other users' processes when elevated |
| W10 | Release: signed MSI, `.intunewin`, Intune deployment guide | Installed on 3 test machines via Intune |

The MVP is W0–W5. W6–W8 are the platform-engineering payoff, and they're what the team saw demoed on the Mac.

---

## 9. Reference test apps (acceptance set)

Pick ones your fleet actually runs; cover each install type:

| App | Why |
|---|---|
| Google Chrome (enterprise MSI) | MSI with services (`GoogleUpdater`), scheduled tasks, policies under `HKLM\SOFTWARE\Policies\Google\Chrome`, many child processes |
| Microsoft Teams (new) | MSIX, per-user, Electron-like process tree |
| Zoom Workplace | MSI or per-user EXE, service, network ports |
| Claude desktop | Per-user Squirrel/Electron install in `%LOCALAPPDATA%`, JSON config files, helper processes doing the networking |
| 7-Zip | Simple MSI/EXE, shell extension |
| Notepad++ | NSIS EXE, portable variant (tests "portable/unknown") |
| A Windows built-in (`notepad.exe`, `svchost.exe`) | Catalog-signed system binaries, services hosting |
| The organization's security agent | Service running as SYSTEM, protected process (tests "needs admin" handling; read-only) |
| AppScope itself | Its own MSI should appear correctly in its own install report |

---

## 10. Security and handling notes

- AppScope only reads, except: `run --relaunch` (stops and restarts a process, asks first), `install` (runs an installer the user chose), Export Configuration (writes files the user asked for), and the generated scripts (which an admin deploys deliberately). Keep it that way.
- Generated scripts must be readable (no obfuscation, no encoded commands), log what they change, back up what they replace, and exit non-zero on failure.
- Never include secrets in exports by default; never upload anything.
- The tool's reports contain host inventory. Follow your organization's handling rules for them, and for moving this project and its documents between sites.

---

## 11. Starter prompt for your Claude

> I'm building **AppScope for Windows**, a Windows version of a macOS tool for platform engineers. The attached folder has the full handoff: start with `docs/WINDOWS-PORT.md`, then `README.md` for the exact behavior of each command, `ui-mockup.html` for the UI, `checks/` for the check profile format, and `branding/BRANDING.md` for names and colors.
>
> Use C# on .NET 8 with CsWin32 for Win32 calls, System.CommandLine for the CLI, WPF for the desktop app, and xUnit for tests, with the solution layout in §2. Keep all logic in `AppScope.Core`; the CLI and app are thin front ends.
>
> Work milestone by milestone (§8), starting with W0–W1. For each milestone: write the code, write tests, build, run the tests, and show me the results before moving on. Keep the shared formats in §4 identical to the Mac version, and follow the lessons in §7. When something needs admin rights, make it work unelevated with a clear note, and add the elevated path separately. Ask me before choosing anything that changes a shared format or adds a dependency.
