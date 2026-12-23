import AppKit
import TaskbarCore

/// Semantic eligibility is independent of visibility, title, app name and pixel content.
/// Independently implemented: ordinary and unknown windows fail open; only positive
/// auxiliary evidence removes a previously published destination.
struct WindowEligibilityFacts {
    var layer: Int?
    var main: Bool?
    var modal: Bool?
    var fullscreen: Bool?
    var closeAbsent: Bool?
    var minimizeAbsent: Bool?
    var zoomAbsent: Bool?
    var resizable: Bool?
    var parent: WindowIdentity?
    var initialObservation = false
}

enum WindowEligibilityDecision: Equatable {
    case independent
    case unresolved
    case attached(WindowIdentity)
    case auxiliary

    var excludes: Bool {
        switch self { case .attached, .auxiliary: return true; default: return false }
    }
    var reason: String {
        switch self {
        case .independent: return "independent"
        case .unresolved: return "insufficient-evidence"
        case .attached: return "attached-window"
        case .auxiliary: return "elevated-nonmodal-undecorated"
        }
    }
}

enum FullscreenCompatibility {
    // VLC creates an AXUnknown fullscreen surface. Keep this exception app-specific.
    static let customApps: Set<String> = ["org.videolan.vlc"]
}

enum WindowEligibility {
    static let minimumSize = CGSize(width: 80, height: 50)
    static func hasMinimumSize(_ size: CGSize) -> Bool {
        size.width >= minimumSize.width && size.height >= minimumSize.height
    }
    static func admitsSubrole(_ readSubrole: String?, bundleID: String?) -> Bool {
        let subrole = readSubrole ?? ""
        let customApp = FullscreenCompatibility.customApps.contains(bundleID ?? "")
        return subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole || subrole.isEmpty || (customApp && subrole == "AXUnknown")
    }
    static func customFullscreenStructure(window: AXUIElement, readSubrole: String?, bundleID: String?) -> Bool? {
        guard FullscreenCompatibility.customApps.contains(bundleID ?? "") else { return false }
        return readSubrole.flatMap { $0 == "AXUnknown" ? AX.absent(window, kAXCloseButtonAttribute) : false }
    }
    static func isContentInspectionSuspect(
        subrole: String,
        facts: WindowEligibilityFacts,
        buttonAbsent: (String) -> Bool?,
        hasEmptyChildren: () -> Bool
    ) -> Bool {
        guard subrole == kAXStandardWindowSubrole else { return false }
        // Check cheap standard-button attributes before fetching AXChildren;
        // decorated windows short-circuit without walking the AX child array.
        guard (facts.closeAbsent ?? buttonAbsent(kAXCloseButtonAttribute)) == true,
              (facts.minimizeAbsent ?? buttonAbsent(kAXMinimizeButtonAttribute)) == true,
              (facts.zoomAbsent ?? buttonAbsent(kAXZoomButtonAttribute)) == true else {
            return false
        }
        return hasEmptyChildren()
    }
    static func hasConfirmedClearPositiveStructure(
        minimized: Bool,
        subrole: String,
        facts: WindowEligibilityFacts,
        hasButton: (String) -> Bool,
        hasChildren: () -> Bool
    ) -> Bool {
        if minimized || (!subrole.isEmpty && subrole != kAXStandardWindowSubrole) { return true }
        if facts.closeAbsent.map({ !$0 }) ?? hasButton(kAXCloseButtonAttribute) { return true }
        if facts.minimizeAbsent.map({ !$0 }) ?? hasButton(kAXMinimizeButtonAttribute) { return true }
        if facts.zoomAbsent.map({ !$0 }) ?? hasButton(kAXZoomButtonAttribute) { return true }
        return hasChildren()
    }
    static func resolve(_ f: WindowEligibilityFacts, identity: WindowIdentity) -> WindowEligibilityDecision {
        if let parent = f.parent { return .attached(parent) }
        if f.fullscreen == true || f.main == true || f.modal == true { return .independent }
        guard let layer = f.layer else { return .unresolved }
        if layer <= Int(CGWindowLevelForKey(.normalWindow)) {
            // Newly constructed popup surfaces can temporarily report layer zero
            // before WindowServer commits their real level. Defer only undecorated,
            // nonmodal, non-main newcomers; established documents keep the fast path.
            if f.initialObservation, f.main == false, f.modal == false,
               f.closeAbsent == true, f.minimizeAbsent == true, f.zoomAbsent == true,
               f.resizable == false { return .unresolved }
            return .independent
        }
        // Real always-on-top secondary documents need not be AXMain. Preserve
        // independently operable surfaces instead of a layer-zero-only policy.
        if f.closeAbsent == false || f.minimizeAbsent == false || f.zoomAbsent == false ||
            f.resizable == true { return .independent }
        // Missing/unsupported Boolean attributes are unknown, never false.
        // Movability alone is not authority: borderless popups often expose AXPosition.
        if f.main == false, f.modal == false, f.closeAbsent == true,
           f.minimizeAbsent == true, f.zoomAbsent == true, f.resizable == false {
            return .auxiliary
        }
        return .unresolved
    }
}

extension WindowEligibilityFacts {
    static func read(_ window: AXUIElement, layer: Int?, fullscreen: Bool?, identity: WindowIdentity, initialObservation: Bool = false) -> Self {
        var f = Self(layer: layer,fullscreen: fullscreen,initialObservation:initialObservation)
        // Only an explicit AXWindow parent from this process counts. An AXApplication
        // parent is the normal root, and geometry/title never establish ownership.
        if let parent = AX.element(window,kAXParentAttribute),
           AX.value(parent,kAXRoleAttribute) as? String == kAXWindowRole,
           let parentID = PrivateWindowAPI.shared.id(parent), parentID != identity.windowID {
            var parentPID: pid_t = 0
            if AXUIElementGetPid(parent,&parentPID) == .success, parentPID == identity.pid {
                f.parent = WindowIdentity(pid: identity.pid,launched: identity.launched,windowID: parentID)
            }
        }
        // Normal-level windows keep the existing fast path after the parent check. No AX tree walk.
        guard let layer, layer > Int(CGWindowLevelForKey(.normalWindow)) || initialObservation else { return f }
        f.main = (AX.value(window,kAXMainAttribute) as? NSNumber)?.boolValue
        f.modal = (AX.value(window,kAXModalAttribute) as? NSNumber)?.boolValue
        if f.main == true || f.modal == true || fullscreen == true { return f }
        f.closeAbsent = AX.absent(window,kAXCloseButtonAttribute)
        f.minimizeAbsent = AX.absent(window,kAXMinimizeButtonAttribute)
        f.zoomAbsent = AX.absent(window,kAXZoomButtonAttribute)
        var resizableValue = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(window,kAXSizeAttribute as CFString,&resizableValue) == .success {
            f.resizable = resizableValue.boolValue
        }
        return f
    }
    var diagnostic: [String:Any] {
        ["initialObservation":initialObservation,"main":main as Any? ?? NSNull(),
         "modal":modal as Any? ?? NSNull(),"fullscreen":fullscreen as Any? ?? NSNull(),
         "closeAbsent":closeAbsent as Any? ?? NSNull(),"minimizeAbsent":minimizeAbsent as Any? ?? NSNull(),
         "zoomAbsent":zoomAbsent as Any? ?? NSNull(),
         "resizable":resizable as Any? ?? NSNull(),"parent":parent?.token as Any? ?? NSNull()]
    }
}

// Worker-owned evidence history. A failed query cannot revive a known popup,
// but new positive independent evidence can. Not an app or identity blacklist.
struct WindowEligibilityHistory {
    private var exclusions: [WindowIdentity:WindowEligibilityDecision] = [:]
    private var admitted = Set<WindowIdentity>()
    private var unresolvedSince: [WindowIdentity:TimeInterval] = [:]
    func needsInitialEvidence(_ identity: WindowIdentity) -> Bool { !admitted.contains(identity) }
    func isExcluded(_ identity: WindowIdentity) -> Bool { exclusions[identity] != nil }
    // Bound uncertainty only for new destinations. Existing windows never flicker
    // because of a transient CG/AX failure; persistent unknowns eventually fail open.
    mutating func includes(_ decision: WindowEligibilityDecision, identity: WindowIdentity, now: TimeInterval) -> Bool {
        if decision.excludes { return false }
        if decision == .unresolved && !admitted.contains(identity) {
            let started = unresolvedSince[identity] ?? now
            unresolvedSince[identity] = started
            guard now-started >= 0.4 else { return false }
        }
        unresolvedSince[identity] = nil
        admitted.insert(identity)
        return true
    }
    mutating func resolve(_ decision: WindowEligibilityDecision, identity: WindowIdentity) -> WindowEligibilityDecision {
        if decision == .unresolved { return exclusions[identity] ?? decision }
        exclusions[identity] = decision.excludes ? decision : nil
        if decision.excludes { admitted.remove(identity); unresolvedSince[identity] = nil }
        return decision
    }
    mutating func retain(_ identities: Set<WindowIdentity>) {
        exclusions = exclusions.filter { identities.contains($0.key) }
        admitted.formIntersection(identities)
        unresolvedSince = unresolvedSince.filter { identities.contains($0.key) }
    }
}
