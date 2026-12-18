import Foundation

public struct OpenFile: Codable, Hashable, Sendable {
    /// `cwd`, `txt`, `0`, `1`, `2`, `17`…
    public var fd: String
    /// `REG`, `DIR`, `CHR`, `PIPE`, `unix`, `IPv4`…
    public var type: String
    public var path: String
    /// `r`, `w`, or `u` (read/write). Tells a process's own logs (written)
    /// from files it only reads, e.g. a backup agent scanning other apps' logs.
    public var access: String?

    public var isWritten: Bool { access == "w" || access == "u" }
}

public struct NetworkSocket: Codable, Hashable, Sendable, Identifiable {
    public var id: String { "\(pid ?? 0)|" + fd + local + (remote ?? "") }

    public var fd: String
    /// IPv4 / IPv6
    public var family: String
    /// TCP / UDP
    public var proto: String
    public var local: String
    public var remote: String?
    /// TCP state (LISTEN, ESTABLISHED…); nil for UDP.
    public var state: String?
    /// Set when sockets for several processes are listed together (an app and its helpers).
    public var pid: Int32?
    public var processName: String?
    public var isListening: Bool { state == "LISTEN" || (proto == "UDP" && remote == nil) }
}

enum OpenFiles {
    /// Network sockets for several processes in one lsof call, each tagged with its PID
    /// and name. `[]` when none are visible (including other users' processes without root).
    static func sockets(pids: [Int32]) -> [NetworkSocket] {
        guard !pids.isEmpty else { return [] }
        // Another user's process: lsof as this user sees nothing, so ask the helper first.
        let me = getuid()
        let foreign = pids.contains { pid in LibProc.allProcesses().first { $0.pid == pid }.map { $0.uid != me } ?? false }
        let text: String
        if foreign, let viaHelper = PrivilegedHelper.shared.lsof(pids: pids, networkOnly: true) {
            text = viaHelper
        } else {
            guard let result = Shell.run("/usr/sbin/lsof", lsofArguments(pids: pids, networkOnly: true), timeout: 20) else { return [] }
            text = result.stdout
        }
        var names: [Int32: String] = [:]
        return parse(text).sockets.map { s in
            var s = s
            if let pid = s.pid {
                s.processName = names[pid] ?? {
                    let n = LibProc.name(pid: pid) ?? String(pid)
                    names[pid] = n
                    return n
                }()
            }
            return s
        }
    }

    /// `nil` when lsof can't see the process (another user's process without root).
    static func list(pid: Int32) -> (files: [OpenFile], sockets: [NetworkSocket])? {
        if let result = Shell.run("/usr/sbin/lsof", lsofArguments(pids: [pid], networkOnly: false), timeout: 15), !result.stdout.isEmpty {
            let parsed = parse(result.stdout)
            if !(parsed.files.isEmpty && parsed.sockets.isEmpty) { return parsed }
        }
        guard let text = PrivilegedHelper.shared.lsof(pids: [pid], networkOnly: false), !text.isEmpty else { return nil }
        let parsed = parse(text)
        return parsed.files.isEmpty && parsed.sockets.isEmpty ? nil : parsed
    }

    /// The only lsof invocations AppScope makes, here and in the helper.
    static func lsofArguments(pids: [Int32], networkOnly: Bool) -> [String] {
        ["-w", "-n", "-P"] + (networkOnly ? ["-a", "-i"] : []) + ["-p", pids.map(String.init).joined(separator: ","), "-F", "ftaPnT"]
    }

    /// lsof `-F` output: one field per line, the first character names the field.
    static func parse(_ text: String) -> (files: [OpenFile], sockets: [NetworkSocket]) {
        var files: [OpenFile] = []
        var sockets: [NetworkSocket] = []
        var rec: [Character: String] = [:]
        var tcpState: String?
        var currentPID: Int32?

        func flush() {
            defer { rec = [:]; tcpState = nil }
            guard let fd = rec["f"], let name = rec["n"] else { return }
            let type = rec["t"] ?? ""
            if type == "IPv4" || type == "IPv6", let proto = rec["P"] {
                let ends = name.components(separatedBy: "->")
                sockets.append(NetworkSocket(fd: fd, family: type, proto: proto, local: ends[0],
                                             remote: ends.count > 1 ? ends[1] : nil, state: tcpState, pid: currentPID))
            } else {
                files.append(OpenFile(fd: fd, type: type, path: name, access: rec["a"].flatMap { $0.isEmpty || $0 == " " ? nil : $0 }))
            }
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p": flush(); currentPID = Int32(value)
            case "f": flush(); rec["f"] = value
            case "T": if value.hasPrefix("ST=") { tcpState = String(value.dropFirst(3)) }
            default: rec[tag] = value
            }
        }
        flush()
        return (files, sockets)
    }
}
