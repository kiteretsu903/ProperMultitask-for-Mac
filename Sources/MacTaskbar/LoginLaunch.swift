import AppKit
import ServiceManagement
import TaskbarCore

/// The system service is the source of truth. Never register during startup or
/// restore a cached preference over a change made in System Settings.
@MainActor final class LoginLaunchService {
    let allowed: Bool
    private(set) var state: SMAppService.Status = .notRegistered
    private(set) var error: String?
    private var attemptedEnabled: Bool?
    var changed: (() -> Void)?
    init(allowed: Bool = true) {
        self.allowed = allowed
        refresh()
    }
    var enabled: Bool { state == .enabled || state == .requiresApproval }
    var needsApproval: Bool { state == .requiresApproval }
    var canRetry: Bool { allowed && error != nil && attemptedEnabled != nil }
    var status: String {
        if let error { return error }
        guard allowed else { return L10n.tr("Unavailable") }
        switch state {
        case .notRegistered, .notFound: return L10n.tr("Off")
        case .enabled: return L10n.tr("Enabled")
        case .requiresApproval: return L10n.tr("Approval required in System Settings")
        @unknown default: return L10n.tr("Unavailable")
        }
    }
    func refresh() {
        let next: SMAppService.Status = allowed ? SMAppService.mainApp.status : .notRegistered
        guard state != next else { return }
        state = next; error = nil; attemptedEnabled = nil; changed?()
    }
    func setEnabled(_ value: Bool) {
        guard allowed else { return }
        refresh(); error = nil; attemptedEnabled = value
        do {
            if value {
                if !enabled { try SMAppService.mainApp.register() }
            } else if enabled { try SMAppService.mainApp.unregister() }
        } catch {
            self.error = value
                ? L10n.fmt("Could not enable login startup: %@", error.localizedDescription)
                : L10n.fmt("Could not disable login startup: %@", error.localizedDescription)
        }
        // A successful registration may still require approval. Even a throwing
        // call can change state; show the actual result alongside any failure.
        state = SMAppService.mainApp.status
        if (value && enabled) || (!value && state == .notRegistered) { error = nil }
        if error == nil { attemptedEnabled = nil }
        changed?()
    }
    func retry() { if let value = attemptedEnabled { setEnabled(value) } }
    func openSettings() { guard allowed else { return }; SMAppService.openSystemSettingsLoginItems() }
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
