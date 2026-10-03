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
        guard identity.launched > 0, !app.isTerminated, app.processIdentifier == identity.pid,
              let kernel = kernelTime(identity.pid) else { return false }
        // Existing journals use Launch Services timestamps, which need not equal
        // kernel start time. New directly launched apps use the kernel fallback.
        return abs(kernel-identity.launched) < 0.01 ||
            app.launchDate.map { abs($0.timeIntervalSince1970-identity.launched) < 0.01 } == true
    }
}

// Worker-confined. A missing/late Launch Services date never changes a live
// process's identity. Kernel start time distinguishes reused PIDs.
struct ProcessIdentityCache {
    private struct Entry { var kernel: TimeInterval; var identity: TimeInterval }
    private var entries: [Int32:Entry] = [:]
    mutating func resolve(pid: Int32, launchDate: TimeInterval?, kernel: TimeInterval?) -> TimeInterval? {
        guard let kernel, kernel.isFinite, kernel > 0 else { return nil }
        if let old = entries[pid], old.kernel == kernel { return old.identity }
        // On PID reuse, do not trust a potentially stale Launch Services date
        // to recreate the previous identity. The new kernel generation wins.
        let identity = entries[pid] == nil ?
            (launchDate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? kernel) : kernel
        entries[pid] = Entry(kernel: kernel,identity: identity)
        return identity
    }
    mutating func retain(_ pids: Set<Int32>) { entries = entries.filter { pids.contains($0.key) } }
    func matches(_ identity: WindowIdentity, kernel: TimeInterval?) -> Bool? {
        guard let entry = entries[identity.pid] else { return nil }
        guard let kernel else { return false }
        return entry.identity == identity.launched && entry.kernel == kernel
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
                                runningPIDs: Set<Int32>, successfulPIDs: Set<Int32>, requestedPIDs: Set<Int32>?,
                                readRole: (AXUIElement) -> AXError = { element in
                                    var value: CFTypeRef?
                                    return AXUIElementCopyAttributeValue(element,kAXRoleAttribute as CFString,&value)
                                }) -> Set<WindowIdentity> {
        var closed = Set<WindowIdentity>()
        for (id,element) in elements {
            // An unsuccessful enumeration cannot confirm closure. Check before
            // IPC, otherwise one hung app costs another timeout per cached window.
            guard !present.contains(id), runningPIDs.contains(id.pid), successfulPIDs.contains(id.pid),
                  requestedPIDs?.contains(id.pid) ?? true else { continue }
            // Invalid AX is stronger than server-list presence: AppKit may keep
            // an ordered-out backing window after close. Other errors are unknown.
            if readRole(element) == .invalidUIElement { closed.insert(id) }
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
        // hidden applications and minimized/parked windows.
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
            // Provisional zero identities cannot safely identify a process or
            // support actions/recovery. Production discovery now waits for proof.
            guard window.identity.launched.isFinite, window.identity.launched > 0 else {
                result.successfulPIDs.remove(window.identity.pid); continue
            }
            let key = NativeWindowKey(window.identity)
            if let old = candidates[key] {
                if old.identity != window.identity { conflicts.insert(key); result.successfulPIDs.remove(key.pid) }
            } else { order.append(key) }
            candidates[key] = window
        }
        result.windows = order.filter { !conflicts.contains($0) }.compactMap { candidates[$0] }
        // A contradictory result is unknown, never permission to delete a window.
        let included = Set(result.windows.map(\.identity))
        result.excludedCandidates = result.excludedCandidates.filter { id,_ in
            !included.contains(id) && id.launched > 0 && id.launched.isFinite &&
            result.runningPIDs.contains(id.pid) &&
            (result.scannedPIDs?.contains(id.pid) ?? true) &&
            (result.processLaunches[id.pid].map { $0 == id.launched } ?? true)
        }
        return result
    }
}
