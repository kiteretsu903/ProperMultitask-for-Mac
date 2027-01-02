import AppKit
import ApplicationServices
import ScreenCaptureKit
import TaskbarCore

enum WindowControlPermission {
    static var granted: Bool {
        if #available(macOS 27.3, *) { return check(prompt: false) }
        return AXIsProcessTrusted()
    }

    @discardableResult static func check(prompt: Bool) -> Bool {
        var options: [String: Any] = [:]
        if prompt { options[kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String] = true }
        if #available(macOS 27.3, *) {
            options[kAXTrustedCheckOptionTargetBundleIdentifier as String] = kAXTrustedCheckTargetAllApplications
        }
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    static var name: String {
        if #available(macOS 27.3, *) { return L10n.tr("System & App Protection Override") }
        if #available(macOS 27.0, *) { return L10n.tr("Device Control and Data Access") }
        return L10n.tr("Accessibility")
    }
}

enum AX {
    static let messagingTimeout: Float = 0.18
    static let earlyMessagingTimeout: Float = 0.06
    static func valueWithError(_ e: AXUIElement, _ attribute: String) -> (CFTypeRef?, AXError) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(e, attribute as CFString, &value)
        guard error == .success else { return (nil, error) }
        return (value, .success)
    }
    static func value(_ e: AXUIElement, _ attribute: String) -> CFTypeRef? {
        valueWithError(e, attribute).0
    }
    static func element(_ e: AXUIElement, _ attribute: String, timeout: Float = messagingTimeout) -> AXUIElement? {
        guard let v = value(e, attribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeBitCast(v, to: AXUIElement.self)
        // AX timeouts belong to this exact reference; they are not inherited
        // from the app/window that returned a focused window, parent or button.
        AXUIElementSetMessagingTimeout(element,timeout)
        return element
    }
    static func absent(_ e: AXUIElement, _ attr: String) -> Bool? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(e, attr as CFString, &value)
        if error == .attributeUnsupported || error == .noValue { return true }
        return error == .success ? value == nil : nil
    }
    static func bool(_ e: AXUIElement, _ attr: String) -> Bool { (value(e, attr) as? NSNumber)?.boolValue ?? false }
    static func isNativeFullscreen(_ e: AXUIElement) -> Bool? { (value(e, "AXFullScreen") as? NSNumber)?.boolValue }
    static func frameWithError(_ e: AXUIElement) -> (CGRect?, AXError) {
        let (p, pErr) = valueWithError(e, kAXPositionAttribute)
        guard let p else { return (nil, pErr) }
        let (s, sErr) = valueWithError(e, kAXSizeAttribute)
        guard let s else { return (nil, sErr) }
        guard CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return (nil, .failure) }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(p, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeBitCast(s, to: AXValue.self), .cgSize, &size),
              point.x.isFinite, point.y.isFinite,
              size.width.isFinite, size.height.isFinite,
              size.width >= 0, size.height >= 0,
              size.width <= 32768, size.height <= 32768 else { return (nil, .failure) }
        return (CGRect(origin: point, size: size), .success)
    }
    static func frame(_ e: AXUIElement) -> CGRect? {
        frameWithError(e).0
    }
    static func position(_ e: AXUIElement, _ point: CGPoint) -> Bool {
        var p = point
        guard let value = AXValueCreate(.cgPoint, &p) else { return false }
        return AXUIElementSetAttributeValue(e, kAXPositionAttribute as CFString, value) == .success
    }
    static func setFrame(_ e: AXUIElement, _ frame: CGRect) -> Bool {
        guard let current = self.frame(e) else { return false }
        if abs(current.width-frame.width) > 2 || abs(current.height-frame.height) > 2 {
            var s = frame.size
            guard let value = AXValueCreate(.cgSize, &s),
                  AXUIElementSetAttributeValue(e, kAXSizeAttribute as CFString, value) == .success else { return false }
        }
        guard position(e, frame.origin) else { return false }
        if let actual = self.frame(e),
           abs(actual.width-frame.width) > 2 || abs(actual.height-frame.height) > 2 {
            // macOS can constrain the initial resize using the old position.
            // A single post-position size write applies the requested dimensions after moving.
            var size = frame.size
            guard let value = AXValueCreate(.cgSize,&size),
                  AXUIElementSetAttributeValue(e,kAXSizeAttribute as CFString,value) == .success else { return false }
        }
        return true
    }
    static func windows(_ app: AXUIElement) -> [AXUIElement]? {
        guard let values = value(app, kAXWindowsAttribute) as? [AnyObject] else { return nil }
        return values.compactMap {
            guard CFGetTypeID($0) == AXUIElementGetTypeID() else { return nil }
            let element = unsafeBitCast($0,to:AXUIElement.self)
            AXUIElementSetMessagingTimeout(element,messagingTimeout)
            return element
        }
    }
}

struct TrackedWindow: Equatable {
    var identity: WindowIdentity
    var appName: String
    var bundleID: String
    var title: String
    var frame: CGRect
    var spaces: [UInt64]
    var minimized: Bool
    var appHidden: Bool
    var focused: Bool
    var nativeFullscreen: Bool? = nil
    var customFullscreenStructure: Bool? = false
    var standardWindow = false
    var token: String { identity.token }
}
struct WindowScan {
    var windows: [TrackedWindow]
    var successfulPIDs: Set<Int32>
    var runningPIDs: Set<Int32>
    var activeSpaces: [String: UInt64]
    var confirmedClosed: Set<WindowIdentity>
    var serverWindowIDs: Set<UInt32>?
    var fullscreenSurfaces: [FullscreenSurface]?
    var frontPID: Int32?
    var presentingPID: Int32?
    var spaceStates: [String:ActiveSpace] = [:]
    var appIcons: [TaskbarAppIdentity:NSImage] = [:]
    var desktopSpaces: [String:Set<UInt64>]? = nil
    var needsAdmissionFollowup = false
    var processLaunches: [Int32:TimeInterval] = [:]
    var lifecycleOnly = false
    var scannedPIDs: Set<Int32>? = nil // nil is a complete inventory, never an empty local result.
    var excludedCandidates: [WindowIdentity:String] = [:]
    var failedWindowLists: Set<Int32> = []
    var fallbackSurfaces: [Int32:[WindowServerApp]] = [:]
    var pendingAXPIDs: Set<Int32> = []
    var withheldWindowPIDs: Set<Int32> = []
}

struct DisplayState {
    var geometry: DisplayGeometry
    var screen: NSScreen
    var uuid: String
    func spaceValue<Value>(in values: [String:Value], separateSpaces: Bool = NSScreen.screensHaveSeparateSpaces) -> Value? {
        DisplaySpaceLookup.resolve(displayUUID: uuid,mainDisplay: geometry.id == CGMainDisplayID(),
                                   separateSpaces: separateSpaces) { values[$0] }
    }
    static func read() -> [DisplayState] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = number.uint32Value
            guard CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay else { return nil }
            let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? "\(id)"
            return DisplayState(geometry: DisplayGeometry(id: id, frame: CGDisplayBounds(id), scale: screen.backingScaleFactor), screen: screen, uuid: uuid)
        }
    }
    static var primaryHeight: CGFloat { CGDisplayBounds(CGMainDisplayID()).height }
}

/// Main-thread scan publication yields to short visual transitions. The controller
/// keeps scanInFlight set until its completion runs, so only one result is retained
/// in normal operation. Observer reconciliation stays with that result as well.
final class WindowScanPublicationGate {
    @MainActor var shouldDefer: () -> Bool = { false }
    private var pending: [() -> Void] = []
    private var retry: DispatchWorkItem?
    private var stopped = false
    @MainActor private(set) var deferredCount = 0

    @MainActor func submit(_ publication: @escaping () -> Void) {
        guard !stopped else { return }
        if shouldDefer() { deferredCount += 1 }
        pending.append(publication)
        drainIfReady()
    }
    @MainActor func drainIfReady() {
        retry?.cancel(); retry = nil
        guard !stopped, !pending.isEmpty else { return }
        guard !shouldDefer() else {
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.drainIfReady() }
            }
            retry = work
            DispatchQueue.main.asyncAfter(deadline: .now()+0.05,execute: work)
            return
        }
        let ready = pending; pending.removeAll(keepingCapacity:true)
        for publication in ready { publication() }
    }
    @MainActor func stop() {
        stopped = true
        retry?.cancel(); retry = nil
        pending.removeAll()
    }
    deinit { retry?.cancel() }
}

final class WindowService {
    enum CapsuleMinimizeOutcome: Equatable { case notFocused, minimized, failed, cancelled }
    final class ActionPermit: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
        func cancel() { lock.lock(); stopped = true; lock.unlock() }
    }
    private static let appNotifications = [
        kAXWindowCreatedNotification,
        kAXFocusedWindowChangedNotification,
        kAXApplicationHiddenNotification,
        kAXApplicationShownNotification,
    ]
    let scanPublication = WindowScanPublicationGate()
    private let queue = DispatchQueue(label: "app.propermultitask.accessibility", qos: .userInitiated)
    private let maintenanceQueue = DispatchQueue(label: "app.propermultitask.ax-maintenance", qos: .utility)
    private let launchWatchQueue = DispatchQueue(label: "app.propermultitask.launch-watch", qos: .userInitiated)
    private let menuQueue = DispatchQueue(label: "app.propermultitask.menu-probe", qos: .utility)
    private let menuCacheLock = NSLock()
    private var canCreateWindowCache: [TaskbarAppIdentity: (allowed: Bool, expires: TimeInterval)] = [:]
    private var elements: [WindowIdentity: AXUIElement] = [:]
    private var axFilteredWindows = Set<WindowIdentity>()
    private var observers: [Int32: AXObserver] = [:] // Main-thread owned.
    private var observedWindows: [Int32:[UInt32:(element: AXUIElement,lifetime: WindowNotificationLifetime)]] = [:]
    private var admittedWindowIDs: [Int32: Set<UInt32>] = [:] // Main-thread owned.
    private var observerGenerations: [Int32:TimeInterval] = [:]
    private var observerLifetimes: [Int32:WindowNotificationLifetime] = [:]
    private var registrations: [String:(token: UUID,state: NotificationRegistration)] = [:]
    private var pendingRegistrations: [String:UUID] = [:] // Main-thread owned.
    private let notificationTransport = WindowNotificationTransport()
    private(set) var startupTickets: [Int32:UUID] = [:] // Main-thread owned.
    private var startupPollWork: [Int32:DispatchWorkItem] = [:] // Main-thread owned.
    deinit {
        for work in startupPollWork.values { work.cancel() }
    }
    var onInventoryEvent: ((InventoryEvent) -> Void)?
    var onlyPID: Int32?
    private let taskbarIcons = TaskbarIconCache()
    private var admission = WindowAdmission()
    private var eligibilityHistory = WindowEligibilityHistory()
    private let contentAdmission = LockedContentAdmission()
    @MainActor lazy var contentBroker = ContentCaptureBroker()
    @MainActor private var contentRetries: [WindowIdentity:DispatchWorkItem] = [:]
    @MainActor private var contentStopped = false
    private var observerGeneration: UInt64 = 0
    private var validityBusy = false // Main-thread scheduling, one queued probe at most.
    private var validityCursor = 0 // Worker-owned below.
    private var validityBackoff: [WindowIdentity:(failures: Int,until: Double)] = [:]

    private func emit(_ event: InventoryEvent) {
        onInventoryEvent?(event)
    }

    static func pendingAXPIDs(
        surfaces: [FullscreenSurface]?,
        runningPIDs: Set<Int32>,
        knownWindows: Set<NativeWindowKey>
    ) -> Set<Int32> {
        guard let surfaces else { return [] }
        var pending = Set<Int32>()
        for surface in surfaces {
            guard surface.ordinary,
                  runningPIDs.contains(surface.pid),
                  WindowEligibility.hasMinimumSize(surface.frame.size),
                  !knownWindows.contains(NativeWindowKey(.init(pid: surface.pid, launched: 0, windowID: surface.id))) else { continue }
            pending.insert(surface.pid)
        }
        return pending
    }

    static func retainAXFiltered(
        _ existing: Set<WindowIdentity>,
        scanned: Set<WindowIdentity>,
        runningPIDs: Set<Int32>,
        successfulPIDs: Set<Int32>,
        tracked: Set<WindowIdentity>,
        closed: Set<WindowIdentity>,
        launches: [Int32: TimeInterval],
        serverWindowIDs: Set<UInt32>?
    ) -> Set<WindowIdentity> {
        var retained = existing.filter { id in
            runningPIDs.contains(id.pid) &&
                !tracked.contains(id) &&
                !closed.contains(id) &&
                (launches[id.pid].map { $0 == id.launched } ?? true) &&
                (serverWindowIDs?.contains(id.windowID) != false) &&
                !successfulPIDs.contains(id.pid)
        }
        for id in scanned where !tracked.contains(id) && !closed.contains(id) {
            retained.insert(id)
        }
        return retained
    }

    static func launchWatchInterval(elapsed: TimeInterval) -> TimeInterval? {
        if elapsed < 0.4 { return 0.04 }
        if elapsed < 1.2 { return 0.10 }
        if elapsed < 8.0 { return 0.20 }
        return nil
    }

    private static func visibleOrdinaryWindowIDs(for pid: Int32) -> Set<UInt32> {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [NSDictionary] else {
            return []
        }
        var ids = Set<UInt32>()
        for row in rows {
            guard (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  let id = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  ((row[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0) == 0,
                  ((row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  WindowEligibility.hasMinimumSize(frame.size) else { continue }
            ids.insert(id)
        }
        return ids
    }

    func scan(pids requestedPIDs: Set<Int32>?, fallback: WindowServerFallback, _ completion: @escaping (WindowScan) -> Void) {
        let enqueued = ProcessInfo.processInfo.systemUptime
        let filter = onlyPID
        let generation = observerGeneration
        let earlyStartupPIDs = Set(startupTickets.keys.filter { !hasAdmittedWindow($0) })
        let frontAtStart = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let options = NSApp.currentSystemPresentationOptions
        let presenting = !options.intersection([.hideDock, .autoHideDock, .hideMenuBar, .autoHideMenuBar]).isEmpty
        queue.async {
            let scanStarted = ProcessInfo.processInfo.systemUptime
            RefreshDiagnostics.shared.record("ax.scan-start",elapsed: scanStarted-enqueued)
            let apps = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular && $0.processIdentifier != getpid() && (filter == nil || $0.processIdentifier == filter)
            }
            let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            // AXWindows may contain only the active Space during native full screen.
            // The server's all-window list keeps omitted, still-existing windows distinct
            // from closed windows without inventing AX references or dropping inventory.
            // Index the native rows once. Decode admission evidence only for AX candidates.
            let serverRows = CGWindowListCopyWindowInfo(.optionAll,kCGNullWindowID) as? [NSDictionary]
            var windowServerRows: [UInt32:NSDictionary] = [:]
            for row in serverRows ?? [] {
                if let id = (row[kCGWindowNumber] as? NSNumber)?.uint32Value {
                    windowServerRows[id] = row
                }
            }
            let serverIDs = serverRows == nil ? nil : Set(windowServerRows.keys)
            let regularPIDs = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier))
            let surfaces = (CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]]).map { rows in
                rows.compactMap { row -> FullscreenSurface? in
                    guard let id = row[kCGWindowNumber as String] as? NSNumber,
                          let owner = row[kCGWindowOwnerPID as String] as? NSNumber,
                          let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                          let frame = CGRect(dictionaryRepresentation: bounds),
                          (row[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { return nil }
                    return FullscreenSurface(id: id.uint32Value, pid: owner.int32Value, frame: frame,
                        ordinary: owner.int32Value != getpid() && regularPIDs.contains(owner.int32Value) && (row[kCGWindowLayer as String] as? Int ?? 0) == 0)
                }
            }
            let visibleOrdinaryPIDs = Set((surfaces ?? []).compactMap { surface in
                surface.ordinary && WindowEligibility.hasMinimumSize(surface.frame.size) ? surface.pid : nil
            })
            var failedWindowLists = Set<Int32>()
            var successful = Set<Int32>(), withheld = Set<Int32>(), all: [TrackedWindow] = [], observed: [(WindowIdentity, AXUIElement)] = []
            var launches: [Int32:TimeInterval] = [:], seen = Set<WindowIdentity>()
            var excluded: [WindowIdentity:String] = [:]
            var scannedFiltered = Set<WindowIdentity>()
            var eligibilityFollowup = false
            self.admission.beginScan()
            for app in apps {
                let pid = app.processIdentifier
                if let requestedPIDs, !requestedPIDs.contains(pid) { continue }
                guard let launched = ProcessLaunch.kernelTime(pid) else { continue }
                launches[pid] = launched
                let element = AXUIElementCreateApplication(pid)
                let isEarlyLaunch = earlyStartupPIDs.contains(pid) &&
                    !self.elements.keys.contains(where: { $0.pid == pid }) &&
                    !visibleOrdinaryPIDs.contains(pid)
                AXUIElementSetMessagingTimeout(element, isEarlyLaunch ? AX.earlyMessagingTimeout : AX.messagingTimeout)
                guard let windows = AX.windows(element) else {
                    failedWindowLists.insert(pid)
                    continue
                }
                if isEarlyLaunch { AXUIElementSetMessagingTimeout(element, AX.messagingTimeout) }
                successful.insert(pid)
                let focused = AX.element(element, kAXFocusedWindowAttribute).flatMap { PrivateWindowAPI.shared.id($0) }
                for w in windows {
                    let (roleValue, roleError) = AX.valueWithError(w, kAXRoleAttribute)
                    guard let role = roleValue as? String else {
                        successful.remove(pid)
                        if roleError == .cannotComplete || roleError == .apiDisabled { break }
                        continue
                    }
                    // Finder includes AXDesktop (an AXScrollArea) in AXWindows.
                    // Non-window elements have no window ID; skip them before requiring one.
                    guard role == kAXWindowRole else { continue }
                    let (frame, frameError) = AX.frameWithError(w)
                    guard let frame, let id = PrivateWindowAPI.shared.id(w) else {
                        successful.remove(pid)
                        if frameError == .cannotComplete || frameError == .apiDisabled { break }
                        continue
                    }
                    let identity = WindowIdentity(pid: pid, launched: launched, windowID: id)
                    // AX enumeration happens after the bulk CG snapshot. A newly created
                    // popup may not exist in that snapshot; refresh this ID before deciding.
                    let serverRow = windowServerRows[id].flatMap { row in
                        (row[kCGWindowOwnerPID] as? NSNumber)?.int32Value == pid ? row : nil
                    } ?? (CGWindowListCopyWindowInfo(.optionIncludingWindow,id) as? [NSDictionary])?.first {
                        ($0[kCGWindowNumber] as? NSNumber)?.uint32Value == id &&
                        ($0[kCGWindowOwnerPID] as? NSNumber)?.int32Value == pid
                    }
                    let layer = (serverRow?[kCGWindowLayer as String] as? NSNumber)?.intValue
                    guard WindowEligibility.hasMinimumSize(frame.size) else {
                        if let bounds = serverRow?[kCGWindowBounds as String] as? NSDictionary,
                           let serverFrame = CGRect(dictionaryRepresentation: bounds),
                           WindowEligibility.hasMinimumSize(serverFrame.size) {
                            scannedFiltered.insert(identity)
                        }
                        continue
                    }
                    let readSubrole = AX.value(w, kAXSubroleAttribute) as? String
                    let subrole = readSubrole ?? ""
                    guard WindowEligibility.admitsSubrole(readSubrole, bundleID: app.bundleIdentifier) else {
                        scannedFiltered.insert(identity)
                        continue
                    }
                    let customStructure = WindowEligibility.customFullscreenStructure(window: w, readSubrole: readSubrole, bundleID: app.bundleIdentifier)
                    if customStructure == nil { successful.remove(pid) }
                    let native = (AX.value(w, "AXFullScreen") as? NSNumber)?.boolValue
                    let facts = WindowEligibilityFacts.read(w,layer: layer,fullscreen: native,identity: identity,
                        initialObservation:self.eligibilityHistory.needsInitialEvidence(identity))
                    let eligibility = self.eligibilityHistory.resolve(WindowEligibility.resolve(facts,identity: identity),identity: identity)
                    if self.elements[identity] == nil {
                        RefreshDiagnostics.shared.record("window.eligibility-new",fields:[
                            "identity":identity.token,"layer":layer as Any? ?? NSNull(),
                            "facts":facts.diagnostic,"decision":eligibility.reason])
                    }
                    if eligibility.excludes {
                        excluded[identity] = eligibility.reason
                        self.contentAdmission.invalidate(identity)
                        self.admission.invalidate(identity)
                        // Keep observation/recovery identity, but do not publish a task.
                        self.elements[identity] = w
                        observed.append((identity,w))
                        continue
                    }
                    guard self.eligibilityHistory.includes(eligibility,identity:identity,
                        now:ProcessInfo.processInfo.systemUptime) else {
                        withheld.insert(pid)
                        eligibilityFollowup = true
                        self.elements[identity] = w
                        observed.append((identity,w))
                        continue
                    }
                    self.contentAdmission.allow(identity)
                    guard seen.insert(identity).inserted else { continue }
                    self.elements[identity] = w
                    observed.append((identity, w))
                    let minimized = AX.bool(w,kAXMinimizedAttribute)
                    let evidence = serverRow.map {
                        WindowServerEvidence(alpha: ($0[kCGWindowAlpha] as? NSNumber)?.doubleValue,
                                             onScreen: ($0[kCGWindowIsOnscreen] as? NSNumber)?.boolValue)
                    }
                    guard self.admission.includes(identity,evidence: evidence,
                                                  minimized: minimized,appHidden: app.isHidden,
                                                  now: ProcessInfo.processInfo.systemUptime) else {
                        withheld.insert(pid)
                        continue
                    }
                    switch self.contentAdmission.inspection(for: identity) {
                    case .exclude:
                        continue
                    case .confirmedClear:
                        let positiveStructure = WindowEligibility.hasConfirmedClearPositiveStructure(
                            minimized: minimized,
                            subrole: subrole,
                            facts: facts,
                            hasButton: { AX.value(w, $0) != nil },
                            hasChildren: { (AX.value(w, kAXChildrenAttribute) as? [AnyObject])?.isEmpty == false }
                        )
                        guard self.contentAdmission.reconsiderConfirmedClear(identity,positiveStructure: positiveStructure) else { continue }
                    case .include:
                        break
                    case .inspect:
                        // Only undecorated, AX-empty standard windows are candidates.
                        // Failure to read structure is not evidence of a helper.
                        let suspect = WindowEligibility.isContentInspectionSuspect(
                            subrole: subrole,
                            facts: facts,
                            buttonAbsent: { AX.absent(w, $0) },
                            hasEmptyChildren: { (AX.value(w, kAXChildrenAttribute) as? [AnyObject])?.isEmpty == true }
                        )
                        let decision = self.contentAdmission.includes(identity,suspect: suspect,
                            onScreen: evidence?.onScreen,hidden: app.isHidden,
                            minimized: minimized,now: ProcessInfo.processInfo.systemUptime)
                        if let token = decision.request { self.enqueueContentCapture(identity,token: token) }
                        if !decision.include {
                            withheld.insert(pid)
                            continue
                        }
                    }
                    all.append(TrackedWindow(identity: identity, appName: app.localizedName ?? L10n.tr("Application"), bundleID: app.bundleIdentifier ?? "pid:\(pid)",
                                             title: AX.value(w, kAXTitleAttribute) as? String ?? "", frame: frame,
                                             spaces: PrivateWindowAPI.shared.spaces(id) ?? [], minimized: minimized,
                                             appHidden: app.isHidden,
                                             focused: frontPID == pid && focused == id,
                                             nativeFullscreen: native,
                                             customFullscreenStructure: customStructure,
                                             standardWindow: subrole == kAXStandardWindowSubrole))
                }
            }
            let pids = Set(apps.map(\.processIdentifier))
            let present = Set(all.map(\.identity))
            let closed = WindowClosureValidation.confirmedClosed(elements:self.elements,present:present,successfulPIDs:successful)
            // Retain failed apps' references for recovery, remove only terminated processes here.
            self.elements = self.elements.filter { entry in
                pids.contains(entry.key.pid) && !closed.contains(entry.key) &&
                    (launches[entry.key.pid].map { $0 == entry.key.launched } ?? true)
            }
            self.admission.retain(Set(self.elements.keys))
            self.contentAdmission.retain(Set(self.elements.keys))
            self.eligibilityHistory.retain(Set(self.elements.keys))
            let trackedIdentities = Set(self.elements.keys)
            self.validityBackoff = self.validityBackoff.filter { trackedIdentities.contains($0.key) }
            self.axFilteredWindows = Self.retainAXFiltered(
                self.axFilteredWindows,
                scanned: scannedFiltered,
                runningPIDs: pids,
                successfulPIDs: successful,
                tracked: trackedIdentities,
                closed: closed,
                launches: launches,
                serverWindowIDs: serverIDs
            )
            let retainedIdentities = trackedIdentities.subtracting(excluded.keys)
            var knownWindows = Set<NativeWindowKey>()
            for id in trackedIdentities { knownWindows.insert(NativeWindowKey(id)) }
            for (id, _) in observed { knownWindows.insert(NativeWindowKey(id)) }
            for id in excluded.keys { knownWindows.insert(NativeWindowKey(id)) }
            for id in closed { knownWindows.insert(NativeWindowKey(id)) }
            for id in self.axFilteredWindows { knownWindows.insert(NativeWindowKey(id)) }
            let pendingAX = Self.pendingAXPIDs(surfaces: surfaces, runningPIDs: pids, knownWindows: knownWindows)
            if requestedPIDs == nil {
                let appKeys = Set(launches.map { TaskbarAppIdentity(pid: $0.key, launched: $0.value) })
                self.taskbarIcons.retain(appKeys)
                self.menuCacheLock.withLock {
                    let now = ProcessInfo.processInfo.systemUptime
                    self.canCreateWindowCache = self.canCreateWindowCache.filter { appKeys.contains($0.key) && $0.value.expires > now }
                }
            }
            var appIcons: [TaskbarAppIdentity:NSImage] = [:]
            for app in apps {
                let pid = app.processIdentifier
                if let requestedPIDs, !requestedPIDs.contains(pid) { continue }
                guard let launched = launches[pid] else { continue }
                let key = TaskbarAppIdentity(pid: pid, launched: launched)
                appIcons[key] = self.taskbarIcons.image(for: key, preparedFrom: { app.icon })
            }
            var fallbackSurfaces: [Int32:[WindowServerApp]] = [:]
            if let serverRows, !fallback.apps.isEmpty || frontPID.map(failedWindowLists.contains) == true {
                let prior = Set(fallback.apps.values.map(\.identity))
                for app in apps {
                    let pid = app.processIdentifier
                    let discover = pid == frontPID && failedWindowLists.contains(pid)
                    guard discover || prior.contains(where: { $0.pid == pid }),
                          let start = launches[pid] ?? ProcessLaunch.kernelTime(pid) else { continue }
                    fallbackSurfaces[pid] = []
                    guard !app.isHidden, let bundle = app.bundleIdentifier, let name = app.localizedName else { continue }
                    for row in serverRows {
                        guard (row[kCGWindowOwnerPID] as? NSNumber)?.int32Value == pid,
                              let number = (row[kCGWindowNumber] as? NSNumber)?.uint32Value, number != 0 else { continue }
                        let id = WindowIdentity(pid: pid, launched: start, windowID: number)
                        let retaining = prior.contains(id)
                        let onScreen = (row[kCGWindowIsOnscreen] as? NSNumber)?.boolValue == true
                        // Untitled surfaces alone are ambiguous without AX. Never store the title.
                        guard retaining || (discover && onScreen && (row[kCGWindowName] as? String)?.isEmpty == false),
                              !knownWindows.contains(NativeWindowKey(id)),
                              let frame = WindowServerApp.frame(from: row, retaining: retaining) else { continue }
                        fallbackSurfaces[pid]?.append(WindowServerApp(identity:id,bundleID:bundle,name:name,
                            frame: frame, spaces: PrivateWindowAPI.shared.spaces(number) ?? [], onScreen: onScreen, focused: pid == frontPID))
                    }
                }
            }
            let spaceSnapshot = PrivateWindowAPI.shared.activeSpaceSnapshot()
            let spaceStates = spaceSnapshot.states
            let result = WindowScan(windows: all, successfulPIDs: successful, runningPIDs: pids, activeSpaces: spaceStates.mapValues(\.id),confirmedClosed: closed,serverWindowIDs: serverIDs,
                                    fullscreenSurfaces: surfaces, frontPID: frontPID,
                                    presentingPID: presenting && frontPID == frontAtStart ? frontPID : nil,spaceStates: spaceStates,appIcons: appIcons,
                                    desktopSpaces: spaceSnapshot.desktops,needsAdmissionFollowup: self.admission.needsFollowup || eligibilityFollowup,
                                    processLaunches: launches,scannedPIDs: requestedPIDs,excludedCandidates: excluded,
                                    failedWindowLists: failedWindowLists, fallbackSurfaces: fallbackSurfaces,
                                    pendingAXPIDs: pendingAX,withheldWindowPIDs: withheld)
            DispatchQueue.main.async {
                self.scanPublication.submit {
                    RefreshDiagnostics.shared.record("ax.scan-finished",fields: ["apps":apps.count,"windows":all.count,
                        "scope":requestedPIDs == nil ? "full" : "applications","requestedPIDs":requestedPIDs.map(Array.init) ?? []],
                        elapsed: ProcessInfo.processInfo.systemUptime-scanStarted)
                    if self.observerGeneration == generation {
                        self.updateObservers(apps.map(\.processIdentifier), windows: observed, admitted: present, excluded: Set(excluded.keys))
                        for id in closed { self.removeWindowObserver(pid: id.pid,id: id.windowID) }
                        self.contentBroker.retain(retainedIdentities.union([fallback.capturing].compactMap { $0 }))
                        for id in Array(self.contentRetries.keys) where !retainedIdentities.contains(id) {
                            self.contentRetries.removeValue(forKey: id)?.cancel()
                        }
                    }
                    var current = result
                    if !current.fallbackSurfaces.isEmpty, let pid = current.frontPID,
                       pid != NSWorkspace.shared.frontmostApplication?.processIdentifier {
                        current.fallbackSurfaces[pid]?.removeAll { $0.identity != fallback.apps[$0.bundleID]?.identity }
                    }
                    completion(current)
                }
            }
        }
    }

    /// Freshly verify off-main-actor that each candidate PID still matches its
    /// launch generation and has zero open, minimized, hidden, or pending ordinary windows
    /// in both WindowServer and Accessibility before dispatching bulk quits.
    func confirmWindowlessPIDs(
        _ targets: [(pid: Int32, processStartTime: TimeInterval)],
        completion: @escaping @Sendable (Set<Int32>) -> Void
    ) {
        guard !targets.isEmpty, WindowControlPermission.granted else {
            DispatchQueue.main.async { completion([]) }
            return
        }
        queue.async {
            func queryOrdinaryWindowServerState() -> (rows: [UInt32: [String: Any]], ordinaryPIDs: Set<Int32>)? {
                guard let serverRows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
                    return nil
                }
                var rowsByID: [UInt32: [String: Any]] = [:]
                var ordinaryPIDs = Set<Int32>()
                for row in serverRows {
                    guard let id = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                          let owner = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { continue }
                    rowsByID[id] = row
                    guard (row[kCGWindowLayer as String] as? Int ?? 0) == 0,
                          (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                          let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                          let frame = CGRect(dictionaryRepresentation: bounds),
                          WindowEligibility.hasMinimumSize(frame.size) else { continue }
                    ordinaryPIDs.insert(owner)
                }
                return (rowsByID, ordinaryPIDs)
            }

            guard let initialServer = queryOrdinaryWindowServerState() else {
                DispatchQueue.main.async { completion([]) }
                return
            }

            var confirmedTargets: [(pid: Int32, expectedLaunch: TimeInterval)] = []
            for (pid, expectedLaunch) in targets {
                guard pid > 0,
                      !initialServer.ordinaryPIDs.contains(pid),
                      ProcessLaunch.kernelTime(pid) == expectedLaunch,
                      let app = NSRunningApplication(processIdentifier: pid),
                      !app.isTerminated,
                      app.activationPolicy == .regular,
                      !RunningAppsGrouping.isFinderBundleID(app.bundleIdentifier ?? "") else {
                    continue
                }
                let element = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(element, AX.messagingTimeout)
                guard let axWindows = AX.windows(element) else { continue }
                var hasLiveOrUnresolvedWindow = false
                for w in axWindows {
                    let (roleValue, _) = AX.valueWithError(w, kAXRoleAttribute)
                    guard let role = roleValue as? String else {
                        hasLiveOrUnresolvedWindow = true
                        break
                    }
                    guard role == kAXWindowRole else { continue }
                    let (frame, _) = AX.frameWithError(w)
                    guard let frame, let id = PrivateWindowAPI.shared.id(w) else {
                        hasLiveOrUnresolvedWindow = true
                        break
                    }
                    guard WindowEligibility.hasMinimumSize(frame.size) else { continue }
                    let readSubrole = AX.value(w, kAXSubroleAttribute) as? String
                    guard WindowEligibility.admitsSubrole(readSubrole, bundleID: app.bundleIdentifier) else { continue }
                    let serverRow = initialServer.rows[id] ??
                        (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first {
                            ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id &&
                            ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid
                        }
                    let layer = (serverRow?[kCGWindowLayer as String] as? NSNumber)?.intValue
                    let native = (AX.value(w, "AXFullScreen") as? NSNumber)?.boolValue
                    let identity = WindowIdentity(pid: pid, launched: expectedLaunch, windowID: id)
                    let facts = WindowEligibilityFacts.read(w, layer: layer, fullscreen: native, identity: identity, initialObservation: true)
                    let eligibility = WindowEligibility.resolve(facts, identity: identity)
                    if eligibility.excludes { continue }
                    hasLiveOrUnresolvedWindow = true
                    break
                }
                if !hasLiveOrUnresolvedWindow && ProcessLaunch.kernelTime(pid) == expectedLaunch {
                    confirmedTargets.append((pid, expectedLaunch))
                }
            }

            guard !confirmedTargets.isEmpty,
                  let finalServer = queryOrdinaryWindowServerState() else {
                DispatchQueue.main.async { completion([]) }
                return
            }

            var confirmed = Set<Int32>()
            for (pid, expectedLaunch) in confirmedTargets {
                if !finalServer.ordinaryPIDs.contains(pid),
                   ProcessLaunch.kernelTime(pid) == expectedLaunch {
                    confirmed.insert(pid)
                }
            }
            DispatchQueue.main.async { completion(confirmed) }
        }
    }

    @MainActor func checkValidity(_ ids: [WindowIdentity]) {
        guard !validityBusy, !ids.isEmpty else { return }
        validityBusy = true
        let enqueued = ProcessInfo.processInfo.systemUptime
        queue.async {
            let started = ProcessInfo.processInfo.systemUptime
            let candidates = ids.filter { self.elements[$0] != nil }.sorted {
                $0.pid == $1.pid ? $0.windowID < $1.windowID : $0.pid < $1.pid
            }
            var checked = 0, visited = 0, invalid = Set<WindowIdentity>()
            while visited < candidates.count && checked < 8 {
                if ProcessInfo.processInfo.systemUptime-started >= 0.012 { break }
                let id = candidates[self.validityCursor % candidates.count]
                self.validityCursor = (self.validityCursor+1) % candidates.count; visited += 1
                if let retry = self.validityBackoff[id], retry.until > started { continue }
                let element = self.elements[id]!
                // The serial worker owns this reference. Restore its normal
                // timeout before allowing any scan or user action to run.
                AXUIElementSetMessagingTimeout(element,0.025)
                var value: CFTypeRef?
                let error = AXUIElementCopyAttributeValue(element,kAXRoleAttribute as CFString,&value)
                AXUIElementSetMessagingTimeout(element,0.18)
                checked += 1
                if error == .invalidUIElement {
                    invalid.insert(id); self.validityBackoff[id] = nil
                } else if error == .success { self.validityBackoff[id] = nil }
                else {
                    let failures = min(4,(self.validityBackoff[id]?.failures ?? 0)+1)
                    self.validityBackoff[id] = (failures,started + min(4,pow(2,Double(failures-1))*0.5))
                    RefreshDiagnostics.shared.record("validity.unknown",fields: ["pid":id.pid,"error":error.rawValue])
                }
            }
            RefreshDiagnostics.shared.record("validity.batch",fields: ["checked":checked,"invalid":invalid.count,
                "queueWait":started-enqueued],elapsed: ProcessInfo.processInfo.systemUptime-started)
            DispatchQueue.main.async {
                self.validityBusy = false
                // A fresh application enumeration must confirm the missing
                // identity; an invalid cached AX representation alone is not removal.
                for id in invalid { self.emit(.init(.validation,window: id)) }
            }
        }
    }

    // Capture asynchronously: unrelated windows and ordinary new windows can
    // publish immediately. At most two system captures run concurrently.
    private func enqueueContentCapture(_ id: WindowIdentity, token: UUID) {
        DispatchQueue.main.async { self.startContentCapture(id,token: token) }
    }
    @MainActor private func startContentCapture(_ id: WindowIdentity, token: UUID) {
        guard !contentStopped, contentAdmission.isCurrent(id,token: token) else { return }
        contentRetries.removeValue(forKey: id)?.cancel()
        RefreshDiagnostics.shared.record("content.enqueued",fields: ["pid":id.pid,"window":id.windowID,"request":token.uuidString,
            "queued":contentBroker.waitingCount,"active":contentBroker.activeCount])
        contentBroker.enqueue(id,token: token) { [weak self] evidence in
            guard let self, self.contentAdmission.complete(id,token: token,evidence: evidence,now: ProcessInfo.processInfo.systemUptime) else { return }
            if self.contentAdmission.inspection(for: id) != .inspect { self.emit(.init(.content,window: id)) }
            else { self.scheduleContentRetry(id) }
        }
    }
    @MainActor private func scheduleContentRetry(_ id: WindowIdentity) {
        contentRetries.removeValue(forKey: id)?.cancel()
        guard let next = contentAdmission.retryAt(id) else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.retryContent(id) }
        }
        contentRetries[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now()+max(0,next-ProcessInfo.processInfo.systemUptime),execute: work)
    }
    @MainActor private func retryContent(_ id: WindowIdentity) {
        contentRetries[id] = nil
        guard !contentStopped, contentAdmission.inspection(for: id) == .inspect, let app = NSRunningApplication(processIdentifier: id.pid),
              ProcessLaunch.matches(id,app: app), !app.isHidden else { return }
        let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow,id.windowID) as? [[String:Any]] ?? []
        guard let row = rows.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id.windowID &&
            ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == id.pid }),
            (row[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue == true else { return }
        RefreshDiagnostics.shared.record("content.retry",fields: ["pid":id.pid,"window":id.windowID])
        let decision = contentAdmission.includes(id,suspect: true,onScreen: true,hidden: false,minimized: false,now: ProcessInfo.processInfo.systemUptime)
        if let token = decision.request { startContentCapture(id,token: token) }
        else if !decision.include { scheduleContentRetry(id) }
    }
    @MainActor func stopContentChecks() {
        contentStopped = true
        for work in contentRetries.values { work.cancel() }
        contentRetries.removeAll(); contentAdmission.retain([]); contentBroker.retain([])
    }
    @MainActor func resumeContentChecks() {
        for work in contentRetries.values { work.cancel() }
        contentRetries.removeAll()
        contentAdmission.retain([])
        contentBroker.retain([])
        contentStopped = false
    }

    private func hasAdmittedWindow(_ pid: Int32) -> Bool {
        admittedWindowIDs[pid]?.isEmpty == false
    }

    private func removeAdmittedWindow(pid: Int32, id: UInt32) {
        guard var ids = admittedWindowIDs[pid] else { return }
        ids.remove(id)
        admittedWindowIDs[pid] = ids.isEmpty ? nil : ids
    }

    private func cancelStartupWatch(_ pid: Int32) {
        startupTickets[pid] = nil
        startupPollWork.removeValue(forKey: pid)?.cancel()
    }

    private func ensureApplicationObserver(_ pid: Int32) {
        if let existing = observerGenerations[pid], let current = ProcessLaunch.kernelTime(pid), existing != current {
            forgetObserver(pid)
        }
        if observers[pid] == nil {
            guard let kernel = ProcessLaunch.kernelTime(pid) else { return }
            var observer: AXObserver?
            let creation = AXObserverCreate(pid, { observer, _, notification, ref in
                guard let ref else { return }
                let service = Unmanaged<WindowService>.fromOpaque(ref).takeUnretainedValue()
                guard let pid = service.observers.first(where: { CFEqual($0.value, observer) })?.key else { return }
                guard service.observerGenerations[pid] == ProcessLaunch.kernelTime(pid) else { return }
                let kind: InventoryEvent.Kind
                switch notification as String {
                case kAXWindowCreatedNotification: kind = .created
                case kAXUIElementDestroyedNotification: kind = .destroyed
                case kAXMovedNotification, kAXResizedNotification, kAXTitleChangedNotification: kind = .metadata
                default: kind = .state
                }
                service.emit(.init(kind, pid: pid))
            }, &observer)
            RefreshDiagnostics.shared.record("observer.creation", fields: ["pid": pid, "error": creation.rawValue])
            if creation == .success, let observer {
                observers[pid] = observer
                observerGenerations[pid] = kernel
                observerLifetimes[pid] = WindowNotificationLifetime()
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            }
        }
        guard let observer = observers[pid], let lifetime = observerLifetimes[pid], !lifetime.isCancelled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let token = lifetime.token
        let due = Self.appNotifications.filter { name in
            let key = "\(pid):0:\(name)"
            let slot = registrations[key].flatMap { $0.token == token ? $0 : nil } ?? (token, NotificationRegistration())
            return pendingRegistrations[key] != token && slot.1.shouldAttempt(now: now)
        }
        guard !due.isEmpty else { return }
        // Dedicated AXUIElement handle for app-level notification registration so
        // its short messaging timeout never mutates scan handles.
        let element = AXUIElementCreateApplication(pid)
        for name in due {
            registerNotification(observer, element: element, pid: pid, id: 0, lifetime: lifetime, name: name,
                                 messagingTimeout: AX.earlyMessagingTimeout)
        }
    }

    func updateObservers(
        _ pids: [Int32],
        windows: [(WindowIdentity, AXUIElement)],
        admitted: Set<WindowIdentity>,
        excluded: Set<WindowIdentity>
    ) {
        let pidSet = Set(pids)
        for pid in Array(observers.keys) where !pidSet.contains(pid) {
            // An in-flight scan started just before app launch must not retire the
            // newly registered launch observer and watcher.
            if startupTickets[pid] != nil, (onlyPID == nil || onlyPID == pid),
               NSRunningApplication(processIdentifier: pid)?.isTerminated == false {
                continue
            }
            forgetObserver(pid)
        }
        for pid in Array(admittedWindowIDs.keys) where !pidSet.contains(pid) {
            admittedWindowIDs[pid] = nil
        }
        for pid in pids {
            ensureApplicationObserver(pid)
        }
        for (identity, e) in windows {
            let pid = identity.pid, id = identity.windowID
            // The inventory worker already read this ID. Publishing observer
            // state must not query a foreign AX element again on the main thread.
            guard let observer = observers[pid] else { continue }
            if let previous = observedWindows[pid]?[id], !CFEqual(previous.element, e) {
                removeWindowObserver(pid: pid, id: id)
            }
            if observedWindows[pid]?[id] == nil { observedWindows[pid, default: [:]][id] = (e, WindowNotificationLifetime()) }
            let lifetime = observedWindows[pid]![id]!.lifetime
            for name in [kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
                         kAXMovedNotification, kAXResizedNotification, kAXTitleChangedNotification] {
                registerNotification(observer, element: e, pid: pid, id: id, lifetime: lifetime, name: name)
            }
        }
        for id in excluded {
            removeAdmittedWindow(pid: id.pid, id: id.windowID)
        }
        for id in admitted {
            admittedWindowIDs[id.pid, default: []].insert(id.windowID)
        }
        for pid in Array(startupTickets.keys) where hasAdmittedWindow(pid) {
            cancelStartupWatch(pid)
        }
    }

    func wakeApplicationObservers(_ pid: Int32) {
        guard pid != getpid(), NSRunningApplication(processIdentifier: pid)?.isTerminated == false else { return }
        let now = ProcessInfo.processInfo.systemUptime
        for name in Self.appNotifications {
            let key = "\(pid):0:\(name)"
            if var slot = registrations[key] {
                slot.state.resetBackoff(now: now)
                registrations[key] = slot
            }
        }
        ensureApplicationObserver(pid)
    }

    private func registerNotification(_ observer: AXObserver, element: AXUIElement, pid: Int32, id: UInt32,
                                      lifetime: WindowNotificationLifetime, name: String,
                                      messagingTimeout: Float? = nil) {
        guard !lifetime.isCancelled else { return }
        let token = lifetime.token
        let key = "\(pid):\(id):\(name)", now = ProcessInfo.processInfo.systemUptime
        let slot = registrations[key].flatMap { $0.token == token ? $0 : nil } ?? (token, NotificationRegistration())
        guard pendingRegistrations[key] != token, slot.1.shouldAttempt(now: now) else { return }
        registrations[key] = slot; pendingRegistrations[key] = token
        notificationTransport.register(observer, element: element, name: name,
                                       context: Unmanaged.passUnretained(self).toOpaque(),
                                       lifetime: lifetime, messagingTimeout: messagingTimeout) { [weak self] error in
            guard let self, self.pendingRegistrations[key] == token else { return }
            var current = self.registrations[key]!
            self.pendingRegistrations[key] = nil
            let finished = ProcessInfo.processInfo.systemUptime
            let outcome: NotificationRegistration.Outcome = error == .success || error == .notificationAlreadyRegistered ? .registered :
                (error == .notificationUnsupported ? .unsupported : .transientFailure)
            current.state.completed(outcome, now: finished); self.registrations[key] = current
            RefreshDiagnostics.shared.record("observer.registration", fields: ["pid": pid, "window": id, "notification": name,
                "error": error.rawValue, "attempt": current.state.attempts, "retryAt": current.state.nextAttempt ?? -1], elapsed: finished - now)
            if current.state.fastRetry, let next = current.state.nextAttempt {
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0, next - finished)) { [weak self] in
                    guard let self, self.registrations[key]?.token == token else { return }
                    self.registerNotification(observer, element: element, pid: pid, id: id, lifetime: lifetime, name: name,
                                              messagingTimeout: messagingTimeout)
                }
            }
        }
    }

    func observeApplicationEarly(_ pid: Int32) {
        guard pid != getpid(), NSRunningApplication(processIdentifier: pid)?.isTerminated == false else { return }
        cancelStartupWatch(pid)
        let ticket = UUID()
        let kernel = ProcessLaunch.kernelTime(pid)
        let startedAt = ProcessInfo.processInfo.systemUptime
        ensureApplicationObserver(pid)
        guard !hasAdmittedWindow(pid) else { return }
        startupTickets[pid] = ticket
        scheduleLaunchWatchPoll(pid: pid, ticket: ticket, kernel: kernel, startedAt: startedAt,
                                seenVisibleIDs: [], lastTriggerAt: -.infinity)
    }

    private func scheduleLaunchWatchPoll(pid: Int32, ticket: UUID, kernel: TimeInterval?,
                                         startedAt: TimeInterval, seenVisibleIDs: Set<UInt32>,
                                         lastTriggerAt: TimeInterval) {
        let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
        guard let interval = Self.launchWatchInterval(elapsed: elapsed) else {
            if startupTickets[pid] == ticket {
                let stillWaiting = !hasAdmittedWindow(pid) &&
                    NSRunningApplication(processIdentifier: pid)?.isTerminated == false &&
                    (kernel == nil || kernel == ProcessLaunch.kernelTime(pid))
                cancelStartupWatch(pid)
                if stillWaiting {
                    ensureApplicationObserver(pid)
                    emit(.init(.launch, pid: pid))
                }
            }
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard self != nil else { return }
            let visibleIDs = Self.visibleOrdinaryWindowIDs(for: pid)
            DispatchQueue.main.async {
                guard let self, self.startupTickets[pid] == ticket else { return }
                let stillWaiting = !self.hasAdmittedWindow(pid) &&
                    NSRunningApplication(processIdentifier: pid)?.isTerminated == false &&
                    (kernel == nil || kernel == ProcessLaunch.kernelTime(pid))
                guard stillWaiting else {
                    self.cancelStartupWatch(pid)
                    return
                }
                let now = ProcessInfo.processInfo.systemUptime
                RefreshDiagnostics.shared.record("launch.surface-check", fields: ["pid": pid, "visible": visibleIDs.count])
                var nextSeen = seenVisibleIDs
                var nextTrigger = lastTriggerAt
                // Fold the no-surface fallbacks into the same watch. A new surface
                // always takes priority, even immediately after an AX-only probe.
                let newSurface = !visibleIDs.isSubset(of: seenVisibleIDs)
                let fallbackDue = [0.15, 0.5, 1.5].contains { lastTriggerAt < startedAt + $0 && now >= startedAt + $0 }
                if newSurface || (!visibleIDs.isEmpty && now - lastTriggerAt >= 0.4) ||
                    (visibleIDs.isEmpty && fallbackDue) {
                    nextSeen.formUnion(visibleIDs)
                    nextTrigger = now
                    if visibleIDs.isEmpty { self.ensureApplicationObserver(pid) }
                    else { self.wakeApplicationObservers(pid) }
                    self.emit(.init(.launch, pid: pid))
                }
                self.scheduleLaunchWatchPoll(pid: pid, ticket: ticket, kernel: kernel, startedAt: startedAt,
                                             seenVisibleIDs: nextSeen, lastTriggerAt: nextTrigger)
            }
        }
        startupPollWork[pid] = work
        launchWatchQueue.asyncAfter(deadline: .now() + interval, execute: work)
    }

    func forgetObserver(_ pid: Int32) {
        cancelStartupWatch(pid)
        if let observer = observers.removeValue(forKey: pid) { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
        observerLifetimes.removeValue(forKey: pid)?.cancel()
        if let windows = observedWindows[pid] {
            for window in windows.values { window.lifetime.cancel() }
        }
        observedWindows[pid] = nil; admittedWindowIDs[pid] = nil; observerGenerations[pid] = nil
        registrations = registrations.filter { !$0.key.hasPrefix("\(pid):") }
        pendingRegistrations = pendingRegistrations.filter { !$0.key.hasPrefix("\(pid):") }
    }
    private func removeWindowObserver(pid: Int32, id: UInt32) {
        if let observer = observers[pid], let previous = observedWindows[pid]?[id] {
            previous.lifetime.cancel()
            for name in [kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification, kAXMovedNotification, kAXResizedNotification, kAXTitleChangedNotification] {
                notificationTransport.unregister(observer, element: previous.element, name: name)
            }
        }
        observedWindows[pid]?[id] = nil
        removeAdmittedWindow(pid: pid, id: id)
        registrations = registrations.filter { !$0.key.hasPrefix("\(pid):\(id):") }
        pendingRegistrations = pendingRegistrations.filter { !$0.key.hasPrefix("\(pid):\(id):") }
    }
    func resetObservers() {
        observerGeneration &+= 1
        for pid in Array(Set(observers.keys).union(startupTickets.keys).union(admittedWindowIDs.keys)) { forgetObserver(pid) }
    }

    private func matchesProcess(_ identity: WindowIdentity) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: identity.pid) else { return false }
        return ProcessLaunch.matches(identity,app: app)
    }
    func validateProcess(_ identity: WindowIdentity, completion: @escaping (Bool) -> Void) {
        queue.async {
            let valid = self.matchesProcess(identity)
            DispatchQueue.main.async { completion(valid) }
        }
    }
    func isFocused(_ identity: WindowIdentity, completion: @escaping (Bool) -> Void) {
        queue.async {
            guard let window = self.resolve(identity), !AX.bool(window,kAXMinimizedAttribute) else {
                DispatchQueue.main.async { completion(false) }; return
            }
            let app = AXUIElementCreateApplication(identity.pid)
            AXUIElementSetMessagingTimeout(app,0.18)
            let focused = AX.element(app,kAXFocusedWindowAttribute)
                .flatMap { PrivateWindowAPI.shared.id($0) } == identity.windowID
            DispatchQueue.main.async { completion(focused) }
        }
    }
    private func resolve(_ identity: WindowIdentity) -> AXUIElement? {
        guard matchesProcess(identity) else { return nil }
        if let e = elements[identity], AX.frame(e) != nil { return e }
        let e = AXUIElementCreateApplication(identity.pid)
        AXUIElementSetMessagingTimeout(e, 0.3)
        return AX.windows(e)?.first { PrivateWindowAPI.shared.id($0) == identity.windowID }
    }
    func frame(_ identity: WindowIdentity, completion: @escaping (CGRect?) -> Void) {
        queue.async {
            let frame = self.resolve(identity).flatMap(AX.frame)
            DispatchQueue.main.async { completion(frame) }
        }
    }
    /// Revalidate on the AX queue immediately before touching a foreign window.
    /// nil means stale/ineligible; false means the app refused or constrained it.
    func clearWorkArea(_ identity: WindowIdentity, expected: CGRect, target: CGRect,
                       displayUUID: String, mainDisplay: Bool, activeSpace: UInt64,
                       permit: WorkAreaPermit, completion: @escaping (Bool?) -> Void) {
        queue.async {
            var result: Bool?
            defer { let outcome = result; DispatchQueue.main.async { completion(outcome) } }
            guard !permit.cancelled, let e = self.resolve(identity),
                  let app = NSRunningApplication(processIdentifier: identity.pid), !app.isHidden,
                  AX.value(e,kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                  (AX.value(e,"AXFullScreen") as? NSNumber)?.boolValue == false,
                  !AX.bool(e,kAXMinimizedAttribute), let current = AX.frame(e),
                  Geometry.approximatelyEqual(current,expected,tolerance: 1),
                  PrivateWindowAPI.shared.spaces(identity.windowID)?.contains(activeSpace) == true else { return }
            let spaces = PrivateWindowAPI.shared.activeSpaces()
            guard DisplaySpaceLookup.resolve(displayUUID: displayUUID,mainDisplay: mainDisplay,
                valueForKey: { spaces[$0] }) == activeSpace else { return }
            var positionSettable = DarwinBoolean(false), sizeSettable = DarwinBoolean(false)
            let resize = abs(target.height-current.height) > 1
            guard AXUIElementIsAttributeSettable(e,kAXPositionAttribute as CFString,&positionSettable) == .success,
                  positionSettable.boolValue else { result = false; return }
            if resize {
                guard AXUIElementIsAttributeSettable(e,kAXSizeAttribute as CFString,&sizeSettable) == .success,
                      sizeSettable.boolValue else { result = false; return }
            }
            guard !permit.cancelled,
                  !CGEventSource.buttonState(.combinedSessionState,button: .left),
                  !CGEventSource.buttonState(.combinedSessionState,button: .right) else { return }
            let ok = resize ? AX.setFrame(e,target) : AX.position(e,target.origin)
            result = ok && AX.frame(e).map { Geometry.approximatelyEqual($0,target,tolerance: 2) } == true
        }
    }
    func minimizeIfFocused(_ id: WindowIdentity, permit: ActionPermit, completion: @escaping (CapsuleMinimizeOutcome) -> Void) {
        queue.async {
            guard !permit.isCancelled else {
                DispatchQueue.main.async { completion(.cancelled) }; return
            }
            guard !self.eligibilityHistory.isExcluded(id) else {
                DispatchQueue.main.async { completion(.failed) }; return
            }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == id.pid,
                  let el = self.resolve(id), !AX.bool(el, kAXMinimizedAttribute) else {
                DispatchQueue.main.async { completion(.notFocused) }; return
            }
            let app = AXUIElementCreateApplication(id.pid)
            AXUIElementSetMessagingTimeout(app, AX.messagingTimeout)
            let focused = AX.element(app, kAXFocusedWindowAttribute)
                .flatMap { PrivateWindowAPI.shared.id($0) } == id.windowID
            guard !permit.isCancelled else {
                DispatchQueue.main.async { completion(.cancelled) }; return
            }
            guard focused, NSWorkspace.shared.frontmostApplication?.processIdentifier == id.pid else {
                DispatchQueue.main.async { completion(.notFocused) }; return
            }
            let accepted = AXUIElementSetAttributeValue(el, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
            guard accepted else {
                DispatchQueue.main.async { completion(.failed) }; return
            }
            self.confirmMinimized(el, identity: id, attempts: 10) { confirmed in
                completion(confirmed ? .minimized : .failed)
            }
        }
    }

    func closeAllFinderWindows(_ identity: WindowIdentity) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let app = NSRunningApplication(processIdentifier: identity.pid),
                      ProcessLaunch.matches(identity, app: app),
                      RunningAppsGrouping.isFinderBundleID(app.bundleIdentifier ?? "") else {
                    continuation.resume(returning: false)
                    return
                }
                let finder = AXUIElementCreateApplication(identity.pid)
                AXUIElementSetMessagingTimeout(finder, AX.messagingTimeout)
                let current = AX.windows(finder)
                var windows = Set(current ?? [])
                // Native full screen can omit other Spaces from AXWindows.
                let reported = Set(windows.compactMap { PrivateWindowAPI.shared.id($0) })
                for (id, element) in self.elements where id.pid == identity.pid && id.launched == identity.launched {
                    if !reported.contains(id.windowID), PrivateWindowAPI.shared.id(element) == id.windowID {
                        windows.insert(element)
                    }
                }
                var ok = current != nil, closed = false
                for window in windows {
                    // Finder also exposes its desktop, progress panels and dialogs in AXWindows.
                    let (identifier, error) = AX.valueWithError(window, kAXIdentifierAttribute)
                    if error != .success && error != .attributeUnsupported && error != .noValue { ok = false }
                    guard identifier as? String == "FinderWindow" else { continue }
                    // Minimized FinderWindow elements can have the AXDialog subrole.
                    guard AX.value(window, kAXRoleAttribute) as? String == kAXWindowRole,
                          let button = AX.element(window, kAXCloseButtonAttribute),
                          AX.bool(button, kAXEnabledAttribute),
                          AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
                        ok = false
                        continue
                    }
                    closed = true
                }
                continuation.resume(returning: closed && ok)
            }
        }
    }

    func action(_ identity: WindowIdentity, _ action: String, completion: @escaping (Bool) -> Void = { _ in }) {
        queue.async {
            guard !self.eligibilityHistory.isExcluded(identity), let e = self.resolve(identity), let app = NSRunningApplication(processIdentifier: identity.pid) else {
                DispatchQueue.main.async { completion(false) }; return
            }
            var ok = false
            if action == "minimize" {
                let accepted = AXUIElementSetAttributeValue(e, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
                guard accepted else { DispatchQueue.main.async { completion(false) }; return }
                self.confirmMinimized(e, identity: identity, attempts: 10, completion: completion)
                return
            } else if action == "close" {
                if let button = AX.element(e, kAXCloseButtonAttribute) { ok = AXUIElementPerformAction(button, kAXPressAction as CFString) == .success }
            } else {
                if app.isHidden { app.unhide() }
                if AX.bool(e, kAXMinimizedAttribute) { _ = AXUIElementSetAttributeValue(e, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
                _ = AXUIElementSetAttributeValue(e, kAXMainAttribute as CFString, kCFBooleanTrue)
                app.activate(options: [])
                ok = AXUIElementPerformAction(e, kAXRaiseAction as CFString) == .success
            }
            DispatchQueue.main.async { completion(ok) }
        }
    }

    private func confirmMinimized(_ element: AXUIElement, identity: WindowIdentity, attempts: Int, completion: @escaping (Bool) -> Void) {
        // AX success acknowledges the request; some apps apply it asynchronously
        // or refuse it. Poll the already-resolved element off the main scan queue.
        maintenanceQueue.async {
            self.pollMinimized(element, identity: identity, attempts: attempts, completion: completion)
        }
    }

    private func pollMinimized(_ element: AXUIElement, identity: WindowIdentity, attempts: Int, completion: @escaping (Bool) -> Void) {
        guard matchesProcess(identity) else { DispatchQueue.main.async { completion(false) }; return }
        let (value, error) = AX.valueWithError(element, kAXMinimizedAttribute)
        if (value as? NSNumber)?.boolValue == true {
            DispatchQueue.main.async { completion(true) }; return
        }
        if error == .invalidUIElement {
            DispatchQueue.main.async { completion(false) }; return
        }
        guard attempts > 0 else { DispatchQueue.main.async { completion(false) }; return }
        maintenanceQueue.asyncAfter(deadline: .now() + 0.08) {
            self.pollMinimized(element, identity: identity, attempts: attempts - 1, completion: completion)
        }
    }

    enum NewWindowMenuMatch: Equatable {
        case none, fallback, exact
    }

    static func matchNewWindowMenuItem(title rawTitle: String, cmdChar: String?, cmdModifiers: Int?) -> NewWindowMenuMatch {
        let title = rawTitle.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".… "))
        let exactTitles: Set<String> = ["new window","新建窗口","新建视窗","新增視窗","新規ウインドウ","新規ウィンドウ","새 윈도우","새 창"]
        if exactTitles.contains(title) { return .exact }
        guard cmdChar?.lowercased() == "n", cmdModifiers == 0 else { return .none }
        let plainNewTitles: Set<String> = ["new","新建","新增","新規","새로 만들기"]
        if plainNewTitles.contains(title) { return .fallback }
        let privateTokens = ["private","incognito","inprivate","无痕","無痕","隐私","隱私","プライベート","시크릿","개인정보"]
        if privateTokens.contains(where: { title.contains($0) }) { return .none }
        let hasNew = title.hasPrefix("new ") || ["新建","新增","新規","새"].contains(where: { title.contains($0) })
        let hasWindow = title.hasSuffix(" window") || title.contains(" window ")
            || ["窗口","视窗","視窗","ウインドウ","ウィンドウ","윈도우"].contains(where: { title.contains($0) })
            || title.hasSuffix("창") || title.contains(" 창")
        return (hasNew && hasWindow) ? .fallback : .none
    }

    private func newWindowCommand(_ identity: WindowIdentity, request: WindowCommandRequest? = nil, verifyElement: Bool = true) -> AXUIElement? {
        if verifyElement {
            guard resolve(identity) != nil else { return nil }
        } else {
            guard matchesProcess(identity) else { return nil }
        }
        guard request?.isCancelled != true else { return nil }
        let app = AXUIElementCreateApplication(identity.pid)
        AXUIElementSetMessagingTimeout(app,0.1)
        guard let menu = AX.element(app,kAXMenuBarAttribute) else { return nil }
        var pending = [(menu,0)], visited = 0
        var shortcut: AXUIElement?
        let deadline = ProcessInfo.processInfo.systemUptime+1.5
        while !pending.isEmpty && visited < 400 && ProcessInfo.processInfo.systemUptime < deadline {
            guard request?.isCancelled != true else { return nil }
            let (item,depth) = pending.removeFirst(); visited += 1
            AXUIElementSetMessagingTimeout(item,0.1)
            let children = AX.value(item,kAXChildrenAttribute) as? [AXUIElement] ?? []
            if depth < 4 { pending.append(contentsOf: children.map { ($0,depth+1) }) }
            guard children.isEmpty, AX.bool(item,kAXEnabledAttribute) else { continue }
            let rawTitle = AX.value(item,kAXTitleAttribute) as? String ?? ""
            let cmdChar = AX.value(item,"AXMenuItemCmdChar") as? String
            let cmdModifiers = (AX.value(item,"AXMenuItemCmdModifiers") as? NSNumber)?.intValue
            switch Self.matchNewWindowMenuItem(title: rawTitle, cmdChar: cmdChar, cmdModifiers: cmdModifiers) {
            case .exact:
                return item
            case .fallback:
                if shortcut == nil { shortcut = item }
            case .none:
                break
            }
        }
        return shortcut
    }
    func canCreateWindow(_ identity: WindowIdentity) async -> Bool {
        let appKey = TaskbarAppIdentity(pid: identity.pid, launched: identity.launched)
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = menuCacheLock.withLock({ canCreateWindowCache[appKey] }), cached.expires > now {
            return cached.allowed
        }
        let request = WindowCommandRequest()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                request.setCompletion { continuation.resume(returning:$0) }
                menuQueue.async {
                    guard !request.isCancelled else { return }
                    let allowed = self.newWindowCommand(identity, request: request, verifyElement: false) != nil
                    if !request.isCancelled {
                        let resolvedNow = ProcessInfo.processInfo.systemUptime
                        self.menuCacheLock.withLock {
                            self.canCreateWindowCache[appKey] = (allowed, resolvedNow + 30)
                        }
                    }
                    request.complete(allowed)
                }
            }
        } onCancel: { request.cancel() }
    }
    func createWindow(_ identity: WindowIdentity, completion: @escaping (Bool) -> Void) {
        queue.async {
            guard let command = self.newWindowCommand(identity), let app = NSRunningApplication(processIdentifier: identity.pid) else {
                DispatchQueue.main.async { completion(false) }; return
            }
            if app.isHidden { app.unhide() }
            app.activate(options: [])
            let ok = AXUIElementPerformAction(command,kAXPressAction as CFString) == .success
            DispatchQueue.main.async { completion(ok) }
        }
    }
}

@MainActor final class SnapshotService {
    static let defaultMaximumCacheBytes = 128 * 1024 * 1024
    static let defaultProtectedCacheBytes = 64 * 1024 * 1024
    static let freshnessInterval: TimeInterval = 5
    static let defaultIdleClearDelay: TimeInterval = 30

    private struct Key: Hashable {
        let id: WindowIdentity; let quality: PreviewCaptureQuality; let fullSize: Bool
        let width: Int; let height: Int
        init(id:WindowIdentity,quality:PreviewCaptureQuality,fullSize:Bool,size:CGSize?) {
            self.id = id; self.quality = quality; self.fullSize = fullSize
            if let size, size.width.isFinite, size.height.isFinite,
               size.width > 0, size.height > 0, size.width <= 32768, size.height <= 32768 {
                width = max(1,Int(size.width.rounded()))
                height = max(1,Int(size.height.rounded()))
            } else {
                width = 0
                height = 0
            }
        }
        var size: CGSize? { width == 0 ? nil : CGSize(width:width,height:height) }
    }
    private struct Cached { let image: NSImage; let captured: Date; var accessed: Date; let bytes: Int; let generation: UInt64; let guardApproved: Bool; let focusRevision: UInt64 }
    private var cache: [Key:Cached] = [:]
    private struct Thumbnail {
        let image: NSImage
        let bytes: Int
        var accessed: Date
    }
    // Small first frames live inside the ordinary byte budget, across idle clears.
    private var firstFrames: [WindowIdentity:Thumbnail] = [:]
    private var recentWindows: [WindowIdentity] = []
    private var deferredFrames: Set<WindowIdentity> = []
    private var pendingFrames: [WindowIdentity:ContinuousClock.Instant] = [:]
    private var preparation: Task<Void,Never>?
    private var keepsFirstFrames = false
    private var underPressure = false
    private var switcherFrames: [WindowIdentity] = []
    private var waitingForResize = false

    func configureFirstFrames(enabled: Bool, windows: [TrackedWindow]) {
        guard enabled != keepsFirstFrames else { return }
        keepsFirstFrames = enabled
        if enabled {
            recentWindows = windows.prefix(8).map(\.identity)
            for window in windows {
                if window.minimized || window.appHidden { deferredFrames.insert(window.identity) }
                else if requests[Key(id:window.identity,quality:smallQuality,fullSize:false,size:nil)] == nil {
                    pendingFrames[window.identity] = .now
                }
            }
            prepareFirstFrames()
        } else {
            discardFirstFrames()
            recentWindows.removeAll()
            deferredFrames.removeAll()
        }
    }

    func recoverFirstFrames() {
        guard keepsFirstFrames, !underPressure else { return }
        for id in windowSizes.keys where !deferredFrames.contains(id) && firstFrames[id] == nil &&
            pendingFrames[id] == nil && requests[Key(id:id,quality:.standard,fullSize:false,size:nil)] == nil &&
            requests[Key(id:id,quality:smallQuality,fullSize:false,size:nil)] == nil {
            pendingFrames[id] = .now
        }
        prepareFirstFrames()
    }

    func prioritizeSwitcherFrames(_ ids: [WindowIdentity]) {
        guard keepsFirstFrames, !underPressure else { return }
        switcherFrames = ids.reversed().filter { cachedThumbnail($0) == nil }
        if !switcherFrames.isEmpty {
            if waitingForResize {
                preparation?.cancel()
                preparation = nil
                waitingForResize = false
            }
            prepareFirstFrames()
        }
    }

    func endSwitcherPreparation() {
        switcherFrames.removeAll()
        if let queued = waiting.first(where: { $0.demand == .switcherDelay }) { retire(queued) }
    }

    private func stopPreparation() {
        waitingForResize = false
        preparation?.cancel()
        preparation = nil
        pendingFrames.removeAll()
        endSwitcherPreparation()
        for request in requests.values where request.demand.speculative { retire(request) }
    }

    private func discardFirstFrames() {
        stopPreparation()
        firstFrames.removeAll()
    }

    private func prepareFirstFrames() {
        guard preparation == nil, !underPressure, maximumCacheBytes > 0,
              !pendingFrames.isEmpty || !switcherFrames.isEmpty else { return }
        // One background waiter leaves a capture slot for foreground requests.
        preparation = Task(priority:.utility) { [weak self] in
            while !Task.isCancelled, let self {
                let id: WindowIdentity
                let visible = self.switcherFrames.popLast()
                if let visible {
                    guard self.cachedThumbnail(visible) == nil,
                          self.requests[Key(id:visible,quality:self.smallQuality,fullSize:false,size:nil)] == nil else { continue }
                    id = visible
                } else {
                    // A running capture predates the change. Leave its refresh pending until it finishes.
                    guard let next = self.pendingFrames.lazy.filter({
                        self.requests[Key(id:$0.key,quality:self.smallQuality,fullSize:false,size:nil)] == nil
                    }).min(by:{ $0.value < $1.value }) else { break }
                    if next.value > .now {
                        self.waitingForResize = true
                        do { try await Task.sleep(until:next.value,clock:.continuous) } catch { return }
                        self.waitingForResize = false
                        continue
                    }
                    id = next.key
                }
                self.pendingFrames[id] = nil
                guard self.permitted else { self.pendingFrames.removeAll(); self.endSwitcherPreparation(); break }
                let key = Key(id:id,quality:self.smallQuality,fullSize:false,size:nil)
                if self.firstFrames[id] == nil, let cached = self.cache[key] {
                    self.storeFirstFrame(cached.image,for:id)
                    self.trimCache()
                    await Task.yield()
                } else {
                    _ = await self.capture(id,fresh:true,quality:.standard,demand:visible == nil ? .background : .switcherDelay)
                }
            }
            if !Task.isCancelled { self?.preparation = nil }
        }
    }

    private func rememberFocus(_ id: WindowIdentity) {
        recentWindows.removeAll { $0 == id }
        recentWindows.insert(id,at:0)
        guard recentWindows.count > 8 else { return }
        let old = recentWindows.removeLast()
        if let entry = firstFrames[old], let smaller = compactImage(entry.image,limit:320) {
            firstFrames[old] = Thumbnail(image:smaller,bytes:Self.imageBytes(smaller),accessed:entry.accessed)
        }
    }

    private func compactImage(_ image: NSImage, limit: Int) -> NSImage? {
        guard let cg = image.cgImage(forProposedRect:nil,context:nil,hints:nil) else { return nil }
        let longest = max(cg.width,cg.height)
        guard longest > limit else { return image }
        let w = max(1,cg.width * limit / longest), h = max(1,cg.height * limit / longest)
        guard let context = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cg,in:CGRect(x:0,y:0,width:w,height:h))
        guard let result = context.makeImage() else { return nil }
        return NSImage(cgImage:result,size:image.size)
    }

    private func storeFirstFrame(_ image: NSImage, for id: WindowIdentity) {
        guard let small = compactImage(image,limit:recentWindows.contains(id) ? 480 : 320) else { return }
        firstFrames[id] = Thumbnail(image:small,bytes:Self.imageBytes(small),accessed:now())
    }

    // Latest verified thumbnail per live window under Stage Manager protection.
    // Bounded independently (64 MiB by default) so disabling regular caching or idle eviction preserves it.
    private var protectedPreviews: [WindowIdentity:Thumbnail] = [:]
    var displayedThumbnails: Set<WindowIdentity> = [] { didSet { updateIdleClear() } }
    var preferredThumbnailHeight: CGFloat? = nil {
        didSet {
            guard oldValue != preferredThumbnailHeight else { return }
            cache = cache.filter { $0.key.fullSize }
            reclaimOnRelease = reclaimOnRelease.filter { $0.fullSize }
            let retired = requests.values.filter { !$0.key.fullSize }
            for request in retired {
                requests[request.key] = nil
                finishRetiredRequest(request)
            }
            waiting.removeAll { requests[$0.key] !== $0 }
            updateIdleClear()
        }
    }
    var maximumProtectedBytes: Int { protectionActive ? protectedCacheBytesLimit : 0 }
    var protectedPreviewCount: Int { protectedPreviews.count }
    var protectedPreviewBytes: Int {
        var seen=Set<ObjectIdentifier>()
        return protectedPreviews.values.reduce(0) { bytes,item in
            guard seen.insert(ObjectIdentifier(item.image)).inserted else { return bytes }
            return bytes+item.bytes
        }
    }
    private static func imageBytes(_ image: NSImage) -> Int {
        // Measure backing CGImage pixels rather than NSCGImageSnapshotRep's virtual
        // pixelsWide, which scales logical point size instead of underlying storage.
        let rep = image.representations.first
        if rep != nil, !(rep is NSCustomImageRep),
           let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return max(1, cg.width) * max(1, cg.height) * 4
        }
        return max(1, rep?.pixelsWide ?? Int(image.size.width)) * max(1, rep?.pixelsHigh ?? Int(image.size.height)) * 4
    }
    private func storeProtectedThumbnail(_ image: NSImage, for id: WindowIdentity) {
        guard protectionActive else { return }
        protectedPreviews[id] = Thumbnail(image: image, bytes: Self.imageBytes(image), accessed: now())
        trimProtectedPreviews()
    }
    private func trimProtectedPreviews() {
        let cap = maximumProtectedBytes
        guard cap > 0 else { protectedPreviews.removeAll(); return }
        while protectedPreviewBytes > cap, !protectedPreviews.isEmpty {
            let candidates = protectedPreviews.filter { !displayedThumbnails.contains($0.key) }
            let pool = candidates.isEmpty ? protectedPreviews : candidates
            guard let victim = pool.min(by: { $0.value.accessed < $1.value.accessed })?.key else { break }
            protectedPreviews.removeValue(forKey: victim)
        }
    }
    func stopProtectedPreviews() {
        stageManagerProtection=false
        clearCachedImages()
    }
    var smallQuality: PreviewCaptureQuality = .high {
        didSet {
            guard oldValue != smallQuality else { return }
            cache = cache.filter { $0.key.fullSize || $0.key.quality == smallQuality }
            updateIdleClear()
        }
    }
    var stageManagerProtection = false {
        didSet {
            guard oldValue != stageManagerProtection else { return }
            beginPreviewSession()
        }
    }
    private let systemStageManagerEnabled: () -> Bool
    private(set) var protectionActive = false
    private(set) var protectionRevision: UInt64 = 0
    private var protectionObservers: [UUID:() -> Void] = [:]
    func observeProtectionChanges(_ changed: @escaping () -> Void) -> () -> Void {
        let token=UUID(); protectionObservers[token]=changed
        return { [weak self] in self?.protectionObservers[token]=nil }
    }
    func beginPreviewSession() {
        let enabled=stageManagerProtection && systemStageManagerEnabled()
        guard enabled != protectionActive else { return }
        protectionActive=enabled; protectionRevision &+= 1
        // Retire work under the previous policy before publishing new pixels.
        let preserved=enabled ? cache.filter { $0.value.guardApproved } : cache
        clearCachedImages(); cache=preserved; rejectedWindows.removeAll()
        if !enabled { protectedPreviews.removeAll() }
        if enabled {
            // Verified regular images can predate Stage Manager activation.
            // Protect its reference before a fresh cache hit or trim bypasses capture.
            for (key,entry) in cache.sorted(by:{ $0.value.generation < $1.value.generation }) where !key.fullSize {
                protectedPreviews[key.id] = Thumbnail(image: entry.image, bytes: entry.bytes, accessed: entry.accessed)
            }
            trimProtectedPreviews()
            queueFocusedRefresh(focusedWindows)
        }
        trimCache()
        for changed in Array(protectionObservers.values) { changed() }
    }
    private var rejectedWindows: Set<WindowIdentity> = []
    private var missingThumbnails: Set<WindowIdentity> = []
    func canPreview(_ id: WindowIdentity) -> Bool {
        !missingThumbnails.contains(id) || cachedThumbnail(id) != nil
    }
    func captureMissingThumbnail(_ id: WindowIdentity) async -> (image: NSImage?, needsUpgrade: Bool) {
        let standard = Key(id:id,quality:.standard,fullSize:false,size:nil)
        if let request = requests[standard], request.preparing {
            if request.running {
                return (await capture(id,quality:.standard,demand:.visiblePrewarm),smallQuality != .standard)
            }
            // Replace unsubmitted work with a foreground request at the requested quality.
            retire(request)
        }
        return (await capture(id),false)
    }
    func cachedThumbnail(_ id: WindowIdentity) -> NSImage? {
        fallback(Key(id:id,quality:smallQuality,fullSize:false,size:nil))
    }
    private var focusedWindows: Set<WindowIdentity> = []
    private var focusRevisions: [WindowIdentity:UInt64] = [:]
    private var focusRefreshTask: Task<Void,Never>?
    private func queueFocusedRefresh(_ ids: Set<WindowIdentity>) {
        guard !ids.isEmpty else { return }
        for id in ids { focusRevisions[id,default:0] &+= 1 }
        focusRefreshTask?.cancel()
        focusRefreshTask=Task { [weak self] in
            // Allow the system's sidebar-to-window transition to complete.
            do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
            guard let self else { return }
            for id in ids {
                guard !Task.isCancelled, self.protectionActive, self.focusedWindows.contains(id), self.permitted else { return }
                let image=await self.capture(id,fresh:true)
                if image == nil || self.rejectedWindows.contains(id) {
                    do { try await Task.sleep(for:.milliseconds(350)) } catch { return }
                    guard !Task.isCancelled, self.protectionActive, self.focusedWindows.contains(id), self.permitted else { return }
                    _=await self.capture(id,fresh:true)
                }
            }
        }
    }
    private let readServerSize: (WindowIdentity) async -> CGSize?
    func placeholder(_ id: WindowIdentity) -> String {
        if !permitted { return L10n.tr("Allow Screen Recording for previews") }
        if protectionActive && rejectedWindows.contains(id) { return L10n.tr("Bring this window to the front once") }
        return L10n.tr("Preview unavailable")
    }
    var maximumCacheBytes = SnapshotService.defaultMaximumCacheBytes { didSet { trimCache(); updateIdleClear() } }
    var protectedCacheBytesLimit = SnapshotService.defaultProtectedCacheBytes { didSet { trimProtectedPreviews() } }
    var idleClearDelay: TimeInterval = SnapshotService.defaultIdleClearDelay
    private var minimizedWindows: Set<WindowIdentity> = []
    private var nativeFullscreenWindows: Set<WindowIdentity> = []
    private var windowSizes: [WindowIdentity:CGSize] = [:]
    func updateWindowStates(_ windows: [TrackedWindow]) {
        let focused=Set(windows.filter(\.focused).map(\.identity))
        let newlyFocused=focused.subtracting(focusedWindows)
        let lostFocus = focusedWindows.subtracting(focused)
        if focused != focusedWindows { focusRefreshTask?.cancel(); focusRefreshTask=nil }
        focusedWindows=focused
        minimizedWindows = Set(windows.filter(\.minimized).map(\.identity))
        nativeFullscreenWindows = Set(windows.filter { $0.nativeFullscreen == true }.map(\.identity))
        for window in windows {
            let id = window.identity
            if keepsFirstFrames {
                if newlyFocused.contains(id) { rememberFocus(id) }
                else if recentWindows.count < 8 && !recentWindows.contains(id) { recentWindows.append(id) }
                if window.minimized || window.appHidden {
                    pendingFrames[id] = nil
                    deferredFrames.insert(id)
                } else {
                    let restored = deferredFrames.remove(id) != nil
                    if lostFocus.contains(id) {
                        pendingFrames[id] = .now
                    } else if restored || windowSizes[id] != window.frame.size {
                        pendingFrames[id] = .now.advanced(by:.milliseconds(200))
                    }
                }
            }
            windowSizes[id] = window.frame.size
        }
        if !newlyFocused.isEmpty, stageManagerProtection {
            // Focus is another demand event: seed a normal image even when the
            // system was enabled after the last preview interaction.
            let revision=protectionRevision
            beginPreviewSession()
            if protectionActive, revision == protectionRevision { queueFocusedRefresh(newlyFocused) }
        }
        if keepsFirstFrames { prepareFirstFrames() }
        trimCache()
    }
    private var protections: [UUID:Key] = [:]
    private var cacheGeneration: UInt64 = 0
    private var reclaimOnRelease: Set<Key> = []
    private var memoryPressure: DispatchSourceMemoryPressure?
    private var previewSessionActive = false
    private var idleClearWork: DispatchWorkItem?
    private var isActivityHeld: Bool { previewSessionActive || !displayedThumbnails.isEmpty || !protections.isEmpty }
    private var firstFrameBytes: Int { firstFrames.values.reduce(0) { $0 + $1.bytes } }
    var cachedBytes: Int {
        cache.reduce(firstFrameBytes) { bytes,pair in
            bytes + (firstFrames[pair.key.id]?.image === pair.value.image ? 0 : pair.value.bytes)
        }
    }
    var fullSizeCacheBytes: Int { cache.filter { $0.key.fullSize }.values.reduce(0) { $0 + $1.bytes } }
    var cacheEntryCount: Int { cache.count }
    private let captureImage: ((WindowIdentity,PreviewCaptureQuality) async -> NSImage?)?
    private var content: SCShareableContent?
    private var contentDate = Date.distantPast
    private var contentRequest: (token: UUID,task: Task<Result<SCShareableContent,Error>,Never>)?
    private let permission: () -> Bool
    private let now: () -> Date
    enum CaptureDemand {
        case background, switcherDelay, visiblePrewarm, foreground
        var speculative: Bool { self == .background || self == .switcherDelay }
    }
    private final class Request {
        let key: Key
        var id: WindowIdentity { key.id }
        var waiters: [UUID:CheckedContinuation<NSImage?,Never>] = [:]
        var demand: CaptureDemand
        var preparing: Bool { demand != .foreground }
        var running = false
        var deadline: DispatchWorkItem?
        var task: Task<Void,Never>?
        init(_ key: Key, demand: CaptureDemand) { self.key = key; self.demand = demand }
    }
    private var requests: [Key:Request] = [:]
    private var waiting: [Request] = []
    private var active = 0
    private var activePreparation: Request?
    private static let maximumWaiting = 64
    private let captureTimeout: TimeInterval
    var activeCaptureCount: Int { active }
    var waitingCaptureCount: Int { waiting.count }
    init(captureImage: ((WindowIdentity,PreviewCaptureQuality) async -> NSImage?)? = nil,
         permission: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
         serverSize: @escaping (WindowIdentity) async -> CGSize? = StageManagerPreviewGuard.serverSize,
         stageManagerEnabled: @escaping () -> Bool = StageManagerSystemSettings.enabled,
         now: @escaping () -> Date = Date.init, captureTimeout: TimeInterval = 8) {
        self.captureImage = captureImage; self.permission = permission; self.readServerSize = serverSize; self.now = now
        self.systemStageManagerEnabled=stageManagerEnabled
        self.captureTimeout = captureTimeout
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask:[.normal,.warning,.critical],queue:.main)
        pressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let event = DispatchSource.MemoryPressureEvent(rawValue: self.memoryPressure?.data ?? 0)
                self.handleMemoryPressure(event)
            }
        }
        memoryPressure = pressure; pressure.resume()
    }
    deinit { preparation?.cancel(); memoryPressure?.cancel(); focusRefreshTask?.cancel(); idleClearWork?.cancel() }
    // After Later, Core Graphics can report denial for the lifetime of this
    // process even when ScreenCaptureKit has started delivering real frames.
    private var liveCaptureVerified = false
    var permitted: Bool { permission() || liveCaptureVerified }

    func checkPreviewAccess(settingsPID: pid_t) async {
        do {
            // Done can bring setup over Settings while its confirmation
            // sheet is disappearing. Use the pane, not the transient sheet.
            let list = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            let panes = list.windows.filter { $0.owningApplication?.processID == settingsPID && $0.windowLayer == 0 }
            guard !Task.isCancelled, let window = panes.max(by: {
                $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height
            }) else { return }
            let config = SCStreamConfiguration()
            config.width = 64
            config.height = 48
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config)
            if !Task.isCancelled { liveCaptureVerified = PreviewImageValidation.hasUsableImage(image) }
        } catch {
            RefreshDiagnostics.shared.record("snapshot.permission-check-failed", fields: ["error": error.localizedDescription])
        }
    }
    func setPreviewActive(_ active: Bool) {
        guard previewSessionActive != active else { return }
        previewSessionActive = active
        cancelIdleClear()
        updateIdleClear()
    }
    func cached(_ id: WindowIdentity, quality: PreviewCaptureQuality? = nil, fullSize: Bool = false, size: CGSize? = nil) -> NSImage? {
        let key = Key(id:id,quality:quality ?? smallQuality,fullSize:fullSize,size:size)
        guard var entry = cache[key] else { return nil }
        entry.accessed = now(); cache[key] = entry
        return entry.image
    }
    func isFresh(_ id: WindowIdentity, quality: PreviewCaptureQuality, fullSize: Bool, size: CGSize? = nil) -> Bool {
        guard let entry = cache[Key(id:id,quality:quality,fullSize:fullSize,size:size)] else { return false }
        return (!protectionActive || entry.focusRevision == (focusRevisions[id] ?? 0)) &&
            now().timeIntervalSince(entry.captured) < Self.freshnessInterval
    }
    /// Protect the request and displayed image until its panel has finished fading.
    /// The returned release action is idempotent and does not retain the service.
    func protectFullSize(_ id: WindowIdentity, quality: PreviewCaptureQuality, size: CGSize) -> () -> Void {
        let token = UUID()
        protections[token] = Key(id:id,quality:quality,fullSize:true,size:size)
        return { [weak self] in
            guard let self, let key = self.protections.removeValue(forKey:token) else { return }
            if !self.protections.values.contains(key), self.reclaimOnRelease.remove(key) != nil { self.cache[key] = nil }
            self.removeSupersededFullSizes(for:key.id)
            self.trimCache()
        }
    }
    private func removeSupersededFullSizes(for id: WindowIdentity) {
        let variants = cache.filter { $0.key.id == id && $0.key.fullSize }
        guard let newest = variants.max(by:{ $0.value.generation < $1.value.generation })?.key else { return }
        let protected = Set(protections.values)
        for old in variants.keys where old != newest && !protected.contains(old) { cache[old] = nil }
    }
    func trimCache() {
        let limit = maximumCacheBytes, protected = Set(protections.values)
        while firstFrameBytes > min(limit,24 * 1024 * 1024), !firstFrames.isEmpty {
            let oldest = firstFrames.min { $0.value.accessed < $1.value.accessed }!
            firstFrames[oldest.key] = nil
        }
        // Reserve 1/8 for thumbnails; either class can borrow all unused capacity.
        // Evict from the class over its share before touching the other class.
        while cachedBytes > limit || cache.filter({ !$0.key.fullSize }).count > 128 || cache.filter({ $0.key.fullSize }).count > 128 {
            let smallCount = cache.filter { !$0.key.fullSize }.count
            let fullCount = cache.count-smallCount
            let fullFirst = fullCount > 128 || (smallCount <= 128 && fullSizeCacheBytes > limit-limit/8)
            let available = cache.filter { !protected.contains($0.key) }
            var candidates = available.isEmpty ? cache : available
            // Entry caps still apply to each pool, including minimized windows.
            if smallCount > 128 { candidates = candidates.filter { !$0.key.fullSize } }
            else if fullCount > 128 { candidates = candidates.filter { $0.key.fullSize } }
            if candidates.isEmpty { candidates = cache.filter { $0.key.fullSize == fullFirst } }
            // Preserve one useful thumbnail before a minimized window's large image.
            // This is an eviction preference, never a reservation beyond the hard limit.
            func priority(_ key: Key) -> Int { minimizedWindows.contains(key.id) ? (key.fullSize ? 1 : 2) : 0 }
            let lowest = candidates.keys.map(priority).min() ?? 0
            candidates = candidates.filter { priority($0.key) == lowest }
            let preferred = candidates.filter { $0.key.fullSize == fullFirst }
            // If a smaller budget cannot hold even the displayed images, their
            // panels still own them. Drop cache references to keep the hard bound.
            guard let oldest = (preferred.isEmpty ? candidates : preferred)
                .min(by:{ $0.value.accessed < $1.value.accessed })?.key else { break }
            cache[oldest] = nil
        }
        trimProtectedPreviews()
        updateIdleClear()
    }
    func clearCachedImages() {
        focusRefreshTask?.cancel(); focusRefreshTask=nil
        discardFirstFrames()
        missingThumbnails.removeAll()
        cancelIdleClear()
        cache.removeAll(); reclaimOnRelease.removeAll()
        content = nil; contentDate = .distantPast
        // Clear affects the refresh cache, not protected last-good image references.
        // An already submitted screenshot can finish after Clear. Retire its
        // request so that completion cannot repopulate the cleared cache.
        let retired = requests.values
        requests.removeAll(); waiting.removeAll()
        for request in retired { finishRetiredRequest(request) }
        updateIdleClear()
    }
    func handleMemoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
        underPressure = !event.contains(.normal)
        if !underPressure {
            recoverFirstFrames()
            return
        }
        stopPreparation()
        releaseUnusedImages()
        guard event.contains(.critical) else { return }
        firstFrames.removeAll()
        protectedPreviews = protectedPreviews.filter { id, _ in
            displayedThumbnails.contains(id) || protections.values.contains { $0.id == id }
        }
        updateIdleClear()
    }
    func releaseUnusedImages() {
        let protected = Set(protections.values)
        reclaimOnRelease.formUnion(protected)
        cache = cache.filter { protected.contains($0.key) }
        content = nil; contentDate = .distantPast
        trimCache()
    }
    private func cancelIdleClear() {
        idleClearWork?.cancel()
        idleClearWork = nil
    }
    private func updateIdleClear() {
        if isActivityHeld || (cache.isEmpty && content == nil) {
            cancelIdleClear()
        } else {
            armIdleClearIfNeeded()
        }
    }
    private func armIdleClearIfNeeded() {
        guard !isActivityHeld, (!cache.isEmpty || content != nil), idleClearWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.idleClearWork = nil
                guard !self.isActivityHeld else { return }
                self.releaseUnusedImages()
            }
        }
        idleClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + idleClearDelay, execute: work)
    }
    func capture(_ id: WindowIdentity, fresh: Bool = false, quality: PreviewCaptureQuality? = nil,
                 fullSize: Bool = false, allowStale: Bool = true, size: CGSize? = nil, demand: CaptureDemand = .foreground) async -> NSImage? {
        let key = Key(id:id,quality:quality ?? smallQuality,fullSize:fullSize,size:size)
        guard !Task.isCancelled else { return nil }
        if !fresh, isFresh(id,quality:key.quality,fullSize:fullSize,size:size), var entry = cache[key] {
            entry.accessed = now(); cache[key] = entry; return entry.image
        }
        guard permitted else { return allowStale ? fallback(key) : nil }
        let waiter = UUID()
        let result: NSImage? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning:nil); return }
                let request = requests[key] ?? Request(key,demand:demand)
                if requests[key] == nil {
                    // Cancelled/retired requests leave waiting immediately. When
                    // genuine demand still fills the queue, prefer the newest
                    // hover over an older capture that has not been submitted.
                    if active >= 2 && waiting.count >= Self.maximumWaiting {
                        RefreshDiagnostics.shared.record("snapshot.queue-limit",fields:["pid":id.pid,"window":id.windowID])
                        if demand.speculative { continuation.resume(returning:nil); return }
                        retire(waiting.first(where:{ $0.preparing }) ?? waiting[0])
                    }
                    requests[key] = request; waiting.append(request)
                    let deadline = DispatchWorkItem { [weak self,weak request] in
                        guard let self, let request, self.requests[key] === request else { return }
                        RefreshDiagnostics.shared.record("snapshot.logical-timeout",fields:["pid":id.pid,"window":id.windowID,
                            "physicallyRunning":request.running])
                        self.retire(request)
                    }
                    request.deadline = deadline
                    DispatchQueue.main.asyncAfter(deadline:.now()+captureTimeout,execute:deadline)
                } else if !demand.speculative { request.demand = demand }
                request.waiters[waiter] = continuation
                startWaiting()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(key,waiter:waiter) }
        }
        if let result { return result }
        return allowStale && !Task.isCancelled ? fallback(key) : nil
    }
    private func fallback(_ key: Key) -> NSImage? {
        if let image=cached(key.id,quality:key.quality,fullSize:key.fullSize,size:key.size) { return image }
        if !key.fullSize, var first = firstFrames[key.id] {
            first.accessed = now()
            firstFrames[key.id] = first
            return first.image
        }
        guard protectionActive, !key.fullSize, var protected = protectedPreviews[key.id] else { return nil }
        protected.accessed = now()
        protectedPreviews[key.id] = protected
        return protected.image
    }
    private func cancel(_ key: Key, waiter: UUID) {
        guard let request = requests[key] else { return }
        request.waiters.removeValue(forKey:waiter)?.resume(returning:nil)
        if request.waiters.isEmpty && !request.running {
            retire(request)
        }
        // An already submitted system capture owns its slot until completion.
        // A new waiter for the same identity can reuse it without duplicate work.
    }
    private func finishRetiredRequest(_ request: Request) {
        request.deadline?.cancel(); request.deadline = nil
        request.task?.cancel()
        let waiters = request.waiters; request.waiters.removeAll()
        for waiter in waiters.values { waiter.resume(returning:nil) }
    }
    private func retire(_ request: Request) {
        guard requests[request.key] === request else { return }
        requests[request.key] = nil
        waiting.removeAll { $0 === request }
        finishRetiredRequest(request)
        if pendingFrames[request.id] != nil { prepareFirstFrames() }
        // A timeout only completes the UI wait. An unresponsive system call
        // keeps its physical slot until its callback actually returns.
    }
    private func startWaiting() {
        // Timing out a waiter cannot release a physical background slot.
        while active < 2, let index = waiting.firstIndex(where:{ !$0.preparing || activePreparation == nil }) {
            let request = waiting.remove(at:index)
            guard requests[request.key] === request, !request.waiters.isEmpty else { continue }
            if request.preparing { activePreparation = request }
            else if !request.key.fullSize { pendingFrames[request.id] = nil }
            request.running = true; active += 1
            request.task = Task { [self] in
                let guarded = protectionActive, focusRevision = focusRevisions[request.id] ?? 0
                let startGeneration = cacheGeneration
                var image: NSImage?, rejected = false, approved = false
                let normalBefore: Bool
                if guarded, let size=windowSizes[request.id] {
                    normalBefore=StageManagerPreviewGuard.hasNormalGeometry(server:await readServerSize(request.id),accessibility:size)
                } else { normalBefore=false }
                if guarded && !normalBefore {
                    rejected = true
                } else {
                    if let captureImage { image = await captureImage(request.id,request.key.quality) }
                    else { image = await nativeCapture(request.id,quality:request.key.quality,size:request.key.size) }
                    if normalBefore, image != nil {
                        // A window can enter the sidebar while the capture is in
                        // flight. Check geometry again before publishing pixels.
                        approved=StageManagerPreviewGuard.hasNormalGeometry(server:await readServerSize(request.id),accessibility:windowSizes[request.id])
                        if !approved { image=nil }
                    }
                }
                // A foreground capture may have overtaken this smaller background request.
                let regular = Key(id:request.id,quality:smallQuality,fullSize:false,size:nil)
                if request.preparing, let newer = cache[regular], newer.generation > startGeneration {
                    image = newer.image
                }
                if guarded && image == nil { rejected=true }
                if guarded, !request.key.fullSize, let image, requests[request.key] === request {
                    storeProtectedThumbnail(image, for: request.id)
                }
                if activePreparation === request { activePreparation = nil }
                active -= 1
                request.task = nil
                if requests[request.key] === request {
                    requests[request.key] = nil
                    request.deadline?.cancel(); request.deadline = nil
                    if rejected { rejectedWindows.insert(request.id) }
                    if image != nil { rejectedWindows.remove(request.id) }
                    if !request.key.fullSize {
                        if image != nil { missingThumbnails.remove(request.id) }
                        else if !request.demand.speculative { missingThumbnails.insert(request.id) }
                    }
                    // Submitted captures cannot be recalled. Keep their result for
                    // a quick return hover even if its original waiter moved away.
                    // retain() removes retired requests, so closed windows cannot
                    // be resurrected by this completion.
                    if let image, maximumCacheBytes > 0 {
                        if !request.key.fullSize && keepsFirstFrames && !underPressure {
                            storeFirstFrame(image,for:request.id)
                        }
                        if request.preparing {
                            if let existing = cache[regular], existing.generation <= startGeneration {
                                cache[regular] = nil
                            }
                        } else {
                            cacheGeneration &+= 1
                            cache[request.key] = Cached(image:image,captured:now(),accessed:now(),bytes:Self.imageBytes(image),generation:cacheGeneration,guardApproved:approved,focusRevision:focusRevision)
                            if request.key.fullSize { removeSupersededFullSizes(for:request.id) }
                        }
                        trimCache()
                    }
                    let result = image
                    let waiters = request.waiters; request.waiters.removeAll()
                    for waiter in waiters.values { waiter.resume(returning:result) }
                }
                startWaiting()
                if pendingFrames[request.id] != nil { prepareFirstFrames() }
            }
        }
    }
    private func nativeCapture(_ id: WindowIdentity, quality: PreviewCaptureQuality, size: CGSize?, retryMissing: Bool = true) async -> NSImage? {
        guard permitted, !Task.isCancelled else { return nil }
        let logicalSize = size ?? windowSizes[id]
        let backend = WindowSnapshotBackend.select(majorVersion:ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                                                    nativeFullscreen:nativeFullscreenWindows.contains(id))
        let hadRecentContent = content != nil && now().timeIntervalSince(contentDate) <= 2
        if content == nil || now().timeIntervalSince(contentDate) > 2 {
            if contentRequest == nil {
                contentRequest = (UUID(),Task {
                    do { return .success(try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:false)) }
                    catch { return .failure(error) }
                })
            }
            if let request = contentRequest {
                let result = await request.task.value
                // Another waiter may already be refreshing a missing window.
                // Completion of this generation cannot erase its newer task.
                if contentRequest?.token == request.token {
                    contentRequest = nil
                    switch result {
                    case .success(let value): content = value; contentDate = now(); updateIdleClear()
                    case .failure(let error):
                        if let error = error as? SCStreamError, error.code == .userDeclined {
                            liveCaptureVerified = false
                            clearCachedImages()
                        }
                        RefreshDiagnostics.shared.record("snapshot.shareable-content-failed",fields:["error":error.localizedDescription])
                    }
                }
            }
        }
        guard !Task.isCancelled, let owner = NSRunningApplication(processIdentifier: id.pid),
              ProcessLaunch.matches(id, app: owner) else { return nil }
        guard let window = content?.windows.first(where: { $0.windowID == id.windowID && $0.owningApplication?.processID == id.pid }) else {
            // A newly opened window can be absent from the two-second list cache.
            if hadRecentContent && retryMissing {
                contentDate = .distantPast
                return await nativeCapture(id,quality:quality,size:size,retryMissing:false)
            }
            return nil
        }
        let config = SCStreamConfiguration()
        if #available(macOS 15.0, *) { config.captureDynamicRange = .SDR }
        let nsFrame = CGRect(x:window.frame.minX,y:DisplayState.primaryHeight-window.frame.maxY,width:window.frame.width,height:window.frame.height)
        let screen = NSScreen.screens.max { a,b in
            let x = a.frame.intersection(nsFrame), y = b.frame.intersection(nsFrame)
            return (x.isNull ? 0 : x.width*x.height) < (y.isNull ? 0 : y.width*y.height)
        }
        let captureLogical: CGSize
        let baseLogical = logicalSize ?? window.frame.size
        if size == nil, let maxH = preferredThumbnailHeight, maxH > 0, baseLogical.height > maxH {
            let scaleDown = maxH / baseLogical.height
            captureLogical = CGSize(width: max(1, baseLogical.width * scaleDown), height: maxH)
        } else {
            captureLogical = baseLogical
        }
        let pixels = quality.pixels(for: captureLogical, scale: screen?.backingScaleFactor ?? 1)
        config.width = Int(pixels.width); config.height = Int(pixels.height)
        config.showsCursor = false; config.ignoreShadowsSingleWindow = true
        let cg: CGImage
        do {
            if liveCaptureVerified && backend != .sampleBuffer {
                cg = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config)
                guard !Task.isCancelled, PreviewImageValidation.hasUsableImage(cg) else { return nil }
            } else {
                guard let image = try await WindowSnapshotCapture.capture(window:window,configuration:config,backend:backend), permitted, !Task.isCancelled else { return nil }
                cg = image
            }
        } catch {
            if let error = error as? SCStreamError, error.code == .userDeclined {
                liveCaptureVerified = false
                clearCachedImages()
            }
            return nil
        }
        guard let current = NSRunningApplication(processIdentifier: id.pid),
              ProcessLaunch.matches(id, app: current) else { return nil }
        updateIdleClear()
        return NSImage(cgImage:cg,size:baseLogical)
    }
    func retain(_ ids: Set<WindowIdentity>) {
        minimizedWindows.formIntersection(ids); nativeFullscreenWindows.formIntersection(ids)
        switcherFrames.removeAll { !ids.contains($0) }
        deferredFrames.formIntersection(ids)
        pendingFrames = pendingFrames.filter { ids.contains($0.key) }
        recentWindows.removeAll { !ids.contains($0) }
        firstFrames = firstFrames.filter { ids.contains($0.key) }
        missingThumbnails.formIntersection(ids)
        windowSizes = windowSizes.filter { ids.contains($0.key) }
        rejectedWindows.formIntersection(ids); focusedWindows.formIntersection(ids)
        displayedThumbnails.formIntersection(ids)
        focusRevisions=focusRevisions.filter { ids.contains($0.key) }
        if focusedWindows.isEmpty { focusRefreshTask?.cancel(); focusRefreshTask=nil }
        cache = cache.filter { ids.contains($0.key.id) }
        protectedPreviews = protectedPreviews.filter { ids.contains($0.key) }
        protections = protections.filter { ids.contains($0.value.id) }
        reclaimOnRelease = reclaimOnRelease.filter { ids.contains($0.id) }
        updateIdleClear()
        for (key,request) in requests where !ids.contains(key.id) {
            requests[key] = nil
            finishRetiredRequest(request)
        }
        waiting.removeAll { requests[$0.key] !== $0 }
    }
}
