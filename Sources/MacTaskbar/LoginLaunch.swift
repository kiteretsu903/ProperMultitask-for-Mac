import AppKit
import ServiceManagement

@MainActor protocol LoginLaunchBackend: AnyObject {
    var state: SMAppService.Status { get }
    func register() throws
    func unregister() throws
    func openSettings()
}
@MainActor private final class SystemLoginLaunchBackend: LoginLaunchBackend {
    var state: SMAppService.Status { SMAppService.mainApp.status }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
    func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}

/// The system service is the source of truth. Never register during startup or
/// restore a cached preference over a change made in System Settings.
@MainActor final class LoginLaunchService {
    private let backend: any LoginLaunchBackend
    let allowed: Bool
    private(set) var state: SMAppService.Status = .notRegistered
    private(set) var error: String?
    private var attemptedEnabled: Bool?
    var changed: (() -> Void)?
    init(allowed: Bool = true, backend: (any LoginLaunchBackend)? = nil) {
        self.allowed = allowed; self.backend = backend ?? SystemLoginLaunchBackend()
        refresh()
    }
    var enabled: Bool { state == .enabled || state == .requiresApproval }
    var needsApproval: Bool { state == .requiresApproval }
    var canRetry: Bool { allowed && error != nil && attemptedEnabled != nil }
    var status: String {
        if let error { return error }
        guard allowed else { return "Unavailable in this isolated test session." }
        switch state {
        case .notRegistered: return "Off"
        case .enabled: return "Enabled — starts quietly when you sign in."
        case .requiresApproval: return "Approval required in System Settings."
        case .notFound: return "Off — no login registration found."
        @unknown default: return "Login service status unavailable."
        }
    }
    func refresh() {
        let next: SMAppService.Status = allowed ? backend.state : .notRegistered
        guard state != next else { return }
        state = next; error = nil; attemptedEnabled = nil; changed?()
    }
    func setEnabled(_ value: Bool) {
        guard allowed else { return }
        refresh(); error = nil; attemptedEnabled = value
        do {
            if value {
                if !enabled { try backend.register() }
            } else if enabled { try backend.unregister() }
        } catch {
            self.error = "Could not \(value ? "enable" : "disable") login startup: \(error.localizedDescription)"
        }
        // A successful registration may still require approval. Even a throwing
        // call can change state; show the actual result alongside any failure.
        state = backend.state
        if (value && enabled) || (!value && state == .notRegistered) { error = nil }
        if error == nil { attemptedEnabled = nil }
        changed?()
    }
    func retry() { if let value = attemptedEnabled { setEnabled(value) } }
    func openSettings() { guard allowed else { return }; backend.openSettings() }
}

enum LaunchOrigin {
    static func isLoginEvent(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventID == AEEventID(kAEOpenApplication) else { return false }
        return event.paramDescriptor(forKeyword:AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }
    static func shouldShowPermissionSettings(accessibility: Bool, isolated: Bool, atLogin: Bool) -> Bool {
        !accessibility && !isolated && !atLogin
    }
}
