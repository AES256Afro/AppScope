import Foundation
import Testing
@testable import AppScopeKit

private func tempFile(_ name: String) throws -> URL {
    let tmp = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.temporaryDirectory
    let dir = tmp.appendingPathComponent("ps-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent(name)
}

private func append(_ text: String, to url: URL) throws {
    let fh = try FileHandle(forWritingTo: url)
    try fh.seekToEnd()
    try fh.write(contentsOf: Data(text.utf8))
    try fh.close()
}

private func utc(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int, offset: Int = 0) -> Date {
    var c = DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s)
    c.timeZone = TimeZone(secondsFromGMT: offset)
    return Calendar(identifier: .gregorian).date(from: c)!
}

@Suite struct LineParserTests {
    @Test func isoTimestamps() {
        #expect(LogLineParser.timestamp(in: "2026-10-28T07:12:03Z hello") == utc(2026, 10, 28, 7, 12, 3))
        #expect(LogLineParser.timestamp(in: "2026-10-28 07:40:26.034811-0500 x")!.timeIntervalSince(utc(2026, 10, 28, 12, 40, 26)) - 0.034811 < 1e-5)
        #expect(LogLineParser.timestamp(in: "[2026-10-28 07:41:59,831] [WARNING] Sync")!.timeIntervalSince1970.truncatingRemainder(dividingBy: 1) > 0.83)
        #expect(LogLineParser.timestamp(in: "2026/10/28 07:12:03 +05:30 msg") == utc(2026, 10, 28, 7, 12, 3, offset: 19800))
        #expect(LogLineParser.timestamp(in: "no timestamp here") == nil)
    }

    @Test func accessLogAndSyslog() {
        let clf = #"127.0.0.1 - - [28/Oct/2026:07:12:03 +0000] "GET /health HTTP/1.1" 200 2"#
        #expect(LogLineParser.timestamp(in: clf) == utc(2026, 10, 28, 7, 12, 3))

        let now = utc(2026, 1, 2, 12, 0, 0)
        let dec = LogLineParser.timestamp(in: "Dec 31 23:59:00 host app[1]: hi", now: now)!
        #expect(Calendar(identifier: .gregorian).component(.year, from: dec) == 2025) // no year: last year, not the future
    }

    @Test func levels() {
        #expect(LogLineParser.level(of: "2026-10-28 07:42:02 [info] Flushing") == .info)
        #expect(LogLineParser.level(of: "[2026-10-28 07:41:59,831] [WARNING] Sync: Unable") == .warning)
        #expect(LogLineParser.level(of: #"ts=1 level=error msg="db down""#) == .error)
        #expect(LogLineParser.level(of: "2026-10-28 ERROR  something") == .error)
        #expect(LogLineParser.level(of: #"1.2.3.4 - - [x] "GET / HTTP/1.1" 503 12"#) == .error)
        #expect(LogLineParser.level(of: #"1.2.3.4 - - [x] "GET /a HTTP/1.1" 404 0"#) == .warning)
        #expect(LogLineParser.level(of: "Connection timed out after 30s") == .warning)
        #expect(LogLineParser.level(of: "Traceback (most recent call last):") == .error)
        #expect(LogLineParser.level(of: "all good, 0 errors") == .info)
    }

    @Test func stripsTimestampAndLevel() {
        #expect(LogLineParser.stripPrefix("2026-10-28 07:42:02 [info] [EventLogging] Flushing 5 events") == "[EventLogging] Flushing 5 events")
        #expect(LogLineParser.stripPrefix("[2026-10-28 07:41:59,831] [WARNING] Sync,638: Unable") == "Sync,638: Unable")
        #expect(LogLineParser.stripPrefix("2026-10-28T07:12:03Z ERROR boom") == "boom")
        #expect(LogLineParser.stripPrefix("2026-10-28 07:12:03 - worker started") == "worker started")
        #expect(LogLineParser.stripPrefix("plain line") == "plain line")
    }

    @Test func since() {
        let now = utc(2026, 10, 28, 12, 0, 0)
        #expect(LogLineParser.parseSince("10m", now: now) == now.addingTimeInterval(-600))
        #expect(LogLineParser.parseSince("2h", now: now) == now.addingTimeInterval(-7200))
        #expect(LogLineParser.parseSince("1d", now: now) == now.addingTimeInterval(-86_400))
        #expect(LogLineParser.parseSince("2026-10-28T07:00:00Z", now: now) == utc(2026, 10, 28, 7, 0, 0))
        #expect(LogLineParser.parseSince("2026-10-28 07:00", now: now) != nil)
        #expect(LogLineParser.parseSince("07:30", now: now) != nil)
        #expect(LogLineParser.parseSince("yesterday-ish", now: now) == nil)
    }

    @Test func levelNames() {
        #expect(LogLevel(name: "warn") == .warning)
        #expect(LogLevel(name: "Default") == .notice)
        #expect(LogLevel(name: "nope") == nil)
        #expect(LogLevel.error > LogLevel.warning)
    }
}

@Suite struct UnifiedLogTests {
    // Trimmed from real `log show --style ndjson` output on macOS 26.
    let sample = #"{"timezoneName":"","messageType":"Info","eventType":"logEvent","subsystem":"com.apple.CoreAnalytics","category":"client","processImagePath":"\/Applications\/Claude.app\/Contents\/MacOS\/Claude","timestamp":"2026-10-28 07:40:26.034811-0500","eventMessage":"Dropping \"x\" as it isn't used","processID":873}"#

    @Test func parsesEvent() throws {
        let e = try #require(UnifiedLog.parse(line: sample))
        #expect(e.level == .info)
        #expect(e.subsystem == "com.apple.CoreAnalytics")
        #expect(e.category == "client")
        #expect(e.pid == 873)
        #expect(e.message == "Dropping \"x\" as it isn't used")
        #expect(e.source.kind == .unified)
    }

    @Test func mapsLevelsAndSkipsNonEvents() {
        let err = sample.replacingOccurrences(of: #""messageType":"Info""#, with: #""messageType":"Error""#)
        #expect(UnifiedLog.parse(line: err)?.level == .error)
        let def = sample.replacingOccurrences(of: #""messageType":"Info""#, with: #""messageType":"Default""#)
        #expect(UnifiedLog.parse(line: def)?.level == .notice)
        #expect(UnifiedLog.parse(line: #"Filtering the log data using "processIdentifier == 873""#) == nil)
        #expect(UnifiedLog.parse(line: #"{"count":1,"finished":1}"#) == nil)
        let activity = sample.replacingOccurrences(of: "logEvent", with: "activityCreateEvent")
        #expect(UnifiedLog.parse(line: activity) == nil)
    }

    @Test func arguments() {
        #expect(UnifiedLog.predicate(pid: 873, processName: nil) == "processID == 873")
        #expect(UnifiedLog.predicate(pid: 1, processName: #"My "App""#) == #"process == "My \"App\"""#)
        let show = UnifiedLog.showArguments(predicate: "p", since: Date(), minLevel: .debug)
        #expect(show.contains("--info") && show.contains("--debug") && show.contains("ndjson"))
        #expect(!UnifiedLog.showArguments(predicate: "p", since: Date(), minLevel: .notice).contains("--info"))
        #expect(UnifiedLog.streamArguments(predicate: "p", minLevel: .error).suffix(2) == ["--level", "default"])
    }
}

@Suite struct FileTailerTests {
    @Test func foldsStackTracesAndInfersTimestamps() {
        let lines: [Substring] = [
            "2026-10-28 07:00:00 [info] starting",
            "2026-10-28 07:00:01 [info] request failed:",
            "Traceback (most recent call last):",
            "  File \"app.py\", line 3",
            "2026-10-28 07:00:02 [info] recovered",
        ]
        let events = FileTailer.events(from: lines, source: LogSource(kind: .file, path: "/x.log"), fallback: Date())
        #expect(events.count == 3)
        #expect(events[1].message.contains("Traceback"))
        #expect(events[1].level == .error) // lifted by the stack trace
        #expect(events.allSatisfy { !$0.timestampInferred })

        let plain = FileTailer.events(from: ["no", "timestamps"], source: LogSource(kind: .stdout), fallback: Date(timeIntervalSince1970: 5))
        #expect(plain.count == 2)
        #expect(plain.allSatisfy { $0.timestampInferred && $0.timestamp == Date(timeIntervalSince1970: 5) })
    }

    @Test func historyFiltersBySince() throws {
        let url = try tempFile("app.log")
        // Dates well in the past: files not modified since `since` are skipped outright.
        try Data("2020-01-01 07:00:00 [info] old\n2020-01-01 09:00:00 [error] new\n".utf8).write(to: url)
        let since = LogLineParser.timestamp(in: "2020-01-01 08:00:00")!
        let events = FileTailer.history(path: url.path, source: LogSource(kind: .file, path: url.path), since: since, maxLines: 100)
        #expect(events.map(\.message) == ["new"])
        #expect(events.first?.level == .error)
    }

    @Test func followsAppendsPartialLinesTruncationAndRotation() throws {
        let url = try tempFile("tail.log")
        try Data("existing line\n".utf8).write(to: url)
        let t = FileTailer(path: url.path, source: LogSource(kind: .stderr, path: url.path))
        t.seekToEnd()
        #expect(t.poll().isEmpty)

        try append("first\nsecond, no newline yet", to: url)
        #expect(t.poll().map(\.message) == ["first"])
        try append(" - done\n", to: url)
        #expect(t.poll().map(\.message) == ["second, no newline yet - done"])

        try Data("after truncate\n".utf8).write(to: url) // shorter than before: truncated
        #expect(t.poll().map(\.message) == ["after truncate"])

        let rotated = url.deletingLastPathComponent().appendingPathComponent("tail.log.1")
        try FileManager.default.moveItem(at: url, to: rotated)
        try Data("2026-10-28 10:00:00 [error] fresh file\n".utf8).write(to: url)
        let fresh = t.poll()
        #expect(fresh.map(\.message) == ["fresh file"])
        #expect(fresh.first?.level == .error)
    }
}

@Suite struct CrashReportTests {
    @Test func summarizesIPS() throws {
        let url = try tempFile("Demo-2026-10-28-064241.ips")
        let header = #"{"app_name":"Demo","timestamp":"2026-10-28 06:42:41.00 -0500","bug_type":"309","name":"Demo"}"#
        let body = #"{"pid":23297,"procPath":"/tmp/Demo","exception":{"type":"EXC_CRASH","signal":"SIGABRT"},"termination":{"namespace":"DYLD","indicator":"Library missing"}}"#
        try Data((header + "\n" + body).utf8).write(to: url)

        let r = CrashReports.summarize(path: url.path, date: Date())
        #expect(r.kind == .crash)
        #expect(r.pid == 23297)
        #expect(r.summary == "EXC_CRASH (SIGABRT) · Library missing")

        let e = CrashReports.event(for: r, currentPID: 23297)
        #expect(e.level == .fault)
        #expect(e.message.hasPrefix("Crashed (PID 23297, this process): EXC_CRASH"))
    }

    @Test func findsReportsByName() throws {
        // Names must match exactly up to the separator: "Demo-…" but not "Demolition-…".
        let names = ["Demo"]
        let file = "Demolition-2026-10-28-000000.ips"
        #expect(!names.contains(where: { file.hasPrefix($0 + "-") || file.hasPrefix($0 + "_") }))
    }
}

@Suite struct CollectorTests {
    @Test func plansSourcesForThisProcess() throws {
        let c = try LogCollector(pid: getpid(), options: .init(since: Date().addingTimeInterval(-60)))
        #expect(c.plan.pid == getpid())
        #expect(c.plan.unifiedPredicate == "processID == \(getpid())")
        #expect(!c.plan.crashNames.isEmpty)
    }

    @Test func filtersByLevelAndGrep() throws {
        let grep = try NSRegularExpression(pattern: "disk", options: .caseInsensitive)
        let c = try LogCollector(pid: getpid(), options: .init(since: Date(), minLevel: .warning, grep: grep))
        let src = LogSource(kind: .file, path: "/x.log")
        #expect(c.passes(LogEvent(timestamp: Date(), level: .error, source: src, message: "Disk full")))
        #expect(!c.passes(LogEvent(timestamp: Date(), level: .info, source: src, message: "disk ok")))
        #expect(!c.passes(LogEvent(timestamp: Date(), level: .error, source: src, message: "network down")))
    }
}

@Suite struct HandoffTests {
    @Test func followResumesExactlyWhereHistoryStopped() throws {
        let url = try tempFile("handoff.log")
        try Data("2026-10-28 07:00:00 [info] one\n2026-10-28 07:00:01 [info] two\npartial".utf8).write(to: url)
        let src = LogSource(kind: .file, path: url.path)
        let h = FileTailer.historyWithOffset(path: url.path, source: src, since: nil, maxLines: 100)
        #expect(h.events.map(\.message) == ["one", "two"]) // partial line held back

        try append(" line\n2026-10-28 07:00:02 [info] three\n", to: url) // written "between" history and follow
        let t = FileTailer(path: url.path, source: src)
        t.seek(to: try #require(h.endOffset), inode: try #require(h.inode))
        #expect(t.poll().map(\.message) == ["partial line", "three"])
    }
}
