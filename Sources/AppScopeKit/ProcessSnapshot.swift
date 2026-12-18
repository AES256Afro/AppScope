import Foundation

/// One process at one moment in time. Optional fields are `nil` when macOS
/// won't tell us (another user's or a protected process) or when CPU wasn't sampled.
public struct ProcessSnapshot: Codable, Hashable, Sendable {
    public var pid: Int32
    public var ppid: Int32
    public var uid: UInt32
    public var user: String
    public var name: String
    public var executablePath: String?
    public var bundle: BundleInfo?
    public var startTime: Date?
    public var state: ProcessState
    /// Intel binary running under Rosetta 2.
    public var isTranslated: Bool

    /// Percent of one core since the previous sample, like Activity Monitor (can exceed 100).
    public var cpuPercent: Double?
    /// Cumulative user + system CPU time.
    public var cpuTimeNanos: UInt64?
    public var residentBytes: UInt64?
    /// Activity Monitor's "Memory" column.
    public var footprintBytes: UInt64?
    public var threadCount: Int?
    /// True when task details (CPU, memory, threads) were denied. Usually needs root.
    public var isRestricted: Bool

    public init(pid: Int32, ppid: Int32, uid: UInt32, user: String, name: String,
                executablePath: String? = nil, bundle: BundleInfo? = nil, startTime: Date? = nil,
                state: ProcessState = .sleeping, isTranslated: Bool = false,
                cpuPercent: Double? = nil, cpuTimeNanos: UInt64? = nil,
                residentBytes: UInt64? = nil, footprintBytes: UInt64? = nil,
                threadCount: Int? = nil, isRestricted: Bool = false) {
        self.pid = pid; self.ppid = ppid; self.uid = uid; self.user = user; self.name = name
        self.executablePath = executablePath; self.bundle = bundle; self.startTime = startTime
        self.state = state; self.isTranslated = isTranslated
        self.cpuPercent = cpuPercent; self.cpuTimeNanos = cpuTimeNanos
        self.residentBytes = residentBytes; self.footprintBytes = footprintBytes
        self.threadCount = threadCount; self.isRestricted = isRestricted
    }

    /// Footprint when available (matches Activity Monitor), else resident size.
    public var memoryBytes: UInt64? { footprintBytes ?? residentBytes }

    public func uptime(now: Date = Date()) -> TimeInterval? {
        startTime.map { now.timeIntervalSince($0) }
    }
}

public enum ProcessState: String, Codable, Sendable {
    case idle, running, sleeping, stopped, zombie, unknown

    init(pStat: CChar) {
        switch pStat {
        case 1: self = .idle
        case 2: self = .running
        case 3: self = .sleeping
        case 4: self = .stopped
        case 5: self = .zombie
        default: self = .unknown
        }
    }
}

/// The `.app` / `.xpc` / `.appex` bundle that contains a process's executable.
public struct BundleInfo: Codable, Hashable, Sendable {
    public var path: String
    public var identifier: String?
    public var name: String?
    /// CFBundleShortVersionString
    public var version: String?
    /// CFBundleVersion
    public var build: String?

    public init(path: String, identifier: String? = nil, name: String? = nil,
                version: String? = nil, build: String? = nil) {
        self.path = path; self.identifier = identifier; self.name = name
        self.version = version; self.build = build
    }
}
