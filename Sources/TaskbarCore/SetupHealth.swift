import Foundation

public enum SetupAlertID: String, CaseIterable, Sendable, Codable, Identifiable {
    case accessibility
    case screenRecording
    case trackpadGestureConflict
    case loginItemsApproval
    case inputRecovery

    public var id: String { rawValue }
}

public enum SetupAlertSeverity: Equatable, Sendable {
    case required
    case optional

    public var title: String {
        switch self {
        case .required: return "Required"
        case .optional: return "Optional"
        }
    }
}

public struct SetupHealthInput: Equatable, Sendable {
    public var accessibilityGranted: Bool
    public var previewsEnabled: Bool
    public var screenRecordingGranted: Bool
    public var gestureEnabled: Bool
    public var gestureConflict: Bool
    public var loginAtLoginEnabled: Bool
    public var loginNeedsApproval: Bool
    public var shortcutNeedsRecovery: Bool
    public var gestureNeedsRecovery: Bool
    public var dismissed: Set<String>

    public init(
        accessibilityGranted: Bool,
        previewsEnabled: Bool,
        screenRecordingGranted: Bool,
        gestureEnabled: Bool,
        gestureConflict: Bool,
        loginAtLoginEnabled: Bool,
        loginNeedsApproval: Bool,
        shortcutNeedsRecovery: Bool,
        gestureNeedsRecovery: Bool,
        dismissed: Set<String> = []
    ) {
        self.accessibilityGranted = accessibilityGranted
        self.previewsEnabled = previewsEnabled
        self.screenRecordingGranted = screenRecordingGranted
        self.gestureEnabled = gestureEnabled
        self.gestureConflict = gestureConflict
        self.loginAtLoginEnabled = loginAtLoginEnabled
        self.loginNeedsApproval = loginNeedsApproval
        self.shortcutNeedsRecovery = shortcutNeedsRecovery
        self.gestureNeedsRecovery = gestureNeedsRecovery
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
        if !input.accessibilityGranted {
            active.append(.accessibility)
        }
        if input.previewsEnabled && !input.screenRecordingGranted {
            active.append(.screenRecording)
        }
        if input.gestureEnabled && input.gestureConflict {
            active.append(.trackpadGestureConflict)
        }
        if input.loginAtLoginEnabled && input.loginNeedsApproval {
            active.append(.loginItemsApproval)
        }
        if input.accessibilityGranted && (input.shortcutNeedsRecovery || input.gestureNeedsRecovery) {
            active.append(.inputRecovery)
        }
        let visible = active.filter { !input.dismissed.contains($0.rawValue) }
        return SetupAlertSummary(active: active, visible: visible, hasIgnored: !input.dismissed.isEmpty)
    }
}
