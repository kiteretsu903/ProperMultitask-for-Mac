import AppKit
import ApplicationServices
import TaskbarCore

final class WindowGestureTargeter: @unchecked Sendable {
    final class Target: @unchecked Sendable {
        let window: AXUIElement
        let pid: pid_t
        let windowID: CGWindowID
        let bundleID: String?

        init(window: AXUIElement, pid: pid_t, windowID: CGWindowID, bundleID: String?) {
            self.window = window
            self.pid = pid
            self.windowID = windowID
            self.bundleID = bundleID
        }
    }

    enum Eligibility: Equatable {
        case pending
        case eligible
        case ineligible
    }

    private typealias PointerWindow = (id: CGWindowID, pid: pid_t, bundleID: String?)

    private let lock = NSLock()
    private let lookupQueue = DispatchQueue(label: "app.propermultitask.window-gesture-lookup", qos: .userInteractive)
    private var generation: UInt64 = 0
    private var inSession = false
    private var target: Target?
    private var lookupPending = false
    private var pendingAction: ((Target?) -> Void)?
    private var pendingDeadline: TimeInterval = 0

    var currentEligibility: Eligibility {
        lock.withLock {
            guard inSession else { return .pending }
            if target != nil { return .eligible }
            return lookupPending ? .pending : .ineligible
        }
    }

    func observeFrame(contactCount: Int, allowBundle: @escaping @MainActor (String?) -> Bool) {
        lock.lock()
        if contactCount == 0 {
            if pendingAction == nil { generation &+= 1 }
            inSession = false
            target = nil
            lock.unlock()
            return
        }
        guard contactCount >= 3, !inSession else {
            lock.unlock()
            return
        }
        inSession = true
        generation &+= 1
        pendingAction = nil
        let session = generation
        let cursor = CGEvent(source: nil)?.location
        let deadline = ProcessInfo.processInfo.systemUptime + 0.10
        lookupPending = true
        lock.unlock()

        if Thread.isMainThread {
            MainActor.assumeIsolated { prepareLookup(at: cursor, session: session, deadline: deadline, allowBundle: allowBundle) }
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.prepareLookup(at: cursor, session: session, deadline: deadline, allowBundle: allowBundle)
            }
        }
    }

    private func canLookUp(_ session: UInt64, deadline: TimeInterval) -> Bool {
        lock.withLock {
            let time = ProcessInfo.processInfo.systemUptime
            return generation == session && time <= deadline
                && (inSession || (pendingAction != nil && time <= pendingDeadline))
        }
    }

    @MainActor
    private func prepareLookup(at cursor: CGPoint?, session: UInt64, deadline: TimeInterval, allowBundle: (String?) -> Bool) {
        guard canLookUp(session, deadline: deadline),
              let cursor,
              let owner = Self.frontmostWindow(at: cursor),
              allowBundle(owner.bundleID) else {
            finishLookup(nil, session: session, deadline: deadline)
            return
        }
        lookupQueue.async { [weak self] in
            guard let self else { return }
            let found = self.canLookUp(session, deadline: deadline)
                ? Self.window(at: cursor, owner: owner, deadline: deadline)
                : nil
            self.finishLookup(found, session: session, deadline: deadline)
        }
    }

    private func finishLookup(_ found: Target?, session: UInt64, deadline: TimeInterval) {
        let delivery: (Target?, (Target?) -> Void)? = lock.withLock {
            guard generation == session else { return nil }
            let time = ProcessInfo.processInfo.systemUptime
            let selected = time <= deadline ? found : nil
            target = inSession ? selected : nil
            lookupPending = false
            let action = pendingAction
            pendingAction = nil
            guard let action else { return nil }
            return (time <= pendingDeadline ? selected : nil, action)
        }
        if let (selected, action) = delivery { action(selected) }
    }

    func withPreparedWindow(_ action: @escaping (Target?) -> Void) {
        let immediate: (run: Bool, target: Target?) = lock.withLock {
            guard inSession else { return (true, nil) }
            if let target { return (true, target) }
            if lookupPending {
                pendingAction = action
                pendingDeadline = ProcessInfo.processInfo.systemUptime + 0.040
                return (false, nil)
            }
            return (true, nil)
        }
        if immediate.run { action(immediate.target) }
    }

    func reset() {
        let orphanedAction: ((Target?) -> Void)? = lock.withLock {
            generation &+= 1
            inSession = false
            target = nil
            lookupPending = false
            let action = pendingAction
            pendingAction = nil
            return action
        }
        orphanedAction?(nil)
    }

    @MainActor
    private static func frontmostWindow(at point: CGPoint) -> PointerWindow? {
        let location = CGPoint(x: point.x, y: DisplayState.primaryHeight - point.y)
        let number = NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0)
        guard let id = CGWindowID(exactly: number),
              id != kCGNullWindowID,
              let infoList = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let info = infoList.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id }),
              let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              pid > 0, pid != getpid(),
              let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue, layer == 0,
              let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
              let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
              bounds.contains(point),
              let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated else { return nil }
        return (id, pid, app.bundleIdentifier)
    }

    private static func window(at point: CGPoint, owner: PointerWindow, deadline: TimeInterval) -> Target? {
        func withinDeadline(_ element: AXUIElement) -> Bool {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            return remaining > 0 && AXUIElementSetMessagingTimeout(element, Float(remaining)) == .success
        }

        let app = AXUIElementCreateApplication(owner.pid)
        var hit: AXUIElement?
        guard withinDeadline(app),
              AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
              let hit,
              withinDeadline(hit) else { return nil }

        let window: AXUIElement
        if let resolved = AX.element(hit, kAXWindowAttribute, timeout: Float(max(0.01, deadline - ProcessInfo.processInfo.systemUptime))) {
            window = resolved
        } else {
            window = hit
        }

        guard withinDeadline(window),
              let role = AX.value(window, kAXRoleAttribute) as? String, role == kAXWindowRole,
              withinDeadline(window),
              let subrole = AX.value(window, kAXSubroleAttribute) as? String,
              subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole,
              withinDeadline(window),
              !AX.bool(window, kAXMinimizedAttribute),
              AX.isNativeFullscreen(window) == false,
              withinDeadline(window),
              let resolvedID = PrivateWindowAPI.shared.id(window),
              resolvedID == owner.id,
              ProcessInfo.processInfo.systemUptime <= deadline else { return nil }

        var elementPid: pid_t = 0
        guard AXUIElementGetPid(window, &elementPid) == .success, elementPid == owner.pid else { return nil }
        return Target(window: window, pid: owner.pid, windowID: resolvedID, bundleID: owner.bundleID)
    }
}
