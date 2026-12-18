import CoreServices
import Foundation

/// Records every file created, changed, renamed, or removed on the startup disk while it runs
/// (FSEvents), so an install report can list what the installer wrote, not just what it
/// registered. FSEvents also keeps history, so a recorder can start from an earlier event ID.
public final class FileChangeRecorder: @unchecked Sendable {
    public struct Entry: Codable, Sendable, Hashable {
        public enum Action: String, Codable, Sendable { case created, modified, removed, renamed }
        public var path: String
        public var action: Action
        public var isDirectory: Bool
    }

    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "appscope.fsevents")
    private let lock = NSLock()
    private var changes: [String: Entry] = [:]
    private var order: [String] = []
    public private(set) var startEventID: FSEventStreamEventId = 0
    public private(set) var lastEventID: FSEventStreamEventId = 0
    /// Called (on a background queue) whenever new events arrive.
    public var onChange: (@Sendable (Int) -> Void)?

    /// Paths that churn all the time and say nothing about an install.
    public static let noise = [
        "/private/var/folders/", "/private/var/db/", "/private/var/log/", "/private/var/tmp/", "/private/tmp/", "/tmp/",
        "/.Spotlight-V100", "/.fseventsd", "/System/Volumes/", "/dev/", "/private/var/vm/", "/private/var/run/",
        "/Library/Caches/", "/Library/Logs/", "/private/var/networkd/", "/Library/Application Support/CrashReporter/",
        "/Library/Biome/", "/Library/Trial/", "/Library/Daemon Containers/", "/Library/Metadata/",
        // PackageKit stages payloads here, then moves them into place.
        "/Library/InstallerSandboxes/", "/private/var/install/",
    ]
    static let userNoise = ["/Library/Caches/", "/Library/Logs/", "/Library/Containers/com.apple.", "/Library/Group Containers/",
                            "/Library/Application Support/com.apple.", "/Library/Biome/", "/Library/Saved Application State/",
                            "/Library/HTTPStorages/", "/Library/WebKit/", "/Library/Cookies/", "/Library/Metadata/", "/.Trash/",
                            "/Library/Daemon Containers/", "/Library/Mail/", "/Library/Messages/", "/Library/Safari/",
                            "/Library/Assistant/", "/Library/Calendars/", "/Library/Suggestions/", "/Library/IdentityServices/",
                            "/Library/Application Support/CloudDocs/", "/Library/Mobile Documents/", "/Library/Accounts/"]

    public init() {}

    public var eventIDNow: FSEventStreamEventId { FSEventsGetCurrentEventId() }

    /// Starts watching `/` (and everything under it). `since` replays history from that event ID.
    public func start(since: FSEventStreamEventId? = nil, ignoring extraNoise: [String] = []) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let ignore = Self.noise + Self.userNoise.map { home + $0 } + extraNoise
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        startEventID = since ?? FSEventsGetCurrentEventId()
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, ids in
            let me = Unmanaged<FileChangeRecorder>.fromOpaque(info!).takeUnretainedValue()
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            me.record(list, flags: UnsafeBufferPointer(start: flags, count: count), ids: UnsafeBufferPointer(start: ids, count: count))
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes)
        guard let s = FSEventStreamCreate(nil, callback, &context, ["/"] as CFArray, startEventID, 0.5, flags) else { return false }
        ignored = ignore
        stream = s
        FSEventStreamSetDispatchQueue(s, queue)
        return FSEventStreamStart(s)
    }

    private var ignored: [String] = []

    private func record(_ paths: [String], flags: UnsafeBufferPointer<FSEventStreamEventFlags>, ids: UnsafeBufferPointer<FSEventStreamEventId>) {
        var added = 0
        lock.lock()
        for (i, raw) in paths.enumerated() {
            let f = Int(flags[i])
            lastEventID = max(lastEventID, ids[i])
            // The data volume shows up both ways; report the path users know.
            var path = raw.hasPrefix("/System/Volumes/Data/") ? String(raw.dropFirst("/System/Volumes/Data".count)) : raw
            if path.hasPrefix("/private/etc/") { path = String(path.dropFirst("/private".count)) }
            if f & kFSEventStreamEventFlagHistoryDone != 0 || ignored.contains(where: { path.hasPrefix($0) }) { continue }
            let name = (path as NSString).lastPathComponent
            if name == ".DS_Store" || name.hasPrefix(".dat") || name.hasSuffix(".swp") { continue }
            let isDir = f & kFSEventStreamEventFlagItemIsDir != 0
            let exists = FileManager.default.fileExists(atPath: path)
            let action: Entry.Action
            if f & kFSEventStreamEventFlagItemRemoved != 0 && !exists { action = .removed }
            else if f & kFSEventStreamEventFlagItemCreated != 0 { action = .created }
            else if f & kFSEventStreamEventFlagItemRenamed != 0 { action = exists ? .created : .removed }
            else { action = .modified }
            if let previous = changes[path] {
                // Created then modified is still "created"; created then removed drops out.
                if previous.action == .created && action == .removed { changes[path] = nil; order.removeAll { $0 == path }; continue }
                if previous.action == .created && action == .modified { continue }
            } else {
                order.append(path)
                added += 1
            }
            changes[path] = Entry(path: path, action: action, isDirectory: isDir)
        }
        lock.unlock()
        if added > 0 { onChange?(added) }
    }

    public func stop() {
        guard let s = stream else { return }
        FSEventStreamFlushSync(s)
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    /// Everything recorded, in the order first seen.
    public var entries: [Entry] {
        lock.lock(); defer { lock.unlock() }
        return order.compactMap { changes[$0] }
    }

    public func reset() {
        lock.lock(); changes = [:]; order = []; lock.unlock()
    }

    deinit { stop() }
}

extension FileChangeRecorder.Entry {
    /// Groups changes by where they landed: everything inside an .app counts as that app, and
    /// other paths group by their first three folders.
    public static func grouped(_ entries: [Self]) -> [(group: String, entries: [Self])] {
        var groups: [String: [Self]] = [:]
        var order: [String] = []
        for e in entries {
            let key: String
            if let r = e.path.range(of: ".app/") ?? (e.path.hasSuffix(".app") ? e.path.range(of: ".app", options: .backwards) : nil) {
                key = String(e.path[..<r.lowerBound]) + ".app"
            } else {
                let parts = e.path.split(separator: "/").prefix(e.path.hasPrefix("/Users/") ? 5 : 3)
                key = "/" + parts.joined(separator: "/")
            }
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(e)
        }
        return order.map { ($0, groups[$0]!) }
    }
}
