import AppKit
import ApplicationServices

/// Reuse the taskbar's optional Space membership queries. Offscreen/hidden is
/// never itself evidence of another desktop; unknown membership keeps normal launch.
@MainActor enum ShelfLaunchSpacePolicy {
    static func requiresSwitch(to url: URL) -> Bool {
        let target = url.resolvingSymlinksInPath().standardizedFileURL
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == target
        }), let rows = CGWindowListCopyWindowInfo(.optionAll,kCGNullWindowID) as? [[String:Any]] else { return false }
        let active = Set(PrivateWindowAPI.shared.activeSpaces().values)
        guard !active.isEmpty else { return false }
        let windows = rows.compactMap { row -> CGWindowID? in
            guard (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == app.processIdentifier,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation:bounds),
                  isApplicationWindow(frame:frame,layer:(row[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1),
                  let number = row[kCGWindowNumber as String] as? NSNumber else { return nil }
            return number.uint32Value
        }
        guard !windows.isEmpty else { return false }
        let memberships = Dictionary(uniqueKeysWithValues:windows.map { ($0,PrivateWindowAPI.shared.spaces($0) ?? []) })
        let known = memberships.values.filter { !$0.isEmpty }
        if known.count == memberships.count {
            if known.allSatisfy({ active.isDisjoint(with:$0) }) { return true }
            if known.allSatisfy({ !active.isDisjoint(with:$0) }) { return false }
        }
        // A remembered focused window disambiguates apps with windows on several
        // desktops. Bound AX work so a hung target cannot delay click feedback.
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element,0.015)
        let focused = AX.element(element,kAXFocusedWindowAttribute,timeout:0.015).flatMap { PrivateWindowAPI.shared.id($0) }
        return requiresSwitch(active:active,memberships:memberships,preferred:focused)
    }
    // Match taskbar admission: macOS 27 also reports menu-bar backing surfaces
    // at layer zero. Their 29-30pt strips must not count as application windows.
    static func isApplicationWindow(frame: CGRect, layer: Int) -> Bool {
        layer == Int(CGWindowLevelForKey(.normalWindow)) && WindowEligibility.hasMinimumSize(frame.size)
    }
    static func requiresSwitch(active: Set<UInt64>, memberships: [CGWindowID:[UInt64]], preferred: CGWindowID?) -> Bool {
        guard !active.isEmpty, !memberships.isEmpty else { return false }
        if let preferred, let spaces = memberships[preferred], !spaces.isEmpty {
            return active.isDisjoint(with:spaces)
        }
        // Without a focused window, only classify a cross-desktop launch when
        // every candidate has known membership outside all visible desktops.
        return memberships.values.allSatisfy { !$0.isEmpty && active.isDisjoint(with:$0) }
    }
}
