import Foundation

/// Everything AppScope knows about one installed program, running or not.
public struct InstallProfile: Codable, Sendable {
    public var generatedAt: Date
    public var appscopeVersion: String
    /// `nil` when profiling an app by path that isn't running.
    public var process: ProcessSnapshot?
    public var parentName: String?
    public var arguments: [String]?
    public var executable: String
    public var bundle: BundleInfo?
    /// Outermost `.app` (for helpers, the app that ships them).
    public var appPath: String?
    public var install: InstallInfo
    public var signature: SignatureInfo
    public var dependencies: DependencyReport?
    public var launchd: LaunchdJob?
    /// `nil` = couldn't inspect (usually another user's process without sudo).
    public var network: [NetworkSocket]?
    /// Sockets held by the app's other processes. Electron and Chromium apps do their
    /// networking in a helper ("Claude Helper"), so the main process often has none.
    /// `nil` when the program isn't part of an app with other running processes.
    public var helperNetwork: [NetworkSocket]?
    /// Other running processes from the same app (helpers, renderers, agents).
    public var helperPIDs: [Int32]?
    public var openFileCount: Int?
    public var links: [FileLink]
    public var crashes: CrashSummary
    /// What couldn't be read, and why.
    public var notes: [String]
}

public enum ProfileError: Error, CustomStringConvertible {
    case noSuchProcess(Int32)
    case noExecutable(Int32)
    case notFound(String)

    public var description: String {
        switch self {
        case .noSuchProcess(let pid): return "no process with PID \(pid)"
        case .noExecutable(let pid): return "can't read the executable path of PID \(pid) (kernel task, or exited)"
        case .notFound(let path): return "no executable or app bundle at \(path)"
        }
    }
}

public enum Profiler {
    public struct Options: Sendable {
        /// CPU sampling window; 0 skips CPU %.
        public var cpuInterval: TimeInterval
        /// Verify every sealed resource in the bundle (slow on large apps).
        public var deepVerify: Bool
        /// Run lsof for open files and sockets.
        public var includeOpenFiles: Bool

        public init(cpuInterval: TimeInterval = 0.3, deepVerify: Bool = false, includeOpenFiles: Bool = true) {
            self.cpuInterval = cpuInterval; self.deepVerify = deepVerify; self.includeOpenFiles = includeOpenFiles
        }
    }

    public static func profile(pid: Int32, options: Options = Options()) throws -> InstallProfile {
        let sampler = ProcessSampler()
        if options.cpuInterval > 0 {
            sampler.prime(pids: [pid])
            Thread.sleep(forTimeInterval: options.cpuInterval)
        }
        guard let proc = sampler.sample(pids: [pid]).first else { throw ProfileError.noSuchProcess(pid) }
        guard let exe = proc.executablePath else { throw ProfileError.noExecutable(pid) }
        let parent = ProcessSampler().sample(pids: [proc.ppid]).first
        return build(executable: exe, bundle: proc.bundle, process: proc, parentName: parent?.name, options: options)
    }

    /// Profile an installed program that may not be running: an `.app`/`.xpc`
    /// bundle or an executable file.
    public static func profile(path: String, options: Options = Options()) throws -> InstallProfile {
        let full = ((path as NSString).expandingTildeInPath as NSString).standardizingPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: full, isDirectory: &isDir) else { throw ProfileError.notFound(path) }
        let exe: String
        if isDir.boolValue {
            guard let e = Bundle(path: full)?.executablePath else { throw ProfileError.notFound(path) }
            exe = e
        } else {
            exe = full
        }
        let bundle = BundleResolver().resolve(executablePath: exe)
        return build(executable: exe, bundle: bundle, process: nil, parentName: nil, options: options)
    }

    private static func build(executable: String, bundle: BundleInfo?, process: ProcessSnapshot?,
                              parentName: String?, options: Options) -> InstallProfile {
        var notes: [String] = []
        let pid = process?.pid
        let uid = process?.uid ?? getuid()
        let user = process?.user ?? NSUserName()
        let home = LibProc.homeDirectory(uid: uid)
        let appPath = bundle.map { InstallSource.outermostApp(containing: $0.path) }

        var arguments = pid.flatMap(LibProc.arguments(pid:))
        var cwd = pid.flatMap(LibProc.workingDirectory(pid:))
        if let pid, arguments == nil, let d = PrivilegedHelper.shared.processDetails(pid: pid) {
            arguments = d.arguments
            cwd = cwd ?? d.workingDirectory
        }
        if pid != nil, arguments == nil { notes.append("Arguments and working directory aren't visible for another user's process: \(HelperIdentity.hint).") }

        let install = InstallSource.detect(executable: executable, bundle: bundle, user: user)

        // Assess the bundle when this is its main executable (seals Info.plist and resources too).
        var assessed = executable
        if let bundle, Bundle(path: bundle.path)?.executablePath?.resolvedPath == executable.resolvedPath {
            assessed = bundle.path
        }
        let signature = CodeSignature.inspect(path: assessed, pid: pid, deep: options.deepVerify)

        let deps = DependencyScanner.scan(executable: executable, bundlePath: appPath,
                                          preferredArch: process?.isTranslated == true ? "x86_64" : nil)
        if deps == nil { notes.append("Couldn't read the executable's Mach-O headers (not a binary, or no read permission).") }

        let launchd = Launchd.find(executable: executable, bundlePath: appPath, home: home, uid: uid, pid: pid)

        var files: [OpenFile] = []
        var sockets: [NetworkSocket]?
        if let pid, options.includeOpenFiles {
            if let listed = OpenFiles.list(pid: pid) {
                files = listed.files
                sockets = listed.sockets
            } else {
                notes.append("Open files and network sockets aren't visible for this process: \(HelperIdentity.hint).")
            }
        }

        var helperPIDs: [Int32]?
        var helperNetwork: [NetworkSocket]?
        if let pid, let appPath, options.includeOpenFiles {
            let helpers = AppNetwork.helperPIDs(appPath: appPath, excluding: pid)
            if !helpers.isEmpty {
                helperPIDs = helpers
                helperNetwork = OpenFiles.sockets(pids: helpers)
            }
        }

        let gathered = FileLinks.gather(FileLinks.Input(
            executable: executable, bundle: bundle, appPath: appPath, home: home, user: user, cwd: cwd,
            openFiles: files, launchd: launchd, managedPreferences: install.managedPreferences))

        return InstallProfile(
            generatedAt: Date(), appscopeVersion: AppScope.version,
            process: process, parentName: parentName, arguments: arguments,
            executable: executable, bundle: bundle, appPath: appPath,
            install: install, signature: signature, dependencies: deps, launchd: launchd,
            network: sockets, helperNetwork: helperNetwork, helperPIDs: helperPIDs, openFileCount: options.includeOpenFiles && pid != nil && sockets != nil ? files.count : nil,
            links: gathered.links, crashes: gathered.crashes, notes: notes)
    }
}
