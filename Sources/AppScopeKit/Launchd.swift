import Foundation

public struct LaunchdJob: Codable, Sendable {
    public var label: String
    public var plistPath: String
    /// `system` (LaunchDaemons) or `gui/<uid>` (LaunchAgents).
    public var domain: String
    public var program: String?
    public var runAtLoad: Bool?
    public var keepAlive: Bool?
    public var standardOutPath: String?
    public var standardErrorPath: String?
    /// From `launchctl print`. `nil` = couldn't query (often needs root for system jobs).
    public var isLoaded: Bool?
    public var state: String?
    public var jobPID: Int32?
    public var lastExitCode: String?
    /// The job's live PID is the process being profiled.
    public var isThisProcess: Bool?
}

enum Launchd {
    static func plistDirectories(home: String?, bundlePath: String?) -> [(dir: String, daemon: Bool)] {
        var dirs: [(String, Bool)] = []
        if let home { dirs.append((home + "/Library/LaunchAgents", false)) }
        dirs += [("/Library/LaunchAgents", false), ("/Library/LaunchDaemons", true),
                 ("/System/Library/LaunchAgents", false), ("/System/Library/LaunchDaemons", true)]
        if let bundlePath {
            // SMAppService jobs embedded in the app.
            dirs += [(bundlePath + "/Contents/Library/LaunchAgents", false),
                     (bundlePath + "/Contents/Library/LaunchDaemons", true)]
        }
        return dirs
    }

    /// The job whose Program (or ProgramArguments[0] / BundleProgram) is this executable.
    static func find(executable: String, bundlePath: String?, home: String?, uid: UInt32, pid: Int32?) -> LaunchdJob? {
        let target = executable.resolvedPath
        let fm = FileManager.default
        for (dir, daemon) in plistDirectories(home: home, bundlePath: bundlePath) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in names where name.hasSuffix(".plist") {
                let path = "\(dir)/\(name)"
                guard let data = fm.contents(atPath: path),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let label = plist["Label"] as? String,
                      let program = program(in: plist, plistDir: dir),
                      program.resolvedPath == target else { continue }

                var job = LaunchdJob(
                    label: label, plistPath: path, domain: daemon ? "system" : "gui/\(uid)", program: program,
                    runAtLoad: plist["RunAtLoad"] as? Bool,
                    keepAlive: (plist["KeepAlive"] as? Bool) ?? (plist["KeepAlive"] is [String: Any] ? true : nil),
                    standardOutPath: plist["StandardOutPath"] as? String,
                    standardErrorPath: plist["StandardErrorPath"] as? String)
                var result = Shell.run("/bin/launchctl", ["print", "\(job.domain)/\(label)"], timeout: 5)
                if job.domain == "system", result.map({ !$0.succeeded && !($0.stdout + $0.stderr).contains("Could not find service") }) ?? true,
                   let viaHelper = PrivilegedHelper.shared.launchctlPrint(label: label) {
                    result = ShellResult(status: viaHelper.status, stdout: viaHelper.output, stderr: "", timedOut: false)
                }
                if let result {
                    if result.succeeded {
                        let fields = parsePrint(result.stdout)
                        job.isLoaded = true
                        job.state = fields["state"]
                        job.jobPID = fields["pid"].flatMap { Int32($0) }
                        job.lastExitCode = fields["last exit code"]
                        job.standardOutPath = job.standardOutPath ?? fields["stdout path"]
                        job.standardErrorPath = job.standardErrorPath ?? fields["stderr path"]
                        if let pid { job.isThisProcess = job.jobPID == pid }
                    } else if result.stderr.contains("Could not find service") || result.stdout.contains("Could not find service") {
                        job.isLoaded = false
                    }
                }
                return job
            }
        }
        return nil
    }

    private static func program(in plist: [String: Any], plistDir: String) -> String? {
        if let p = plist["Program"] as? String { return p }
        if let args = plist["ProgramArguments"] as? [String], let first = args.first { return first }
        if let rel = plist["BundleProgram"] as? String {
            // plistDir is <App>.app/Contents/Library/LaunchXxx
            let app = ((plistDir as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
            return ((app as NSString).deletingLastPathComponent as NSString).appendingPathComponent(rel)
        }
        return nil
    }

    /// Top-level `key = value` lines of `launchctl print` (one tab of indent).
    static func parsePrint(_ text: String) -> [String: String] {
        var fields: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard line.hasPrefix("\t"), !line.hasPrefix("\t\t"),
                  let eq = line.range(of: " = ") else { continue }
            let key = line[line.index(after: line.startIndex)..<eq.lowerBound].trimmingCharacters(in: .whitespaces)
            let value = line[eq.upperBound...].trimmingCharacters(in: .whitespaces)
            if fields[key] == nil { fields[key] = value }
        }
        return fields
    }
}
