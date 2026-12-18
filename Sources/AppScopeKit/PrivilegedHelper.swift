import Foundation

/// The privileged helper: a launchd daemon inside AppScope.app (`Contents/MacOS/appscope-helper`)
/// that answers a few read-only questions as root, for processes other users own. It is optional:
/// every caller falls back to what the current user can see when the helper isn't there.
///
/// What it will and won't do is fixed here, not chosen by the caller: CPU and memory counters,
/// argv and working directory, `lsof` for given PIDs, and `launchctl print system/<label>`.
/// It never returns a process's environment (it holds tokens), runs no other command, and
/// only answers code signed by the same team as AppScope.app.
@objc public protocol AppScopeHelperXPC {
    /// JSON `[pid: HelperTaskInfo]` for the PIDs it could read.
    func taskInfo(_ pids: [NSNumber], reply: @escaping (Data) -> Void)
    /// JSON `HelperProcessDetails`, or nil when the process is gone.
    func processDetails(_ pid: Int32, reply: @escaping (Data?) -> Void)
    /// `lsof -F ftaPnT` output for the PIDs (`networkOnly` adds `-a -i`), or nil.
    func lsof(_ pids: [NSNumber], networkOnly: Bool, reply: @escaping (String?) -> Void)
    /// `launchctl print system/<label>` output, or nil for a label that isn't reverse-DNS-like.
    func launchctlPrint(_ label: String, reply: @escaping (String?, Int32) -> Void)
    func version(_ reply: @escaping (String) -> Void)
}

public struct HelperTaskInfo: Codable, Sendable, Equatable {
    public var cpuTimeNanos: UInt64
    public var residentBytes: UInt64
    public var footprintBytes: UInt64?
    public var threadCount: Int
}

public struct HelperProcessDetails: Codable, Sendable, Equatable {
    public var arguments: [String]
    public var workingDirectory: String?
}

public enum HelperIdentity {
    /// What to tell someone looking at restricted data: where the helper is turned on.
    public static let hint = "turn on the privileged helper in AppScope › Settings › General, or run with sudo"
    public static let machService = "com.aes256.appscope.helper"
    public static let plistName = "com.aes256.appscope.helper.plist"
    public static let teamID = "U7X9DNSQ7Z"
    /// Who the helper answers: AppScope.app and the `appscope` CLI shipped inside it.
    public static let clientRequirement = """
        anchor apple generic and certificate leaf[subject.OU] = "\(teamID)" and \
        (identifier "com.aes256.appscope" or identifier "com.aes256.appscope.cli")
        """
    /// Who the client talks to: the helper, signed by the same team.
    public static let helperRequirement = """
        anchor apple generic and certificate leaf[subject.OU] = "\(teamID)" and identifier "\(machService)"
        """

    /// `com.vendor.agent`, `homebrew.mxcl.nginx`: letters, digits, `.`, `-`, `_`, no path tricks.
    public static func isValidLabel(_ label: String) -> Bool {
        guard (1...200).contains(label.count), !label.hasPrefix("."), !label.contains("..") else { return false }
        return label.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || ".-_".unicodeScalars.contains($0) }
            && label.allSatisfy(\.isASCII)
    }
}

/// The helper's side. Runs as root inside `appscope-helper`; public so that target can export it.
public final class HelperService: NSObject, AppScopeHelperXPC {
    public override init() {}

    public func taskInfo(_ pids: [NSNumber], reply: @escaping (Data) -> Void) {
        var out: [Int32: HelperTaskInfo] = [:]
        for n in pids.prefix(5_000) {
            let pid = n.int32Value
            guard let t = LibProc.taskInfo(pid: pid) else { continue }
            out[pid] = HelperTaskInfo(cpuTimeNanos: t.cpuTimeNanos, residentBytes: t.residentBytes,
                                      footprintBytes: LibProc.footprint(pid: pid), threadCount: t.threadCount)
        }
        reply((try? JSONEncoder().encode(out)) ?? Data())
    }

    public func processDetails(_ pid: Int32, reply: @escaping (Data?) -> Void) {
        guard let args = LibProc.arguments(pid: pid) else { reply(nil); return }
        reply(try? JSONEncoder().encode(HelperProcessDetails(arguments: args, workingDirectory: LibProc.workingDirectory(pid: pid))))
    }

    public func lsof(_ pids: [NSNumber], networkOnly: Bool, reply: @escaping (String?) -> Void) {
        let list = pids.map(\.int32Value).filter { $0 > 0 }
        guard !list.isEmpty, list.count <= 500 else { reply(nil); return }
        reply(Shell.run("/usr/sbin/lsof", OpenFiles.lsofArguments(pids: list, networkOnly: networkOnly), timeout: 20)?.stdout)
    }

    public func launchctlPrint(_ label: String, reply: @escaping (String?, Int32) -> Void) {
        guard HelperIdentity.isValidLabel(label),
              let r = Shell.run("/bin/launchctl", ["print", "system/\(label)"], timeout: 5) else { reply(nil, -1); return }
        reply(r.stdout + r.stderr, r.status)
    }

    public func version(_ reply: @escaping (String) -> Void) { reply(AppScope.version) }
}

/// The client side, used by AppScopeKit wherever the current user's view came back restricted.
public final class PrivilegedHelper: @unchecked Sendable {
    public static let shared = PrivilegedHelper()

    private let lock = NSLock()
    private var connection: NSXPCConnection?
    /// After a failed call, don't try again for a while: without the helper every restricted
    /// process would otherwise wait on a dead connection.
    private var unavailableUntil = Date.distantPast

    /// Off in tests and when `APPSCOPE_NO_HELPER` is set.
    public var enabled = ProcessInfo.processInfo.environment["APPSCOPE_NO_HELPER"] == nil
        && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
        && !CommandLine.arguments.contains { $0.hasSuffix("xctest") || $0.contains("swiftpm-testing-helper") }

    /// Whether the helper answered recently (one call, at most every 30 s when it doesn't).
    public var isAvailable: Bool { version() != nil }

    public func version() -> String? {
        call(timeout: 2) { proxy, done in proxy.version { done($0) } }
    }

    public func taskInfo(pids: [Int32]) -> [Int32: HelperTaskInfo] {
        guard !pids.isEmpty else { return [:] }
        let data: Data? = call(timeout: 3) { proxy, done in proxy.taskInfo(pids.map(NSNumber.init(value:))) { done($0) } }
        return data.flatMap { try? JSONDecoder().decode([Int32: HelperTaskInfo].self, from: $0) } ?? [:]
    }

    public func processDetails(pid: Int32) -> HelperProcessDetails? {
        let data: Data?? = call(timeout: 3) { proxy, done in proxy.processDetails(pid) { done($0) } }
        return (data ?? nil).flatMap { try? JSONDecoder().decode(HelperProcessDetails.self, from: $0) }
    }

    public func lsof(pids: [Int32], networkOnly: Bool) -> String? {
        let text: String?? = call(timeout: 25) { proxy, done in
            proxy.lsof(pids.map(NSNumber.init(value:)), networkOnly: networkOnly) { done($0) }
        }
        return text ?? nil
    }

    public func launchctlPrint(label: String) -> (output: String, status: Int32)? {
        let r: (String?, Int32)? = call(timeout: 8) { proxy, done in proxy.launchctlPrint(label) { done(($0, $1)) } }
        guard let r, let out = r.0 else { return nil }
        return (out, r.1)
    }

    /// One request with a deadline. `nil` when the helper isn't installed, isn't approved,
    /// rejected this client, or didn't answer in time.
    private func call<T>(timeout: TimeInterval, _ body: (AppScopeHelperXPC, @escaping (T) -> Void) -> Void) -> T? {
        guard enabled else { return nil }
        lock.lock()
        if Date() < unavailableUntil { lock.unlock(); return nil }
        let conn = connection ?? makeConnection()
        connection = conn
        lock.unlock()

        let box = ResultBox<T>()
        let proxy = conn.remoteObjectProxyWithErrorHandler { _ in box.finish(nil) }
        guard let helper = proxy as? AppScopeHelperXPC else { markUnavailable(); return nil }
        body(helper) { box.finish($0) }
        guard let value = box.wait(timeout: timeout) else { markUnavailable(); return nil }
        return value
    }

    private func makeConnection() -> NSXPCConnection {
        let c = NSXPCConnection(machServiceName: HelperIdentity.machService, options: .privileged)
        c.remoteObjectInterface = NSXPCInterface(with: AppScopeHelperXPC.self)
        // A process that registered this name without being our helper gets nothing from us.
        c.setCodeSigningRequirement(HelperIdentity.helperRequirement)
        c.invalidationHandler = { [weak self] in self?.dropConnection() }
        c.resume()
        return c
    }

    private func dropConnection() {
        lock.lock(); connection = nil; lock.unlock()
    }

    private func markUnavailable() {
        lock.lock()
        unavailableUntil = Date().addingTimeInterval(30)
        connection?.invalidate()
        connection = nil
        lock.unlock()
    }

    /// Lets the UI retry at once after the user approves the helper.
    public func resetAvailability() {
        lock.lock(); unavailableUntil = .distantPast; lock.unlock()
    }
}

private final class ResultBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var value: T??
    func finish(_ v: T?) {
        lock.lock()
        let first = value == nil
        if first { value = .some(v) }
        lock.unlock()
        if first { done.signal() }
    }
    func wait(timeout: TimeInterval) -> T? {
        guard done.wait(timeout: .now() + timeout) == .success else { return nil }
        lock.lock(); defer { lock.unlock() }
        return value ?? nil
    }
}
