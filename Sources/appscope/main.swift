import Foundation
import AppScopeKit

let usage = """
\(AppScope.productName) \(AppScope.version) — inspect running processes on macOS
\(AppScope.organization)

USAGE: appscope <command> [options]

COMMANDS:
  list       List running processes (alias: ls)
  profile    Install profile of a process or app: source, signing, dependencies, launchd, logs
  logs       Merged unified log, stdout/stderr, log files, and crash reports (--follow to stream)
  bundle     Save profile, logs, raw log files, and crash reports to an evidence folder + zip
  snapshot   Capture the frontmost app (or a named one) to its folder in the captures directory
  run        Run a command (or --relaunch a process) on a captured pseudo-terminal
  export-config  Export an app's settings as .plist / .mobileconfig (+ privacy, login-item payloads) for Jamf or Intune
  install    Install a .pkg/.dmg/.zip while recording every change; report + profiles (--preflight to just inspect)
  watch      Notice installs AppScope didn't start and write the same before/after report
  check      Run per-app check profiles (pass/warn/fail; exit 1 on failure, for CI and MDM)
  config     Show or set saved settings (captures-dir, checks-dir, branding)
  tui        Full-screen process list with profile and logs (for SSH sessions)
  guide      Write the AppScope guide (what each export is for, how kinds of apps deploy, signing)
  version    Print the version
  help       Show help for a command

Run 'appscope help <command>' for command options.
"""

func fail(_ message: String, help command: String? = nil) -> Never {
    let hint = ["appscope", command, "--help"].compactMap { $0 }.joined(separator: " ")
    FileHandle.standardError.write(Data("error: \(message)\n\nRun '\(hint)' for usage.\n".utf8))
    exit(64) // EX_USAGE
}

var args = Arguments(Array(CommandLine.arguments.dropFirst()))
let command = args.popCommand()

switch command {
case "list", "ls":
    if args.flag("-h", "--help") { print(ListCommand.usage); exit(0) }
    do {
        let cmd = try ListCommand(&args)
        exit(try cmd.run())
    } catch let error as UsageError {
        fail(error.description, help: "list")
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        exit(1)
    }

case "profile":
    if args.flag("-h", "--help") { print(ProfileCommand.usage); exit(0) }
    do {
        let cmd = try ProfileCommand(&args)
        exit(try cmd.run())
    } catch let error as UsageError {
        fail(error.description, help: "profile")
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        exit(1)
    }

case "bundle":
    if args.flag("-h", "--help") { print(BundleCommand.usage); exit(0) }
    do {
        let cmd = try BundleCommand(&args)
        exit(try cmd.run())
    } catch let error as UsageError {
        fail(error.description, help: "bundle")
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        exit(1)
    }

case "run":
    if args.flag("-h", "--help") { print(RunCommand.usage); exit(0) }
    do {
        let cmd = try RunCommand(&args)
        exit(try cmd.run())
    } catch let error as UsageError {
        fail(error.description, help: "run")
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        exit(1)
    }

case "snapshot":
    if args.flag("-h", "--help") { print(BundleCommand.snapshotUsage); exit(0) }
    do {
        let cmd = try BundleCommand(&args, snapshot: true)
        exit(try cmd.run())
    } catch let error as UsageError {
        fail(error.description, help: "snapshot")
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        exit(1)
    }

case "export-config":
    if args.flag("-h", "--help") { print(ExportConfigCommand.usage); exit(0) }
    do {
        let cmd = try ExportConfigCommand(&args)
        exit(try cmd.run())
    } catch let error as UsageError {
        fail(error.description, help: "export-config")
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        exit(1)
    }

case "install":
    if args.flag("-h", "--help") { print(InstallCommand.usage); exit(0) }
    do {
        let cmd = try InstallCommand(&args)
        exit(try cmd.run())
    } catch let error as UsageError {
        fail(error.description, help: "install")
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        exit(1)
    }

case "watch":
    if args.flag("-h", "--help") { print(WatchCommand.usage); exit(0) }
    do {
        let cmd = try WatchCommand(&args)
        exit(try cmd.run())
    } catch let error as UsageError {
        fail(error.description, help: "watch")
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        exit(1)
    }

case "check":
    if args.flag("-h", "--help") { print(CheckCommand.usage); exit(0) }
    do {
        let cmd = try CheckCommand(&args)
        exit(try cmd.run())
    } catch let error as UsageError {
        fail(error.description, help: "check")
    } catch let error as CheckProfileError {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        exit(2)
    } catch let error as ProfileError {
        // No such process, or it exited while being checked: nothing was checked, so not exit 1.
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        exit(2)
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        exit(1)
    }

case "config":
    if args.flag("-h", "--help") { print(ConfigCommand.usage); exit(0) }
    do {
        let cmd = try ConfigCommand(&args)
        exit(try cmd.run())
    } catch let error as UsageError {
        fail(error.description, help: "config")
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        exit(1)
    }

case "logs":
    if args.flag("-h", "--help") { print(LogsCommand.usage); exit(0) }
    do {
        let cmd = try LogsCommand(&args)
        exit(try cmd.run())
    } catch let error as UsageError {
        fail(error.description, help: "logs")
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        exit(1)
    }

case "tui":
    if args.flag("-h", "--help") { print(TUICommand.usage); exit(0) }
    do {
        let cmd = try TUICommand(&args)
        exit(try cmd.run())
    } catch let error as UsageError {
        fail(error.description, help: "tui")
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        exit(1)
    }

case "guide":
    if args.flag("-h", "--help") { print(GuideCommand.usage); exit(0) }
    do {
        let cmd = try GuideCommand(&args)
        exit(try cmd.run())
    } catch let error as UsageError {
        fail(error.description, help: "guide")
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        exit(1)
    }

case "version":
    print("appscope \(AppScope.version) (\(AppScope.productName) · \(AppScope.organization))")

case "help":
    switch args.popCommand() {
    case "list", "ls": print(ListCommand.usage)
    case "profile": print(ProfileCommand.usage)
    case "logs": print(LogsCommand.usage)
    case "bundle": print(BundleCommand.usage)
    case "run": print(RunCommand.usage)
    case "snapshot": print(BundleCommand.snapshotUsage)
    case "check": print(CheckCommand.usage)
    case "install": print(InstallCommand.usage)
    case "watch": print(WatchCommand.usage)
    case "export-config": print(ExportConfigCommand.usage)
    case "config": print(ConfigCommand.usage)
    case "tui": print(TUICommand.usage)
    case "guide": print(GuideCommand.usage)
    default: print(usage)
    }

case nil:
    if args.flag("--version") { print("appscope \(AppScope.version) (\(AppScope.productName) · \(AppScope.organization))"); exit(0) }
    if args.isEmpty || args.flag("-h", "--help") { print(usage); exit(0) }
    fail("unknown option")

default:
    FileHandle.standardError.write(Data("error: unknown command '\(command!)'\n\n\(usage)\n".utf8))
    exit(64)
}
