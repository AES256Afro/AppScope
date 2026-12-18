import SwiftUI
import ServiceManagement
import AppScopeKit

/// Opens the app's Settings window (General is its first tab).
@MainActor
func openAppSettings() {
    NSApp.activate(ignoringOtherApps: true)
    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
}

/// Settings › General: the privileged helper and Full Disk Access, each with a status line and a
/// button that goes straight to where it is turned on.
struct PermissionsSection: View {
    @StateObject private var model = HelperModel()

    var body: some View {
        Section("Access to other users' processes") {
            LabeledContent("Privileged helper") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.statusText)
                    Text(model.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                switch model.status {
                case .notRegistered, .notFound:
                    Button("Turn On…") { model.register() }.disabled(!model.canRegister)
                case .requiresApproval:
                    Button("Open Login Items Settings") { SMAppService.openSystemSettingsLoginItems() }
                    Button("Check Again") { model.refresh() }
                case .enabled:
                    Button("Turn Off") { model.unregister() }
                @unknown default:
                    EmptyView()
                }
            }
            if let error = model.error { Text(error).foregroundStyle(Theme.err).font(.caption).textSelection(.enabled) }
            Text("Without the helper, root daemons and other users' processes show no CPU, memory, arguments, open files or sockets. The helper is a small launchd daemon inside AppScope.app that reads those as root and answers only AppScope; it never reads a process's environment and runs no other command. The `appscope` command inside the app uses it too.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            LabeledContent("Full Disk Access") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.fullDiskAccess ? "Granted" : "Not granted")
                    Text("Lets AppScope read other apps' containers and some log folders. Optional.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Open Full Disk Access Settings") {
                    // System Settings › Privacy & Security › Full Disk Access. Add AppScope with "+".
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                }
                Button("Check Again") { model.refresh() }
            }
        }
        .onAppear { model.refresh() }
    }
}

@MainActor
final class HelperModel: ObservableObject {
    @Published var status: SMAppService.Status = .notRegistered
    @Published var answering = false
    @Published var fullDiskAccess = false
    @Published var error: String?

    private let service = SMAppService.daemon(plistName: HelperIdentity.plistName)

    /// Registration needs a signed AppScope.app that carries the helper (`make app SIGN_IDENTITY=...`).
    var canRegister: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
            && FileManager.default.fileExists(atPath: Bundle.main.bundleURL
                .appendingPathComponent("Contents/Library/LaunchDaemons/\(HelperIdentity.plistName)").path)
    }

    var statusText: String {
        switch status {
        case .enabled: return answering ? "On" : "On, not answering yet"
        case .requiresApproval: return "Waiting for your approval"
        case .notRegistered: return "Off"
        case .notFound: return "Not available in this build"
        @unknown default: return "Unknown"
        }
    }

    var detail: String {
        switch status {
        case .requiresApproval:
            return "In System Settings › General › Login Items & Extensions, turn on AppScope under \"Allow in the Background\". Your password is asked once."
        case .enabled where !answering:
            return "If this stays, turn the helper off and on again. It only answers a Developer ID signed AppScope."
        case .notFound:
            return "This copy of AppScope was built without the helper or without a signature (make app SIGN_IDENTITY=...). Use a release build from https://github.com/AES256Afro/AppScope/releases."
        case .notRegistered where !canRegister:
            return "This copy of AppScope was built without the helper or without a signature (make app SIGN_IDENTITY=...). Use a release build from https://github.com/AES256Afro/AppScope/releases."
        default:
            return ""
        }
    }

    func refresh() {
        status = service.status
        PrivilegedHelper.shared.resetAvailability()
        fullDiskAccess = Self.hasFullDiskAccess()
        Task.detached {
            let ok = PrivilegedHelper.shared.version() != nil
            await MainActor.run { self.answering = ok }
        }
    }

    func register() {
        error = nil
        do { try service.register() } catch { self.error = "Couldn't turn the helper on: \(error.localizedDescription)" }
        refresh()
        if status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    func unregister() {
        error = nil
        service.unregister { [weak self] err in
            Task { @MainActor in
                if let err { self?.error = "Couldn't turn the helper off: \(err.localizedDescription)" }
                self?.refresh()
            }
        }
    }

    /// The TCC database is readable only with Full Disk Access.
    static func hasFullDiskAccess() -> Bool {
        let path = NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"
        guard let h = FileHandle(forReadingAtPath: path) else { return false }
        try? h.close()
        return true
    }
}
