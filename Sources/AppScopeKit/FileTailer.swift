import Darwin
import Foundation

/// Reads a text log's recent history, then follows new lines like `tail -F`
/// (survives truncation and rotation).
final class FileTailer {
    let path: String
    let source: LogSource
    private var offset: UInt64 = 0
    private var inode: UInt64 = 0
    private var partial = Data()
    static let maxLineBytes = 256 * 1024
    private var lastLevel: LogLevel = .info
    private var lastTimestamp: Date?

    /// Largest tail read for history; older content is ignored.
    static let historyBytes = 4 << 20
    /// Largest chunk read per poll, so a burst can't stall the loop.
    static let pollBytes = 1 << 20

    init(path: String, source: LogSource) {
        self.path = path
        self.source = source
    }

    /// Lines at or after `since` (or the last `maxLines` if `since` is nil).
    static func history(path: String, source: LogSource, since: Date?, maxLines: Int) -> [LogEvent] {
        historyWithOffset(path: path, source: source, since: since, maxLines: maxLines).events
    }

    /// Also returns where reading stopped, so following can resume exactly there.
    static func historyWithOffset(path: String, source: LogSource, since: Date?, maxLines: Int)
        -> (events: [LogEvent], endOffset: UInt64?, inode: UInt64?) {
        guard let st = stat(path), st.isRegular else { return ([], nil, nil) }
        if let since, st.mtime < since { return ([], st.size, st.inode) }
        guard let fh = FileHandle(forReadingAtPath: path) else { return ([], nil, nil) }
        defer { try? fh.close() }
        let start = st.size > UInt64(historyBytes) ? st.size - UInt64(historyBytes) : 0
        guard (try? fh.seek(toOffset: start)) != nil,
              let data = try? fh.read(upToCount: Int(st.size - start)) else { return ([], nil, nil) }
        // Only complete lines: a trailing partial line is left for the follower.
        let complete = data.lastIndex(of: 0x0A).map { data[data.startIndex...$0] } ?? Data()
        let end = start + UInt64(complete.count)

        var lines = String(decoding: complete, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true)
        if start > 0, !lines.isEmpty { lines.removeFirst() } // started mid-line
        let events = events(from: lines, source: source, fallback: st.mtime)
        let recent = since.map { s in events.filter { $0.timestamp >= s } } ?? events
        return (Array(recent.suffix(maxLines)), end, st.inode)
    }

    /// Turns raw lines into events: continuation lines (stack traces, wrapped
    /// JSON) fold into the entry above when the file has timestamps.
    static func events(from lines: [Substring], source: LogSource, fallback: Date) -> [LogEvent] {
        // Lines before the first timestamp borrow it, so they sort where they belong.
        let firstStamp = lines.lazy.prefix(200).compactMap { LogLineParser.timestamp(in: String($0)) }.first
        var events: [LogEvent] = []
        var current = firstStamp
        for raw in lines {
            let line = String(raw)
            if let ts = LogLineParser.timestamp(in: line) {
                current = ts
                events.append(LogEvent(timestamp: ts, level: LogLineParser.level(of: line), source: source,
                                       message: LogLineParser.stripPrefix(line)))
            } else if firstStamp != nil, !events.isEmpty, events[events.count - 1].message.count < 16_384 {
                events[events.count - 1].message += "\n" + line
                // A stack trace under an INFO line is still worth surfacing.
                let level = LogLineParser.level(of: line)
                if level > events[events.count - 1].level, level >= .error { events[events.count - 1].level = level }
            } else {
                events.append(LogEvent(timestamp: current ?? fallback, timestampInferred: true,
                                       level: LogLineParser.level(of: line), source: source, message: line))
            }
        }
        return events
    }

    /// Start following from the current end of file.
    func seekToEnd() {
        guard let st = Self.stat(path) else { return }
        offset = st.size
        inode = st.inode
    }

    /// Resume where history stopped reading.
    func seek(to offset: UInt64, inode: UInt64) {
        self.offset = offset
        self.inode = inode
    }

    /// Follow a file that just appeared: read it from the beginning.
    func seekToStart() {
        offset = 0
        inode = Self.stat(path)?.inode ?? 0
    }

    /// New complete lines since the last poll.
    func poll(now: Date = Date()) -> [LogEvent] {
        guard let st = Self.stat(path), st.isRegular else { return [] }
        if st.inode != inode || st.size < offset { // rotated or truncated
            inode = st.inode
            offset = 0
            partial.removeAll()
        }
        guard st.size > offset, let fh = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? fh.close() }
        guard (try? fh.seek(toOffset: offset)) != nil,
              let data = try? fh.read(upToCount: Self.pollBytes), !data.isEmpty else { return [] }
        offset += UInt64(data.count)
        partial.append(data)
        // A file with no newlines (binary, one huge JSON line) would grow this by pollBytes per
        // poll forever. Past 256 KB, emit what is there as one line.
        if partial.count > Self.maxLineBytes, partial.firstIndex(of: 0x0A) == nil { partial.append(0x0A) }

        var events: [LogEvent] = []
        while let nl = partial.firstIndex(of: 0x0A) {
            let line = String(decoding: partial[partial.startIndex..<nl], as: UTF8.self)
            partial.removeSubrange(partial.startIndex...nl)
            guard !line.isEmpty else { continue }
            let ts = LogLineParser.timestamp(in: line, now: now)
            // Indented lines continue the previous entry (stack traces): keep its level.
            let continuation = ts == nil && (line.first == " " || line.first == "\t")
            let level = continuation ? max(lastLevel, LogLineParser.level(of: line)) : LogLineParser.level(of: line)
            if !continuation { lastLevel = level }
            if let ts { lastTimestamp = ts }
            events.append(LogEvent(timestamp: ts ?? now, timestampInferred: ts == nil,
                                   level: level, source: source, message: ts == nil ? line : LogLineParser.stripPrefix(line)))
        }
        return events
    }

    struct FileStat { var size: UInt64; var inode: UInt64; var mtime: Date; var isRegular: Bool }

    static func stat(_ path: String) -> FileStat? {
        guard let s = statFile(path) else { return nil }
        let mtime = Date(timeIntervalSince1970: TimeInterval(s.st_mtimespec.tv_sec) + TimeInterval(s.st_mtimespec.tv_nsec) / 1e9)
        return FileStat(size: UInt64(s.st_size), inode: UInt64(s.st_ino), mtime: mtime,
                        isRegular: s.st_mode & S_IFMT == S_IFREG)
    }
}

/// File-level so `stat(_:_:)` resolves to the libc call, not `FileTailer.stat`.
private func statFile(_ path: String) -> stat? {
    var s = stat()
    return stat(path, &s) == 0 ? s : nil
}
