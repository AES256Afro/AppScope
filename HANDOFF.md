# AppScope — Handoff

**Version:** 0.1.0 · **Platform:** macOS 13+ · **Language:** Swift 5.9 / SwiftUI · **Dependencies:** none (Apple frameworks only)

This package is a clean copy of AppScope: full source, tests, docs, and brand artwork. Since the rebrand (`docs/ROADMAP.md`, M6.1) it ships as AES256Afro's, bundle ID `com.aes256.appscope`, MIT licence. Colors are still the neutral palette (see [Make it yours](#make-it-yours)).

---

## 1. What it is

A process inspector and install-verification tool for macOS platform engineers. For any app on a Mac it answers: **is it installed correctly, is it running correctly, and how do I prove it or reproduce the setup elsewhere?**

Pick a process and see where it came from (pkg, Homebrew, App Store, MDM, manual), who signed it, what it links against (and what's missing), how it's launched, what it's logging, which ports and files it holds, and whether it passes health checks. Then export evidence, export its configuration as an MDM profile, or install something while recording every change it makes.

Two front ends over one core library:

| Product | What it is |
|---|---|
| `appscope` | CLI for terminals, SSH, scripts, CI, and MDM detection scripts |
| `AppScope.app` | SwiftUI desktop app: process list on the left, tabs for the selected process on the right |
| `AppScopeKit` | The shared library; all logic lives here |

Everything runs locally: no server, no telemetry, no network calls.

## 2. Quick start

```bash
make test        # 108 tests; works with Xcode or just the Command Line Tools
make release     # builds .build/release/appscope
make app         # builds build/AppScope.app (ad-hoc signed)
make run-app     # builds and opens the app
```

Try the CLI:

```bash
.build/release/appscope list
.build/release/appscope profile Finder
.build/release/appscope logs Finder --since 10m
.build/release/appscope check Finder
```

`README.md` documents every command and option.

## 3. Status

| Milestone | State |
|---|---|
| M0–M6: scaffolding, process list, install profile, logs, capture/export, GUI app, health checks | **Done**; also `export-config`, `install`, `watch`, `config` |
| M7: privileged helper (`SMAppService` + XPC) for root processes | **Built** (`AppScopeKit/PrivilegedHelper.swift`, `Sources/appscope-helper`, Settings › General); needs a Developer ID build (`make app SIGN_IDENTITY=...`) and one approval in Login Items |
| M8: `appscope tui` | **Done** (state and drawing in `AppScopeKit/TUI.swift`, terminal handling in `appscope/TUICommand.swift`) |
| M9: release (Developer ID signing, notarized `.pkg`, Homebrew tap, MDM guide) | Not started |

The plan from here, with done-when criteria per milestone, is `docs/ROADMAP.md`.

Verified for this package: `make test` (108 tests in 32 suites, all passing) and `make app` both succeed on macOS 26 with the rebranded sources and regenerated artwork.

Known limits without the helper (M7) turned on: processes owned by other users or root show no CPU, memory, arguments, open files or sockets. The helper never returns environments.

## 4. Repository layout

```
Package.swift            SwiftPM: AppScopeKit (library), appscope (CLI), AppScopeApp (GUI), tests
Makefile                 build / test / app / brand / install targets
Sources/AppScopeKit/     core library (process data, profiles, logs, evidence, checks, deploy, install monitoring)
Sources/appscope/        CLI commands (one file per command)
Sources/AppScopeApp/     SwiftUI app
Tests/AppScopeKitTests/  swift-testing suites
Packaging/Info.plist     app bundle template (version filled in by `make app`)
branding/                icon, wordmarks, generator (make-brand.swift), BRANDING.md, ABOUT.md
checks/                  check profile template and examples (Chrome, Zoom)
scripts/                 screenshot capture, test installers, Markdown→rich-text helper
docs/WINDOWS-PORT.md     spec and milestone plan for a Windows version (C#/.NET 8)
ui-mockup.html           UI layout reference (open in a browser)
PLAN.md                  original design, architecture, milestones, risks
```

`README.md` → "Layout" describes each source file.

## 5. Make it yours

Chosen values since M6.1: product AppScope, organization AES256Afro, bundle ID and preferences domain `com.aes256.appscope`, test installers `com.aes256.appscope.sample`. Colors and artwork are still the neutral defaults. To change any of them, edit:

| What | Where | Value |
|---|---|---|
| Product name | `Sources/AppScopeKit/Version.swift` (`defaultProductName`), `Packaging/Info.plist` | AppScope |
| Organization line | `Version.swift` (`defaultOrganization`), `Packaging/Info.plist` (copyright), `branding/make-brand.swift` (wordmark subtitle) | AES256Afro |
| Bundle ID and preferences domain | `Version.swift` (`preferencesDomain`), `Packaging/Info.plist`, `Sources/AppScopeKit/DeployProfile.swift` (`identifierPrefix`) | `com.aes256.appscope` |
| Test-installer identifiers | `scripts/make-test-installers.sh`, `scripts/remove-test-installs.sh` | `com.aes256.appscope.sample` |
| Brand colors | `Sources/AppScopeKit/Branding.swift` defaults, `branding/make-brand.swift` palette, `ui-mockup.html` | Blue `#1E3A5F`, accent `#E8590C` |
| Icon and wordmarks | Edit `branding/make-brand.swift`, then `make brand` | (generated) |
| Windows registry paths | `docs/WINDOWS-PORT.md` §4 | `HKCU\Software\AES256Afro\AppScope` |

The name, organization, label, colors, and logo can also be changed **at runtime** without rebuilding, per user (`appscope config brand.name "…"`) or fleet-wide through an MDM configuration profile for the preferences domain. See `branding/BRANDING.md`.

After changing colors, update the expectations in `Tests/AppScopeKitTests/EvidenceTests.swift` (`defaultsAndKeys`, `readableTextOnBrandColors`) and run `make test`.

## 6. Key design decisions

- **No third-party packages.** Builds offline; YAML for check profiles is a small built-in subset parser (`YAML.swift`).
- **System tools behind a timeout.** `lsof`, `log`, `launchctl`, `codesign`, `pkgutil` run through `Shell.swift` with timeouts so the UI never hangs on a slow tool.
- **One evidence format.** CLI and app write the same folder + zip with a SHA-256 manifest (`Evidence.swift`).
- **Secrets are blanked by default** in config exports (`AppSettings.swift` classifies setting / secret / per-Mac state); `--include-secrets` opts in.
- **Managed settings win.** Any setting can be locked by an MDM profile; the app shows locked values as read-only.
- **Live UI redraws narrowly.** The 2-second process refresh and streaming logs update only the views that changed.

## 7. Before wider release

- [x] Replace the placeholders in §5 (colors kept)
- [x] Choose a licence and add a `LICENSE` file (MIT)
- [ ] Developer ID signing and notarization (`make app` only ad-hoc signs)
- [ ] Decide whether exported evidence needs a header or marking for your organization
- [ ] Review what evidence contains before sharing it: usernames, hostnames, paths, and the machine's process list
- [ ] Open questions in `PLAN.md` §7 (evidence sync, central check profiles, secret scrubbing)

## 8. What was removed from this copy

- Git history, build output, editor/assistant settings, and `.DS_Store` files
- Screenshots (they showed the original branding and a user account name); regenerate with `scripts/take-screenshots.sh`
- The previous organization's name, identifiers, color palette, and brand-specific guidance; the icon and wordmarks were regenerated with the neutral palette

## 9. Suggested next steps

1. Rebrand (§5), then `make brand && make test && make app`.
2. Run the reference app set in `PLAN.md` §6 on a test Mac.
3. M7 privileged helper, so root daemons and other users' processes profile fully.
4. M9 release: signing, notarized `.pkg`, MDM deployment guide.
5. Optional: Windows version, following `docs/WINDOWS-PORT.md` (includes a starter prompt in §11).
