import Foundation

/// How a running process was started: what `run --relaunch` needs to start it again.
public struct LaunchInfo: Sendable {
    public var pid: Int32
    public var executable: String
    public var arguments: [String]
    public var environment: [String]
    public var workingDirectory: String?

    /// `nil` when macOS won't reveal argv/env (another user's process without root).
    public static func of(pid: Int32) -> LaunchInfo? {
        guard let exe = LibProc.path(pid: pid),
              let ae = LibProc.argumentsAndEnvironment(pid: pid), !ae.arguments.isEmpty else { return nil }
        return LaunchInfo(pid: pid, executable: exe, arguments: ae.arguments, environment: ae.environment,
                          workingDirectory: LibProc.workingDirectory(pid: pid))
    }

    public static func isAlive(_ pid: Int32) -> Bool { LogCollector.isAlive(pid) }
}
