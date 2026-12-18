import Foundation
import AppScopeKit

// appscope-helper: AppScope's privileged helper. launchd starts it as root on the first
// connection (SMAppService registers Contents/Library/LaunchDaemons/com.aes256.appscope.helper.plist)
// and it exits after two idle minutes. What it answers is fixed in AppScopeKit/PrivilegedHelper.swift.

final class Delegate: NSObject, NSXPCListenerDelegate {
    private let lock = NSLock()
    private var open = 0
    private var lastActivity = Date()

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // Messages from code that doesn't meet the requirement never reach the exported object.
        connection.setCodeSigningRequirement(HelperIdentity.clientRequirement)
        connection.exportedInterface = NSXPCInterface(with: AppScopeHelperXPC.self)
        connection.exportedObject = HelperService()
        connection.invalidationHandler = { [weak self] in self?.closed() }
        lock.lock(); open += 1; lastActivity = Date(); lock.unlock()
        connection.resume()
        return true
    }

    private func closed() {
        lock.lock(); open -= 1; lastActivity = Date(); lock.unlock()
    }

    var idleFor: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return open > 0 ? 0 : Date().timeIntervalSince(lastActivity)
    }
}

guard getuid() == 0 else {
    FileHandle.standardError.write(Data("appscope-helper runs as a launchd daemon (root). Turn it on in AppScope › Settings › General.\n".utf8))
    exit(1)
}

let delegate = Delegate()
let listener = NSXPCListener(machServiceName: HelperIdentity.machService)
listener.delegate = delegate
listener.resume()

let idle = DispatchSource.makeTimerSource(queue: .global())
idle.schedule(deadline: .now() + 30, repeating: 30)
idle.setEventHandler { if delegate.idleFor > 120 { exit(0) } }
idle.resume()

dispatchMain()
