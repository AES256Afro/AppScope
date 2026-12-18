# Roadmap from 0.1.0

Picks up where `PLAN.md` §5 leaves off. M0 to M6 shipped in 0.1.0. Work lands as one pull request per milestone on `AES256Afro/AppScope`.

| # | Milestone | Done when | State |
|---|---|---|---|
| M6.1 | Rebrand and licence | No `com.example` or placeholder organization left outside tests and examples; `LICENSE` present; `make brand && make test && make app` pass | Done (PR #1) |
| M6.2 | Review fixes | Every confirmed finding in [Review of 0.1.0](#review-of-010) fixed or recorded as won't-fix with a reason; tests added for each fix | Done (PR #2) |
| M7 | Privileged helper | `appscope profile` and the app show CPU, memory, arguments, open files, sockets and launchd state for a root LaunchDaemon (for example `syslogd`) once the helper is approved; without it, output is unchanged | Built (PR #4); live test waits on approval |
| M8 | `appscope tui` | Process list, filter, sort, and a detail pane for the selected process, in a plain ANSI renderer over SSH; quits cleanly and restores the terminal on Ctrl-C | Done (PR #3) |
| M9 | Release | `make release-app` produces a Developer ID signed, hardened, notarized and stapled `AppScope.app` with the CLI inside, zipped for a GitHub release; a cask in `AES256Afro/homebrew-tap` installs it and the app opens | Planned |
| E1 | Export that is safe to deploy | Exported files and plist values carry no source-user paths (rewritten to the target user's home when the script runs), runtime-state files are left out by default, no host name in the output | Done (PR #6) |
| E2 | Installer package | `export-config --pkg` writes a flat `.pkg` that installs the settings script plus a login agent, so the console user gets the setup at once and every later user at first login; signed when a Developer ID Installer identity is given or found | Done (PR #6); signing waits on the certificate |
| E3 | How to get the app itself | The export records where the app came from and what it needs on the target (macOS version, CPU types, libraries outside the bundle, extensions, jobs) and writes the matching Jamf and Intune steps; `--with-app` puts the app in the `.pkg` | Done (PR #6) |
| E4 | Verify on the target | Standalone Jamf extension attribute and Intune custom attribute scripts (no AppScope needed on the target) report PASS or the first failures: app present, version, team, notarization, profile installed, preference and file drift | Done (PR #6) |
| E5 | Proven without Jamf | Documented test on a macOS VM or second account: install the profile by hand, run the `.pkg`, run the check script; then once on Jamf Pro and Intune trials | Waits on a test Mac or VM |
| G1 | Export guide | Every export writes `guide.html`: what each file holds for this app, what it is for, what it can't do, how to use it in Jamf Pro, Intune, other MDMs and by hand, and what the app needs on the target | Done (PR #6) |
| G2 | Hand-holding in the app | The Export Configuration sheet explains each output before you write it, offers the package, and opens the guide afterwards | Done (PR #6) |
| G3 | How AppScope works | A one-page visual guide (`docs/guide/index.html`): what it does, the features, the workflow from inspecting to deploying to checking, what it can't do | Done (PR #6) |
| E6 | Settings in databases | Read app settings kept in SQLite or LevelDB (common for Electron apps) and report them as "not deployable, set by hand" with the key names, so the guide lists exactly what a person must still do | Planned |
| E7 | Compare two Macs | `appscope diff-config <export> ` on a target Mac shows each preference and file value that differs from the export, for support cases where "it works on mine" | Planned |
| D | Demo on getnerp.com | appscope.getnerp.com shows the app's window over made-up processes, with an "All demos" link, and a card on the getnerp.com index | Done (getnerp-demos edfa989) |
| G4 | Help in the app | Help › AppScope Guide and `appscope guide`: what each export choice is for, how seven kinds of apps export and deploy, a worked example, signing; an ⓘ with documentation links on each export section; `--no-guide` and a toggle to skip `guide.html` | Done (PR #7) |
| P1 | Group by app | A "Group by app" view in the process list: one root row per app (the one Export Configuration works on, marked), its helpers nested under it and labelled by role (renderer, GPU, network, XPC service, login item), from the helper's place inside the app bundle, Electron's `--type=` argument and the parent PID; a small diagram of how they connect (the Processes tab); rows keep their place while CPU changes (Keep Rows in Place, and while the pointer is over the list); sort by name, PID, CPU or memory in both views; `appscope list --by-app` | Done (this PR) |

## M7: privileged helper

- A launchd daemon shipped inside the app (`Contents/MacOS/appscope-helper`, plist in `Contents/Library/LaunchDaemons/com.aes256.appscope.helper.plist`), registered with `SMAppService.daemon(plistName:)`.
- Read-only XPC interface: task info (CPU time, memory, threads), arguments and working directory, `lsof` for given PIDs, `launchctl print system/<label>`. Never the environment (it holds tokens). No general command runner.
- The helper accepts a connection only from code signed by team U7X9DNSQ7Z with identifier `com.aes256.appscope` or `com.aes256.appscope.cli` (`NSXPCConnection.setCodeSigningRequirement`, macOS 13). The client in turn only talks to a helper signed by that team as `com.aes256.appscope.helper`. The CLI ships inside the app at `Contents/Helpers/appscope`.
- AppScopeKit asks the helper only when its own call came back restricted, and falls back silently when the helper is absent, so ad-hoc builds and `swift test` behave as today.
- Owner step: approve the helper once in System Settings > General > Login Items & Extensions. The app opens that pane for you (`SMAppService.openSystemSettingsLoginItems()`); direct link: `x-apple.systempreferences:com.apple.LoginItems-Settings.extension`.

## M8: `appscope tui`

- Plain ANSI renderer, no dependency. Alternate screen, raw mode through `termios`, restored on exit and on SIGINT, SIGTERM and SIGWINCH redraw.
- Keys: arrows or j/k to move, `/` to filter, `s` to cycle sort, Enter for the detail pane (identity, install source, signature, ports), `l` for the last log lines, `q` to quit.
- Reuses `ProcessSampler`, `ProcessQuery` and `Profiler`; refresh every 2 seconds like the app.

## M9: release

- `make release-app SIGN_IDENTITY=... NOTARY_PROFILE=notary`: release build of both products, CLI copied into `Contents/Resources/bin/appscope`, signed inside-out with the hardened runtime and a timestamp, zipped, submitted with `xcrun notarytool submit --keychain-profile notary --wait`, stapled, zipped again.
- Signing identity: "Developer ID Application" for team U7X9DNSQ7Z in the login keychain (`security find-identity -v -p codesigning`). Notary credentials: keychain profile `notary`. To create one: make an app-specific password at https://account.apple.com (Sign-In and Security > App-Specific Passwords), then run `xcrun notarytool store-credentials notary --apple-id <id> --team-id U7X9DNSQ7Z`.
- A signed `.pkg` for MDM needs a "Developer ID Installer" certificate, which this Mac does not have. Create it at https://developer.apple.com/account/resources/certificates/add (choose Developer ID Installer), then `productbuild --sign "Developer ID Installer: ..."`. Until then the release is a notarized zip; MDM tools can deploy a zip-wrapped app, and the cask covers Homebrew.
- Cask `appscope` in `AES256Afro/homebrew-tap`, url `https://github.com/AES256Afro/AppScope/releases/download/v#{version}/AppScope-#{version}.zip`, so the tap's bump workflow picks up later releases.

## Review of 0.1.0

Two review passes on 2026-12-18 (library and CLI; app and packaging). Regression tests are in `Tests/AppScopeKitTests/ReviewFixTests.swift`.

### Fixed

| Finding | Fix |
|---|---|
| `deploy-config-files.sh` run as root wrote and `chown`ed through symlinks in the user's home (a planted `config.json -> /etc/sudoers` gave the user that file) | As root the script re-runs itself as the logged-in user with `sudo -u`; no `chown` left |
| Non-JSON config files (YAML, INI, TOML, .conf, XML) were exported with their secrets | Line scan for secret keys and values; such a file is left unselected and skipped by the script unless `--include-secrets` |
| Secrets nested inside a plist dictionary or array were exported (`Accounts = {work = {token = …}}`) | Classification walks nested values |
| `pkgutil --file-info` parsing kept only the last of several owning packages | New block on each `pkgid`; header volume kept |
| A required check that couldn't be evaluated passed (`notarized: true` on an ad-hoc app exited 0) | Fails with "couldn't check: …"; ad-hoc, development and unsigned code counts as not notarized; process checks on an app that isn't running stay informational because `running:` covers them |
| `listening:` failed instead of "unknown" when lsof could see neither the process nor its helpers | An empty helper list no longer counts as visible |
| `appscope check <pid>` for a missing process exited 1 ("a check failed") | Exits 2 |
| `max_memory: inf` crashed `--lint` | Out-of-range sizes are rejected |
| `Shell.run` could wait forever on a background child holding the output pipe, even after its timeout | Pipe wait bounded to 5 s after exit |
| A followed file with no newlines grew memory by 1 MB per poll | Lines capped at 256 KB |
| `install` trashed the old app before the new copy finished | Copies beside it first, swaps after, puts the old copy back if the swap fails |
| Package preflight followed symlinks in a package's scripts (`postinstall -> ~/.ssh/id_ed25519` landed in the report) | Regular files only |
| YAML comments: an apostrophe in a plain value, `\"`, a tab before `#`, `''` | Fixed |
| Log text could send escape sequences (OSC 52 clipboard, window title) to the reader's terminal | Control characters shown as `␛` / `�` |
| App: moving through the list started a profile and a `log show` per row | Selection debounced 200 ms |
| App: `collector.follow`, `.zip` log export and the Export Configuration load ran on the main thread | Moved to background queues |
| App: a paused log view buffered without limit | Buffer capped at 5,000 entries |
| App: quitting during Install & Monitor or while watching lost the recording without a word | Quit asks first |
| App: refresh and log timers stalled while scrolling or in a menu | Timers run in `.common` mode |
| `nonisolated(unsafe)` needs Swift 5.10 but the manifest said 5.9 | Tools version 5.10 |
| No CI | `.github/workflows/ci.yml`: `make test`, `make release app` on macOS 15 |
| README claimed nothing about evidence contents | README says bundles are not redacted |

### Left for later

| Finding | Why / where |
|---|---|
| No breadcrumbs for Full Disk Access, admin approval or logging profiles; GUI text says "try sudo" | M7: the helper adds the approval flow, and the same PR adds Full Disk Access detection and System Settings links |
| The 2 s refresh rewrites the whole row array and the list observes all of `AppState` | Works at 750 rows; worth doing with Swift 6 strict concurrency, not before |
| Swift 6 strict concurrency (non-Sendable `LogCollector` crossing actors) | Builds clean in Swift 5 mode |
| PID reuse can show a new process's numbers under the old header | Rare; needs a start-time check per sample |
| `Shell.run` holds all output in memory (`log show --debug --since 1d`) | Callers pass short windows |
| `appscope run`: master fd closed while the reader may still write after 2 s | Suspected, not reproduced |
| Notarization requirement check may do an online ticket lookup | Suspected; would contradict "no network" and needs a timeout |
| Reading `~/Library/Containers/<id>` from a Developer ID build may raise the "access data from other apps" prompt | Check after M9's first signed build |
| `log stream` children outlive a quit until their next write | They exit on SIGPIPE |
| PLAN.md M2 items never built: runtime-loaded libraries, interpreter detection, environment, TCC grants, `spctl` assessment, `profiles show` matching | Backlog; environment comes with M7 |

## Deploying an app with the same setup (Jamf, Intune)

Goal: from a Mac where an app is installed and set up correctly, produce what Jamf Pro or Intune needs to put the same app with the same setup on other Macs, and a way to prove it landed.

### What `export-config` does today

Tried on 2026-12-18 against two installed apps (an Electron app with JSON settings, and a sandboxed app that has never changed a setting).

| Part | What it writes | Deployable by |
|---|---|---|
| Preferences (`~/Library/Preferences`, container prefs, `/Library/Preferences`) | `<bundle-id>.plist` and a `.mobileconfig` (managed, or `--set-once`) | Jamf: Configuration Profiles › Upload, or Application & Custom Settings. Intune: Templates › Custom, or Preference file |
| Privacy (PPPC) | Payload for the services the app's entitlements and Info.plist ask for | Same profile |
| Login and background items, system extensions, notifications | Payloads in the same profile | Same profile |
| Config files in Application Support (JSON merged, other formats replaced) | `deploy-config-files.sh`, run as root, writes as the logged-in user | Jamf policy script, Intune shell script |
| Proof | `check-profile.yaml` | `appscope check` on the target |

The profile side is sound: it uses Apple's payload types, leaves secrets and per-Mac state out, and can be signed (`--sign`).

### Gaps found, and what closed them (PR #6)

| # | Gap | State |
|---|---|---|
| 1 | Source-user paths copied to other Macs (28 values in the Electron app's export) | Fixed: config files carry a placeholder the script replaces with each target user's home; preferences naming the home folder are classed as this Mac's state; comments and `deploy-plan.json` show `~`. A re-export of the same app has no home path in any file |
| 2 | Runtime state exported as config | Fixed: files named like runtime state (marks, downloads, temp lists, registries) and files left with no settings once timestamps, account-keyed objects, IDs and temp paths are removed are off by default, with the reason shown; `--add-file` overrides. The same app now exports 2 of 17 files |
| 3 | No package | Fixed: `--pkg` builds a product archive with the script and a login agent; `--pkg-sign` or a keychain identity signs it |
| 4 | The app itself isn't covered | Fixed: the guide says where the app came from and how to get it there per platform, and lists what the target needs (macOS version, CPU types, outside libraries, helpers, extensions); `--with-app` packages this Mac's copy |
| 5 | Only the logged-in user gets the files | Fixed: the package's login agent runs the script with `--once` for every user at login; the profile lists the agent as a managed login item |
| 6 | No proof loop on the target | Fixed: Jamf extension attribute and Intune custom attribute scripts, plain bash, no AppScope needed |
| 7 | Not yet tried in an MDM | Open (E5): needs a test Mac or VM, then Jamf Pro and Intune trials |
| 8 | Host name in the README | Fixed |

Also found and fixed while testing: long file paths were classed as secrets (so folder settings were dropped); a whole-file secret (a JSON array of tokens) could slip through `deployableContents`; MDM agents keep scripts in root-only folders, so the script now hands the user a temporary copy instead of re-running `$0`; Jamf's positional arguments were read as a user name.

### Things an export can never carry

- Secrets, tokens, licences and signed-in accounts (keychain, OAuth caches): left out on purpose; the target signs in itself.
- Settings kept in databases (SQLite, LevelDB, IndexedDB used by Electron apps) or on the vendor's server.
- Camera, microphone and screen recording grants: MDM can deny them or let standard users approve screen recording, not grant them (Apple's rule).
- A configuration profile installs silently only through MDM. Opened by hand it needs approval in System Settings › General › Device Management.

### What is needed from outside

| Need | Why | Where |
|---|---|---|
| Developer ID Installer certificate | Sign the `.pkg`: optional for Jamf and Intune's macOS app (PKG) type, required for Intune's line-of-business type | https://developer.apple.com/account/resources/certificates/add, choose "Developer ID Installer", then install it in the login keychain |
| A test target | Prove the round trip without Jamf | A second user account on this Mac, or a macOS VM in UTM (https://getutm.app/) |
| Jamf Pro and Intune test tenants (later) | Prove the import and the scoped install | https://www.jamf.com/request-trial/ and https://www.microsoft.com/en-us/security/business/microsoft-intune |

### Order

E1 to E4 and G1 to G3 landed together in PR #6. Next: E5 (a round trip on a second user account or a VM, then Jamf Pro and Intune trials), M9 (signed, notarized release), then E6 (report settings kept in databases so the guide can list what a person must still set by hand) and E7 (compare a Mac against an export).

### How a person tests a rollout without Jamf (E5)

1. On this Mac: `appscope export-config <App> --pkg` and open `guide.html`.
2. On the test Mac (a second account, or a VM in [UTM](https://getutm.app/)): install the app the way the guide's "Getting the app there" says, then `sudo installer -pkg <App>-settings-<export>.pkg -target /`.
3. Log in as a user who has never opened the app: the login agent applies the setup once. `~/Library/Application Support/AppScope/Applied/` holds the marker.
4. `sudo ./jamf-extension-attribute.sh` should print `<result>FAIL: profile … not installed</result>` until the profile is installed (by MDM, or by hand for preferences), then `PASS`.
5. Open the app and compare its settings with the source Mac.
