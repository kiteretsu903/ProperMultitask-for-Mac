import AppKit
import Darwin
import TaskbarCore

enum ProcessLaunch {
    static func kernelTime(_ pid: Int32) -> TimeInterval? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&info,size) == size, info.pbi_start_tvsec > 0 else { return nil }
        return Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec)/1_000_000
    }
    static func matches(_ identity: WindowIdentity, app: NSRunningApplication) -> Bool {
        guard !app.isTerminated, app.processIdentifier == identity.pid,
              let kernel = kernelTime(identity.pid) else { return false }
        return kernel == identity.launched
    }
}

struct NativeWindowKey: Hashable {
    var pid: Int32
    var id: UInt32
    init(_ identity: WindowIdentity) { pid = identity.pid; id = identity.windowID }
}

struct WindowServerEvidence {
    var alpha: Double?
    var onScreen: Bool?
}

enum WindowClosureValidation {
    static func confirmedClosed(elements: [WindowIdentity:AXUIElement], present: Set<WindowIdentity>,
                                successfulPIDs: Set<Int32>) -> Set<WindowIdentity> {
        var closed = Set<WindowIdentity>()
        for (id,element) in elements {
            // An unsuccessful enumeration cannot confirm closure. Check before
            // IPC, otherwise one hung app costs another timeout per cached window.
            guard !present.contains(id), successfulPIDs.contains(id.pid) else { continue }
            // Invalid AX is stronger than server-list presence: AppKit may keep
            // an ordered-out backing window after close. Other errors are unknown.
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element,kAXRoleAttribute as CFString,&value) == .invalidUIElement {
                closed.insert(id)
            }
        }
        return closed
    }
}

struct WindowAdmission {
    private var admitted = Set<WindowIdentity>()
    private var deferred: [WindowIdentity:TimeInterval] = [:]
    private(set) var needsFollowup = false
    mutating func beginScan() { needsFollowup = false }
    mutating func includes(_ id: WindowIdentity, evidence: WindowServerEvidence?, minimized: Bool,
                           appHidden: Bool, now: TimeInterval) -> Bool {
        // Off-screen alone never means auxiliary: it includes other Spaces,
        // hidden applications and minimized windows.
        if admitted.contains(id) || minimized || evidence?.alpha.map({ $0 > 0 }) == true {
            admitted.insert(id); deferred[id] = nil; return true
        }
        // Once positively identified as never-visible, merely hiding its app
        // or moving off-screen must not promote the helper to a taskbar item.
        if deferred[id] == nil && (appHidden || evidence?.onScreen == false) {
            admitted.insert(id); return true
        }
        if (evidence?.alpha == 0 && evidence?.onScreen == true) || deferred[id] != nil {
            let since = deferred[id] ?? now
            deferred[id] = since
            // Retry a new window's fade-in promptly, but do not poll permanent
            // invisible helpers forever. The normal scan remains a fallback.
            needsFollowup = needsFollowup || now-since < 1
            return false
        }
        admitted.insert(id); return true // No positive invisibility evidence.
    }
    mutating func invalidate(_ id: WindowIdentity) { admitted.remove(id); deferred[id] = nil }
    mutating func retain(_ identities: Set<WindowIdentity>) {
        admitted.formIntersection(identities)
        deferred = deferred.filter { identities.contains($0.key) }
    }
}

extension WindowScan {
    func normalized() -> WindowScan {
        var result = self
        var candidates: [NativeWindowKey:TrackedWindow] = [:], order: [NativeWindowKey] = []
        var conflicts = Set<NativeWindowKey>()
        for window in windows {
            let key = NativeWindowKey(window.identity)
            if let old = candidates[key] {
                if old.identity != window.identity { conflicts.insert(key); result.successfulPIDs.remove(key.pid) }
            } else { order.append(key) }
            candidates[key] = window
        }
        result.windows = order.filter { !conflicts.contains($0) }.compactMap { candidates[$0] }
        return result
    }
}
