# About AppScope

## Why it was created

Platform engineers who deploy and support software on managed Macs keep asking the same questions: *Is this app installed correctly? Is it actually running? Where did it come from? What is it logging, and why did it crash?* Answering them today means stitching together half a dozen tools (Activity Monitor, Console, Terminal commands like `lsof`, `codesign`, `pkgutil` and `launchctl`, plus digging through Library folders), each showing one piece, none of them saving what you found in a form you can hand to someone else.

AppScope puts that investigation in one place and makes the result shareable. Point it at any running app (or an installed one that isn't running) and it tells you how the app got onto the Mac, whether it's trustworthy and intact, what it depends on, how it's launched, what it's doing on the network, and what it's writing to its logs, then saves all of it as an evidence package you can attach to a ticket.

## What it does

- **Process list.** Every running process with CPU, memory, threads and uptime, like Activity Monitor, plus which app each helper belongs to and a health indicator for apps you've inspected.
- **Install profile.** Where the app lives and how it got there: the installer package receipt (including MDM-delivered packages), Homebrew, the Mac App Store, or a download, with managed-preference files pushed by MDM.
- **Trust and integrity.** Code signature, signer and Team ID, Apple notarization, hardened runtime, and whether the running copy still matches what's on disk.
- **Dependencies.** Every library and framework the app links to, resolved the way macOS's loader does, with anything missing flagged along with what needs it.
- **Launch and network.** The launchd job that starts it, whether it's loaded and running, and the ports it listens on and connections it holds.
- **Live logs in one view.** The macOS unified log, wherever its output goes, its log files and new crash reports, merged in time order and followed live, with filtering, search, copy and export.
- **Health checks.** Pass/warn/fail answers to "is it installed and running correctly?" (signature, notarization, missing libraries, running from a temporary copy, Rosetta, launchd state, recent crashes), with per-app expectations coming next.
- **Evidence capture.** One click (or `appscope snapshot`) saves the profile, logs, raw log files, crash reports and configuration to a per-app folder with a SHA-256 manifest and a zip, ready to attach to a ticket. A capture mode can also record a command's terminal output from launch.

AppScope comes as a Mac app and as an `appscope` command for Terminal, SSH sessions and scripts; both are built on the same core, so they give the same answers. It only observes: the one exception is relaunching a process under capture, which always asks first and refuses jobs that launchd manages.

## Who it's for

Platform and endpoint engineers, IT support, and anyone validating software deployments on macOS: checking a new package rolled out correctly, troubleshooting an app that won't start or keeps crashing, or gathering evidence for a vendor or security review.

*Built under Platform Engineering. Internal tool.*
