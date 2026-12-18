# Roadmap from 0.1.0

Picks up where `PLAN.md` §5 leaves off. M0 to M6 shipped in 0.1.0. Work lands as one pull request per milestone on `AES256Afro/AppScope`.

| # | Milestone | Done when | State |
|---|---|---|---|
| M6.1 | Rebrand and licence | No `com.example` or placeholder organization left outside tests and examples; `LICENSE` present; `make brand && make test && make app` pass | Done (this PR) |
| M6.2 | Review fixes | Every confirmed finding in [Review of 0.1.0](#review-of-010) fixed or recorded as won't-fix with a reason; tests added for each fix | Planned |
| M7 | Privileged helper | `appscope profile` and the app show environment, open files and sockets for a root LaunchDaemon (for example `syslogd`) once the helper is approved; without it, output is unchanged | Planned |
| M8 | `appscope tui` | Process list, filter, sort, and a detail pane for the selected process, in a plain ANSI renderer over SSH; quits cleanly and restores the terminal on Ctrl-C | Planned |
| M9 | Release | `make release-app` produces a Developer ID signed, hardened, notarized and stapled `AppScope.app` with the CLI inside, zipped for a GitHub release; a cask in `AES256Afro/homebrew-tap` installs it and the app opens | Planned |
| D | Demo on getnerp.com | appscope.getnerp.com shows the app's window over made-up processes, with an "All demos" link, and a card on the getnerp.com index | Planned |

## M7: privileged helper

- A launchd daemon shipped inside the app (`Contents/MacOS/appscope-helper`, plist in `Contents/Library/LaunchDaemons/com.aes256.appscope.helper.plist`), registered with `SMAppService.daemon(plistName:)`.
- Read-only XPC interface: process arguments and environment, working directory, task info, and `lsof` for given PIDs. No general command runner.
- The helper accepts a connection only from code signed by team U7X9DNSQ7Z with identifier `com.aes256.appscope` or `com.aes256.appscope.cli` (`NSXPCConnection.setCodeSigningRequirement`, macOS 13).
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

Filled in by the M6.2 pull request.
