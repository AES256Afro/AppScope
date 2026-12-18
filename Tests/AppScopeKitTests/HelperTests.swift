import Foundation
import Testing
@testable import AppScopeKit

@Suite struct HelperTests {
    @Test func labelsAreReverseDNSOnly() {
        #expect(HelperIdentity.isValidLabel("com.vendor.agent"))
        #expect(HelperIdentity.isValidLabel("homebrew.mxcl.nginx"))
        #expect(HelperIdentity.isValidLabel("com.apple.syslogd"))
        #expect(!HelperIdentity.isValidLabel("../../etc/passwd"))
        #expect(!HelperIdentity.isValidLabel("com.x/../y"))
        #expect(!HelperIdentity.isValidLabel("a b"))
        #expect(!HelperIdentity.isValidLabel("com.x;rm"))
        #expect(!HelperIdentity.isValidLabel(""))
        #expect(!HelperIdentity.isValidLabel(".hidden"))
        #expect(!HelperIdentity.isValidLabel("com.vendör.agent"))
    }

    @Test func lsofArgumentsAreFixed() {
        #expect(OpenFiles.lsofArguments(pids: [1, 2], networkOnly: true) == ["-w", "-n", "-P", "-a", "-i", "-p", "1,2", "-F", "ftaPnT"])
        #expect(OpenFiles.lsofArguments(pids: [7], networkOnly: false) == ["-w", "-n", "-P", "-p", "7", "-F", "ftaPnT"])
    }

    @Test func serviceAnswersOnlyWhatItShould() throws {
        let service = HelperService()
        let me = getpid()

        var info: [Int32: HelperTaskInfo] = [:]
        service.taskInfo([NSNumber(value: me), NSNumber(value: -5)]) { info = (try? JSONDecoder().decode([Int32: HelperTaskInfo].self, from: $0)) ?? [:] }
        #expect(info[me] != nil)
        #expect(info[-5] == nil)

        var details: HelperProcessDetails?
        service.processDetails(me) { d in details = d.flatMap { try? JSONDecoder().decode(HelperProcessDetails.self, from: $0) } }
        #expect(details?.arguments.isEmpty == false)
        // The environment is never part of the answer.
        var raw = Data()
        service.processDetails(me) { raw = $0 ?? Data() }
        let keys = (try JSONSerialization.jsonObject(with: raw) as? [String: Any]).map { Set($0.keys) }
        #expect(keys == ["arguments", "workingDirectory"])

        var printed: String? = "x"
        service.launchctlPrint("../../etc/passwd") { out, _ in printed = out }
        #expect(printed == nil)

        var listed: String? = "x"
        service.lsof((1...501).map { NSNumber(value: $0) }, networkOnly: true) { listed = $0 }
        #expect(listed == nil)
    }

    @Test func clientGivesUpQuicklyWithoutTheHelper() {
        // Disabled in tests by default; enabled, with no helper registered, a call must return
        // nil (not hang) and later calls are skipped for a while.
        let client = PrivilegedHelper()
        #expect(client.version() == nil)
        client.enabled = true
        let start = Date()
        _ = client.taskInfo(pids: [1])
        _ = client.taskInfo(pids: [1])
        #expect(Date().timeIntervalSince(start) < 4)
    }
}
