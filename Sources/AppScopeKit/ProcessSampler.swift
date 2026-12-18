import Foundation

/// Builds process snapshots. CPU % needs two readings, so the sampler keeps the
/// previous CPU times and each `sample()` reports usage since the last call.
/// Not thread-safe: use each sampler from one queue at a time (the app keeps one on a serial queue).
public final class ProcessSampler: @unchecked Sendable {
    private var lastCPU: [Int32: UInt64] = [:]
    private var lastSampleNanos: UInt64?
    private let bundles = BundleResolver()
    /// uid → user name, kept across samples (each lookup is an Open Directory round trip).
    private var users: [UInt32: String] = [:]

    public init() {}

    /// One-shot listing: prime, wait `interval`, sample. `interval <= 0` skips CPU %.
    public static func snapshot(interval: TimeInterval = 0.5) -> [ProcessSnapshot] {
        let sampler = ProcessSampler()
        if interval > 0 {
            sampler.prime()
            Thread.sleep(forTimeInterval: interval)
        }
        return sampler.sample()
    }

    /// Record CPU times only (cheap), so the next `sample()` can compute CPU %.
    /// `pids` limits work to specific processes (e.g. profiling one).
    public func prime(pids: Set<Int32>? = nil) {
        let now = DispatchTime.now().uptimeNanoseconds
        var cpu: [Int32: UInt64] = [:]
        var restricted: [Int32] = []
        for proc in LibProc.allProcesses() where pids?.contains(proc.pid) ?? true {
            if let info = LibProc.taskInfo(pid: proc.pid) { cpu[proc.pid] = info.cpuTimeNanos } else { restricted.append(proc.pid) }
        }
        for (pid, info) in PrivilegedHelper.shared.taskInfo(pids: restricted) { cpu[pid] = info.cpuTimeNanos }
        lastCPU = cpu
        lastSampleNanos = now
    }

    public func sample(pids: Set<Int32>? = nil) -> [ProcessSnapshot] {
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = lastSampleNanos.map { now &- $0 } ?? 0
        var cpu: [Int32: UInt64] = [:]

        let procs = LibProc.allProcesses().filter { pids?.contains($0.pid) ?? true }
        // One helper round trip for everything this user can't read (root daemons, other users).
        var own: [Int32: LibProc.TaskInfo] = [:]
        for kp in procs { if let t = LibProc.taskInfo(pid: kp.pid) { own[kp.pid] = t } }
        let viaHelper = PrivilegedHelper.shared.taskInfo(pids: procs.map(\.pid).filter { own[$0] == nil })
        let result = procs.map { kp -> ProcessSnapshot in
            let path = LibProc.path(pid: kp.pid)
            let helped = viaHelper[kp.pid]
            let task = own[kp.pid] ?? helped.map { LibProc.TaskInfo(cpuTimeNanos: $0.cpuTimeNanos, residentBytes: $0.residentBytes, threadCount: $0.threadCount) }
            let user = users[kp.uid] ?? {
                let name = LibProc.userName(uid: kp.uid)
                users[kp.uid] = name
                return name
            }()

            var cpuPercent: Double?
            if let task {
                cpu[kp.pid] = task.cpuTimeNanos
                if elapsed > 0, let before = lastCPU[kp.pid], task.cpuTimeNanos >= before {
                    cpuPercent = Double(task.cpuTimeNanos - before) / Double(elapsed) * 100
                }
            }

            return ProcessSnapshot(
                pid: kp.pid,
                ppid: kp.ppid,
                uid: kp.uid,
                user: user,
                name: Self.displayName(procName: LibProc.name(pid: kp.pid), path: path, comm: kp.comm),
                executablePath: path,
                bundle: path.flatMap { bundles.resolve(executablePath: $0) },
                startTime: kp.startTime,
                state: kp.state,
                isTranslated: kp.isTranslated,
                cpuPercent: cpuPercent,
                cpuTimeNanos: task?.cpuTimeNanos,
                residentBytes: task?.residentBytes,
                footprintBytes: helped != nil ? helped?.footprintBytes : task != nil ? LibProc.footprint(pid: kp.pid) : nil,
                threadCount: task?.threadCount,
                isRestricted: task == nil)
        }

        lastCPU = cpu
        lastSampleNanos = now
        return result
    }

    /// The kernel caps names at 32 chars ("Google Chrome Helper (Aperitif"), so
    /// prefer the executable's file name when it's the untruncated version.
    static func displayName(procName: String?, path: String?, comm: String) -> String {
        let file = path.map { ($0 as NSString).lastPathComponent }
        guard let procName else { return file ?? comm }
        if let file, file.count > procName.count, file.hasPrefix(procName) { return file }
        return procName
    }
}
