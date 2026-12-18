import Foundation

/// Network sockets across an app's processes (main process plus helpers).
public enum AppNetwork {
    /// PIDs of running processes whose executable is inside `appPath`, except `pid`.
    public static func helperPIDs(appPath: String, excluding pid: Int32) -> [Int32] {
        let prefix = appPath.resolvedPath + "/"
        return LibProc.allProcesses().compactMap { kp in
            guard kp.pid != pid, let path = LibProc.path(pid: kp.pid), path.resolvedPath.hasPrefix(prefix) else { return nil }
            return kp.pid
        }
    }

    /// Fresh sockets for `pids` (tagged with PID and name), for a live refresh.
    public static func sockets(pids: [Int32]) -> [NetworkSocket] { OpenFiles.sockets(pids: pids) }
}
