import Foundation

public enum SetupAlertID: String, CaseIterable, Sendable, Codable, Identifiable {
    case accessibility
    case screenRecording
    case trackpadGestureConflict
    case windowGestureEngine
    case loginItemsApproval
    case inputRecovery

    public var id: String { rawValue }
}

public enum SetupAlertSeverity: Equatable, Sendable {
    case required
    case optional

    public var title: String {
        switch self {
        case .required: return L10n.tr("Required")
        case .optional: return L10n.tr("Optional")
        }
    }
}

public struct SetupHealthInput: Equatable, Sendable {
    public var accessibilityGranted: Bool
    public var previewsEnabled: Bool
    public var screenRecordingGranted: Bool
    public var windowGestureEnabled: Bool
    public var windowGestureConflict: Bool
    public var loginAtLoginEnabled: Bool
    public var loginNeedsApproval: Bool
    public var shortcutNeedsRecovery: Bool
    public var gestureNeedsRecovery: Bool
    public var windowGestureNeedsRecovery: Bool
    public var windowGestureNeedsEngine: Bool
    public var appPanelOnly: Bool
    public var accessibilityRequired: Bool
    public var dismissed: Set<String>

    public init(
        accessibilityGranted: Bool,
        previewsEnabled: Bool,
        screenRecordingGranted: Bool,
        windowGestureEnabled: Bool = false,
        windowGestureConflict: Bool = false,
        loginAtLoginEnabled: Bool,
        loginNeedsApproval: Bool,
        shortcutNeedsRecovery: Bool,
        gestureNeedsRecovery: Bool,
        windowGestureNeedsRecovery: Bool = false,
        windowGestureNeedsEngine: Bool = false,
        appPanelOnly: Bool = false,
        accessibilityRequired: Bool = true,
        dismissed: Set<String> = []
    ) {
        self.accessibilityGranted = accessibilityGranted
        self.previewsEnabled = previewsEnabled
        self.screenRecordingGranted = screenRecordingGranted
        self.windowGestureEnabled = windowGestureEnabled
        self.windowGestureConflict = windowGestureConflict
        self.loginAtLoginEnabled = loginAtLoginEnabled
        self.loginNeedsApproval = loginNeedsApproval
        self.shortcutNeedsRecovery = shortcutNeedsRecovery
        self.gestureNeedsRecovery = gestureNeedsRecovery
        self.windowGestureNeedsRecovery = windowGestureNeedsRecovery
        self.windowGestureNeedsEngine = windowGestureNeedsEngine
        self.appPanelOnly = appPanelOnly
        self.accessibilityRequired = accessibilityRequired
        self.dismissed = dismissed
    }
}

public struct SetupAlertSummary: Equatable, Sendable {
    public let active: [SetupAlertID]
    public let visible: [SetupAlertID]
    public let hasIgnored: Bool

    public init(active: [SetupAlertID], visible: [SetupAlertID], hasIgnored: Bool) {
        self.active = active
        self.visible = visible
        self.hasIgnored = hasIgnored
    }
}

public enum SetupHealth {
    /// Evaluates active setup and permission alerts with root-cause deduplication.
    public static func evaluate(_ input: SetupHealthInput) -> SetupAlertSummary {
        var active: [SetupAlertID] = []
        if input.accessibilityRequired && !input.accessibilityGranted {
            active.append(.accessibility)
        }
        if !input.appPanelOnly && input.previewsEnabled && !input.screenRecordingGranted {
            active.append(.screenRecording)
        }
        if input.windowGestureEnabled && input.windowGestureConflict {
            active.append(.trackpadGestureConflict)
        }
        if input.windowGestureEnabled && input.windowGestureNeedsEngine {
            active.append(.windowGestureEngine)
        }
        if input.loginAtLoginEnabled && input.loginNeedsApproval {
            active.append(.loginItemsApproval)
        }
        if (input.accessibilityGranted || !input.accessibilityRequired) &&
            (input.shortcutNeedsRecovery || input.gestureNeedsRecovery || input.windowGestureNeedsRecovery) {
            active.append(.inputRecovery)
        }
        let visible = active.filter { !input.dismissed.contains($0.rawValue) }
        return SetupAlertSummary(active: active, visible: visible, hasIgnored: !input.dismissed.isEmpty)
    }
}
