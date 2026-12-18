import Darwin
import Foundation

/// Thin wrappers over sysctl and libproc. Each returns `nil` instead of
/// throwing, because "permission denied" is normal for other users' processes.
enum LibProc {
    /// P_TRANSLATED from <sys/proc.h>: the process runs under Rosetta.
    static let pTranslated: Int32 = 0x0002_0000

    struct KernelProc {
        var pid: Int32
        var ppid: Int32
        var uid: UInt32
        var comm: String
        var startTime: Date?
        var state: ProcessState
        var isTranslated: Bool
    }

    /// Every process visible via `sysctl(KERN_PROC_ALL)`. This works for all
    /// users' processes without root, so it's the base list.
    static func allProcesses() -> [KernelProc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        let stride = MemoryLayout<kinfo_proc>.stride

        for _ in 0..<5 {
            var size = 0
            guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0 else { return [] }
            // Processes can appear between the two calls, so leave some slack.
            var buffer = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 32)
            size = buffer.count * stride
            if sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) != 0 {
                if errno == ENOMEM { continue }
                return []
            }
            return buffer.prefix(size / stride).map { kp in
                var proc = kp.kp_proc
                let start = proc.p_un.__p_starttime
                return KernelProc(
                    pid: proc.p_pid,
                    ppid: kp.kp_eproc.e_ppid,
                    uid: kp.kp_eproc.e_ucred.cr_uid,
                    comm: cString(fromTuple: &proc.p_comm),
                    startTime: start.tv_sec > 0
                        ? Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
                        : nil,
                    state: ProcessState(pStat: proc.p_stat),
                    isTranslated: proc.p_flag & pTranslated != 0)
            }
        }
        return []
    }

    static func path(pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return String(cString: buf)
    }

    /// The longer process name (up to 32 chars), vs. `p_comm`'s 16.
    static func name(pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 64)
        guard proc_name(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        let s = String(cString: buf)
        return s.isEmpty ? nil : s
    }

    struct TaskInfo {
        var cpuTimeNanos: UInt64
        var residentBytes: UInt64
        var threadCount: Int
    }

    static func taskInfo(pid: Int32) -> TaskInfo? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return nil }
        return TaskInfo(
            cpuTimeNanos: machToNanos(info.pti_total_user &+ info.pti_total_system),
            residentBytes: info.pti_resident_size,
            threadCount: Int(info.pti_threadnum))
    }

    static func footprint(pid: Int32) -> UInt64? {
        var usage = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        return result == 0 ? usage.ri_phys_footprint : nil
    }

    /// argv as the process was launched. Readable for your own processes (root: all).
    static func arguments(pid: Int32) -> [String]? { argumentsAndEnvironment(pid: pid)?.arguments }

    /// argv and the environment (`KEY=value`) the process started with.
    static func argumentsAndEnvironment(pid: Int32) -> (arguments: [String], environment: [String])? {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var argmax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctl(&mib, 2, &argmax, &size, nil, 0) == 0, argmax > 0 else { return nil }

        var buf = [UInt8](repeating: 0, count: Int(argmax))
        mib = [CTL_KERN, KERN_PROCARGS2, pid]
        size = buf.count
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }

        // Layout: Int32 argc, exec path, NUL padding, argc NUL-terminated args, then env strings.
        let argc = Int(buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }
        while i < size, buf[i] == 0 { i += 1 }
        func next() -> String? {
            guard i < size else { return nil }
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            defer { i += 1 }
            return String(decoding: buf[start..<i], as: UTF8.self)
        }
        var args: [String] = []
        while args.count < argc, let a = next() { args.append(a) }
        var env: [String] = []
        while let e = next(), !e.isEmpty { env.append(e) }
        return (args, env)
    }

    static func workingDirectory(pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = cString(fromTuple: &info.pvi_cdir.vip_path)
        return path.isEmpty ? nil : path
    }

    static func homeDirectory(uid: UInt32) -> String? {
        guard let pw = getpwuid(uid), let dir = pw.pointee.pw_dir else { return nil }
        return String(cString: dir)
    }

    static func userName(uid: UInt32) -> String {
        guard let pw = getpwuid(uid), let name = pw.pointee.pw_name else { return String(uid) }
        return String(cString: name)
    }

    /// Task CPU times are Mach absolute ticks on Apple silicon (1:1 with ns on Intel).
    private static let timebase: mach_timebase_info_data_t = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return tb
    }()

    static func machToNanos(_ ticks: UInt64) -> UInt64 {
        guard timebase.numer != timebase.denom else { return ticks }
        // 128-bit intermediate so long-running processes can't overflow.
        let product = ticks.multipliedFullWidth(by: UInt64(timebase.numer))
        return UInt64(timebase.denom).dividingFullWidth(product).quotient
    }

    static func cString<T>(fromTuple tuple: inout T) -> String {
        withUnsafeBytes(of: &tuple) { raw in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }
}
