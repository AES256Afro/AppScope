# Roadmap from 0.1.0

Picks up where `PLAN.md` §5 leaves off. M0 to M6 shipped in 0.1.0. Work lands as one pull request per milestone on `AES256Afro/AppScope`.

| # | Milestone | Done when | State |
|---|---|---|---|
| M6.1 | Rebrand and licence | No `com.example` or placeholder organization left outside tests and examples; `LICENSE` present; `make brand && make test && make app` pass | Done (this PR) |
| M6.2 | Review fixes | Every confirmed finding in [Review of 0.1.0](#review-of-010) fixed or recorded as won't-fix with a reason; tests added for each fix | Done (PR #2) |
| M7 | Privileged helper | `appscope profile` and the app show CPU, memory, arguments, open files, sockets and launchd state for a root LaunchDaemon (for example `syslogd`) once the helper is approved; without it, output is unchanged | Built (PR #4); live test waits on approval |
| M8 | `appscope tui` | Process list, filter, sort, and a detail pane for the selected process, in a plain ANSI renderer over SSH; quits cleanly and restores the terminal on Ctrl-C | Done (PR #3) |
| M9 | Release | `make release-app` produces a Developer ID signed, hardened, notarized and stapled `AppScope.app` with the CLI inside, zipped for a GitHub release; a cask in `AES256Afro/homebrew-tap` installs it and the app opens | Planned |
| D | Demo on getnerp.com | appscope.getnerp.com shows the app's window over made-up processes, with an "All demos" link, and a card on the getnerp.com index | Planned |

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
