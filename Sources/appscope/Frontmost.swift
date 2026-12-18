import AppKit
import Foundation
import AppScopeKit

/// The app you're focused on (frontmost), for `appscope snapshot`.
enum Frontmost {
    static func pick(delay: TimeInterval) throws -> Int32 {
        if delay > 0 {
            var remaining = Int(delay.rounded(.up))
            FileHandle.standardError.write(Data("Switch to the app to capture… ".utf8))
            while remaining > 0 {
                FileHandle.standardError.write(Data("\(remaining) ".utf8))
                // Run the loop (not sleep) so NSWorkspace hears about the app switch.
                RunLoop.main.run(until: Date().addingTimeInterval(min(1, delay)))
                remaining -= 1
            }
            FileHandle.standardError.write(Data("\n".utf8))
        }
        guard let pid = try frontmostPID() else {
            throw UsageError("couldn't tell which app is frontmost (no GUI session, e.g. over SSH?); name it: appscope snapshot <name>")
        }
        if let host = hostingApp(pid) {
            throw UsageError("""
                the frontmost app is \(host) (PID \(pid)), which is running appscope itself.
                Use a delay and switch apps:  appscope snapshot --delay 5
                or name the app:              appscope snapshot <name or PID>
                """)
        }
        return pid
    }

    static func frontmostPID() throws -> Int32? {
        let ws = NSWorkspace.shared.frontmostApplication
        if let ws, ws.processIdentifier > 0, ws.bundleIdentifier != loginWindow { return ws.processIdentifier }
        // NSWorkspace can be stale in a command-line tool; ask Launch Services directly.
        let pid = lsappinfoFront()
        if let pid, isLoginWindow(pid) || (pid == ws?.processIdentifier && ws?.bundleIdentifier == loginWindow) {
            throw UsageError("no app has focus (the screen is locked, or the login window is up); unlock and use --delay, or name the app")
        }
        if pid == nil, ws?.bundleIdentifier == loginWindow {
            throw UsageError("no app has focus (the screen is locked, or the login window is up); unlock and use --delay, or name the app")
        }
        return pid ?? ws.map(\.processIdentifier)
    }

    static let loginWindow = "com.apple.loginwindow"

    static func isLoginWindow(_ pid: Int32) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == loginWindow
            || ProcessSampler().sample(pids: [pid]).first?.name == "loginwindow"
    }

    /// Fallback: `lsappinfo front` → `ASN:0x0-0x5c05c:`, then its `"pid"=873`.
    static func lsappinfoFront() -> Int32? {
        guard let asn = run("/usr/bin/lsappinfo", ["front"])?.trimmingCharacters(in: .whitespacesAndNewlines),
              asn.hasPrefix("ASN:"),
              let info = run("/usr/bin/lsappinfo", ["info", "-only", "pid", asn]),
              let eq = info.lastIndex(of: "=") else { return nil }
        return Int32(info[info.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The frontmost app's name if it's one of appscope's own ancestors (Terminal,
    /// iTerm, an IDE or app with a built-in terminal), else nil.
    static func hostingApp(_ pid: Int32) -> String? {
        let procs = Dictionary(ProcessSampler.snapshot(interval: 0).map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var cur = procs[getpid()]?.ppid
        while let p = cur, p > 1 {
            if p == pid {
                let proc = procs[p]
                return proc.map { EvidenceFolder.appName(bundle: $0.bundle, processName: $0.name) } ?? "PID \(p)"
            }
            cur = procs[p]?.ppid
        }
        return nil
    }

    private static func run(_ tool: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}
