import AppKit
import ApplicationServices
import ScreenCaptureKit
import TaskbarCore

enum WindowControlPermission {
    static var name: String {
        if #available(macOS 27.0, *) { return "Device Control and Data Access" }
        return "Accessibility"
    }
}

enum AX {
    static let messagingTimeout: Float = 0.18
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
              AXValueGetValue(unsafeBitCast(s, to: AXValue.self), .cgSize, &size) else { return (nil, .failure) }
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
            // A single post-position size write follows Rectangle's established AX sequence.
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
    let scanPublication = WindowScanPublicationGate()
    private let queue = DispatchQueue(label: "app.mactaskbar.accessibility", qos: .userInitiated)
    private let menuQueue = DispatchQueue(label: "app.mactaskbar.menu-probe", qos: .utility)
    private let menuCacheLock = NSLock()
    private var canCreateWindowCache: [TaskbarAppIdentity: (allowed: Bool, expires: TimeInterval)] = [:]
    private var elements: [WindowIdentity: AXUIElement] = [:]
    private var observers: [Int32: AXObserver] = [:] // Main-thread owned.
    private var observedWindows: [Int32:[UInt32:(element: AXUIElement,lifetime: WindowNotificationLifetime)]] = [:]
    private var observerGenerations: [Int32:TimeInterval] = [:]
    private var observerLifetimes: [Int32:WindowNotificationLifetime] = [:]
    private var registrations: [String:(token: UUID,state: NotificationRegistration)] = [:]
    private var pendingRegistrations: [String:UUID] = [:] // Main-thread owned.
    private let notificationTransport = WindowNotificationTransport()
    private var startupTickets: [Int32:UUID] = [:]
    var onInventoryEvent: ((InventoryEvent) -> Void)?
    var onlyPID: Int32?
    private let taskbarIcons = TaskbarIconCache()
    private var admission = WindowAdmission()
    private var eligibilityHistory = WindowEligibilityHistory()
    private let contentAdmission = LockedContentAdmission()
    @MainActor private var contentBroker: ContentCaptureBroker?
    @MainActor private var contentRetries: [WindowIdentity:DispatchWorkItem] = [:]
    @MainActor private var contentStopped = false
    private var validityBusy = false // Main-thread scheduling, one queued probe at most.
    private var validityCursor = 0 // Worker-owned below.
    private var validityBackoff: [WindowIdentity:(failures: Int,until: Double)] = [:]

    private func emit(_ event: InventoryEvent) {
        onInventoryEvent?(event)
    }

    func scan(pids requestedPIDs: Set<Int32>? = nil, _ completion: @escaping (WindowScan) -> Void) {
        let enqueued = ProcessInfo.processInfo.systemUptime
        let filter = onlyPID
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
            let serverRows = CGWindowListCopyWindowInfo(.optionAll,kCGNullWindowID) as? [[String:Any]]
            let serverIDs = serverRows.map {
                Set($0.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
            }
            var serverEvidence: [NativeWindowKey:WindowServerEvidence] = [:]
            var windowServerRows: [UInt32:[String:Any]] = [:]
            for row in serverRows ?? [] {
                guard let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                      let id = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { continue }
                windowServerRows[id] = row
                serverEvidence[NativeWindowKey(.init(pid: pid,launched: 0,windowID: id))] =
                    WindowServerEvidence(alpha: (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue,
                                         onScreen: (row[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue)
            }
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
            var successful = Set<Int32>(), all: [TrackedWindow] = [], observed: [(WindowIdentity, AXUIElement)] = []
            var launches: [Int32:TimeInterval] = [:], seen = Set<WindowIdentity>()
            var excluded: [WindowIdentity:String] = [:]
            var eligibilityFollowup = false
            self.admission.beginScan()
            for app in apps {
                let pid = app.processIdentifier, element = AXUIElementCreateApplication(pid)
                guard let launched = ProcessLaunch.kernelTime(pid) else { continue }
                launches[pid] = launched
                if let requestedPIDs, !requestedPIDs.contains(pid) { continue }
                AXUIElementSetMessagingTimeout(element, 0.18)
                guard let windows = AX.windows(element) else { continue } // Failure is not an empty inventory.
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
                    let serverRow = windowServerRows[id] ??
                        (CGWindowListCopyWindowInfo(.optionIncludingWindow,id) as? [[String:Any]])?.first {
                            ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id &&
                            ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid
                        }
                    if windowServerRows[id] == nil, let row = serverRow {
                        windowServerRows[id] = row
                        serverEvidence[NativeWindowKey(identity)] = WindowServerEvidence(
                            alpha:(row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue,
                            onScreen:(row[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue)
                    }
                    let layer = (serverRow?[kCGWindowLayer as String] as? NSNumber)?.intValue
                    guard WindowEligibility.hasMinimumSize(frame.size) else { continue }
                    let readSubrole = AX.value(w, kAXSubroleAttribute) as? String
                    let subrole = readSubrole ?? ""
                    guard WindowEligibility.admitsSubrole(readSubrole, bundleID: app.bundleIdentifier) else { continue }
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
                    guard self.admission.includes(identity,evidence: serverEvidence[NativeWindowKey(identity)],
                                                  minimized: minimized,appHidden: app.isHidden,
                                                  now: ProcessInfo.processInfo.systemUptime) else { continue }
                    switch self.contentAdmission.inspection(for: identity) {
                    case .exclude:
                        continue
                    case .confirmedClear:
                        let positiveStructure = minimized ||
                            (!subrole.isEmpty && subrole != kAXStandardWindowSubrole) ||
                            (AX.value(w,kAXChildrenAttribute) as? [AnyObject])?.isEmpty == false ||
                            [kAXCloseButtonAttribute,kAXMinimizeButtonAttribute,kAXZoomButtonAttribute].contains { AX.value(w,$0) != nil }
                        guard self.contentAdmission.reconsiderConfirmedClear(identity,positiveStructure: positiveStructure) else { continue }
                    case .include:
                        break
                    case .inspect:
                        // Only undecorated, AX-empty standard windows are candidates.
                        // Failure to read structure is not evidence of a helper.
                        let suspect = subrole == kAXStandardWindowSubrole &&
                            (AX.value(w,kAXChildrenAttribute) as? [AnyObject])?.isEmpty == true &&
                            [kAXCloseButtonAttribute,kAXMinimizeButtonAttribute,kAXZoomButtonAttribute].allSatisfy { AX.absent(w,$0) == true }
                        let decision = self.contentAdmission.includes(identity,suspect: suspect,
                            onScreen: serverEvidence[NativeWindowKey(identity)]?.onScreen,hidden: app.isHidden,
                            minimized: minimized,now: ProcessInfo.processInfo.systemUptime)
                        if let token = decision.request { self.enqueueContentCapture(identity,token: token) }
                        if !decision.include { continue }
                    }
                    all.append(TrackedWindow(identity: identity, appName: app.localizedName ?? "Application", bundleID: app.bundleIdentifier ?? "pid:\(pid)",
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
            self.elements = self.elements.filter { pids.contains($0.key.pid) && !closed.contains($0.key) }
            self.admission.retain(Set(self.elements.keys))
            self.contentAdmission.retain(Set(self.elements.keys))
            self.eligibilityHistory.retain(Set(self.elements.keys))
            let retainedIdentities = Set(self.elements.keys).subtracting(excluded.keys)
            let appKeys = Set(launches.map { TaskbarAppIdentity(pid: $0.key,launched: $0.value) })
            self.taskbarIcons.retain(appKeys)
            self.menuCacheLock.withLock {
                let now = ProcessInfo.processInfo.systemUptime
                self.canCreateWindowCache = self.canCreateWindowCache.filter { appKeys.contains($0.key) && $0.value.expires > now }
            }
            var appIcons: [TaskbarAppIdentity:NSImage] = [:]
            for app in apps {
                guard let launched = launches[app.processIdentifier] else { continue }
                let key = TaskbarAppIdentity(pid: app.processIdentifier,launched: launched)
                appIcons[key] = self.taskbarIcons.image(for: key, preparedFrom: { app.icon })
            }
            let spaceSnapshot = PrivateWindowAPI.shared.activeSpaceSnapshot()
            let spaceStates = spaceSnapshot.states
            let result = WindowScan(windows: all, successfulPIDs: successful, runningPIDs: pids, activeSpaces: spaceStates.mapValues(\.id),confirmedClosed: closed,serverWindowIDs: serverIDs,
                                    fullscreenSurfaces: surfaces, frontPID: frontPID,
                                    presentingPID: presenting && frontPID == frontAtStart ? frontPID : nil,spaceStates: spaceStates,appIcons: appIcons,
                                    desktopSpaces: spaceSnapshot.desktops,needsAdmissionFollowup: self.admission.needsFollowup || eligibilityFollowup,
                                    processLaunches: launches,scannedPIDs: requestedPIDs,excludedCandidates: excluded)
            DispatchQueue.main.async {
                self.scanPublication.submit {
                    RefreshDiagnostics.shared.record("ax.scan-finished",fields: ["apps":apps.count,"windows":all.count,
                        "scope":requestedPIDs == nil ? "full" : "applications","requestedPIDs":requestedPIDs.map(Array.init) ?? []],
                        elapsed: ProcessInfo.processInfo.systemUptime-scanStarted)
                    self.updateObservers(apps.map(\.processIdentifier), windows: observed)
                    for id in closed { self.removeWindowObserver(pid: id.pid,id: id.windowID) }
                    self.contentBroker?.retain(retainedIdentities)
                    for id in Array(self.contentRetries.keys) where !retainedIdentities.contains(id) {
                        self.contentRetries.removeValue(forKey: id)?.cancel()
                    }
                    completion(result)
                }
            }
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
            self.validityBackoff = self.validityBackoff.filter { ids.contains($0.key) }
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
        if contentBroker == nil { contentBroker = ContentCaptureBroker() }
        RefreshDiagnostics.shared.record("content.enqueued",fields: ["pid":id.pid,"window":id.windowID,"request":token.uuidString,
            "queued":contentBroker!.waitingCount,"active":contentBroker!.activeCount])
        contentBroker!.enqueue(id,token: token) { [weak self] evidence in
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
        contentRetries.removeAll(); contentAdmission.retain([]); contentBroker?.retain([])
    }

    private func updateObservers(_ pids: [Int32], windows: [(WindowIdentity, AXUIElement)]) {
        for pid in Array(observers.keys) where !pids.contains(pid) {
            forgetObserver(pid)
        }
        for pid in pids {
            if let existing = observerGenerations[pid], let current = ProcessLaunch.kernelTime(pid), existing != current { forgetObserver(pid) }
        }
        for pid in pids where observers[pid] == nil {
            guard let kernel = ProcessLaunch.kernelTime(pid) else { continue }
            var observer: AXObserver?
            let creation = AXObserverCreate(pid, { observer, _, notification, ref in
                guard let ref else { return }
                let service = Unmanaged<WindowService>.fromOpaque(ref).takeUnretainedValue()
                guard let pid = service.observers.first(where: { CFEqual($0.value,observer) })?.key else { return }
                guard service.observerGenerations[pid] == ProcessLaunch.kernelTime(pid) else { return }
                let kind: InventoryEvent.Kind
                switch notification as String {
                case kAXWindowCreatedNotification: kind = .created
                case kAXUIElementDestroyedNotification: kind = .destroyed
                case kAXMovedNotification,kAXResizedNotification,kAXTitleChangedNotification: kind = .metadata
                default: kind = .state
                }
                service.emit(.init(kind,pid: pid))
            }, &observer)
            RefreshDiagnostics.shared.record("observer.creation",fields: ["pid":pid,"error":creation.rawValue])
            if creation == .success, let observer {
                observers[pid] = observer
                observerGenerations[pid] = kernel; observerLifetimes[pid] = WindowNotificationLifetime()
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            }
        }
        for pid in pids {
            guard let observer = observers[pid], let lifetime = observerLifetimes[pid] else { continue }
            let element = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(element,0.18)
            for name in [kAXWindowCreatedNotification,kAXFocusedWindowChangedNotification,kAXApplicationHiddenNotification,kAXApplicationShownNotification] {
                registerNotification(observer,element: element,pid: pid,id: 0,lifetime: lifetime,name: name)
            }
        }
        for (identity, e) in windows {
            let pid = identity.pid, id = identity.windowID
            // The inventory worker already read this ID. Publishing observer
            // state must not query a foreign AX element again on the main thread.
            guard let observer = observers[pid] else { continue }
            if let previous = observedWindows[pid]?[id], !CFEqual(previous.element,e) {
                removeWindowObserver(pid: pid,id: id)
            }
            if observedWindows[pid]?[id] == nil { observedWindows[pid,default: [:]][id] = (e,WindowNotificationLifetime()) }
            let lifetime = observedWindows[pid]![id]!.lifetime
            for name in [kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
                         kAXMovedNotification, kAXResizedNotification, kAXTitleChangedNotification] {
                registerNotification(observer,element: e,pid: pid,id: id,lifetime: lifetime,name: name)
            }
        }
    }
    private func registerNotification(_ observer: AXObserver, element: AXUIElement, pid: Int32, id: UInt32,
                                      lifetime: WindowNotificationLifetime, name: String) {
        guard !lifetime.isCancelled else { return }
        let token = lifetime.token
        let key = "\(pid):\(id):\(name)", now = ProcessInfo.processInfo.systemUptime
        let slot = registrations[key].flatMap { $0.token == token ? $0 : nil } ?? (token,NotificationRegistration())
        guard pendingRegistrations[key] != token, slot.1.shouldAttempt(now: now) else { return }
        registrations[key] = slot; pendingRegistrations[key] = token
        notificationTransport.register(observer,element:element,name:name,context:Unmanaged.passUnretained(self).toOpaque(),lifetime:lifetime) { [weak self] error in
            guard let self, self.pendingRegistrations[key] == token else { return }
            var current = self.registrations[key]!
            self.pendingRegistrations[key] = nil
            let finished = ProcessInfo.processInfo.systemUptime
            let outcome: NotificationRegistration.Outcome = error == .success || error == .notificationAlreadyRegistered ? .registered :
                (error == .notificationUnsupported ? .unsupported : .transientFailure)
            current.state.completed(outcome,now:finished); self.registrations[key] = current
            RefreshDiagnostics.shared.record("observer.registration",fields: ["pid":pid,"window":id,"notification":name,
                "error":error.rawValue,"attempt":current.state.attempts,"retryAt":current.state.nextAttempt ?? -1],elapsed:finished-now)
            if current.state.fastRetry, let next = current.state.nextAttempt {
                DispatchQueue.main.asyncAfter(deadline: .now()+max(0,next-finished)) { [weak self] in
                    guard let self, self.registrations[key]?.token == token else { return }
                    self.registerNotification(observer,element:element,pid:pid,id:id,lifetime:lifetime,name:name)
                }
            }
        }
    }
    func observeApplicationEarly(_ pid: Int32) {
        let ticket = UUID(), kernel = ProcessLaunch.kernelTime(pid)
        updateObservers(Array(Set(observers.keys).union([pid])),windows: [])
        startupTickets[pid] = ticket
        for delay in [0.1,0.3,1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now()+delay) { [weak self] in
                guard let self, self.startupTickets[pid] == ticket,
                      NSRunningApplication(processIdentifier: pid)?.isTerminated == false,
                      kernel == nil || kernel == ProcessLaunch.kernelTime(pid) else { return }
                self.updateObservers(Array(Set(self.observers.keys).union([pid])),windows: [])
                self.emit(.init(.launch,pid: pid))
            }
        }
    }
    func forgetObserver(_ pid: Int32) {
        if let observer = observers.removeValue(forKey: pid) { CFRunLoopRemoveSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),.commonModes) }
        observerLifetimes.removeValue(forKey:pid)?.cancel()
        if let windows = observedWindows[pid] {
            for window in windows.values { window.lifetime.cancel() }
        }
        observedWindows[pid] = nil; observerGenerations[pid] = nil; startupTickets[pid] = nil
        registrations = registrations.filter { !$0.key.hasPrefix("\(pid):") }
        pendingRegistrations = pendingRegistrations.filter { !$0.key.hasPrefix("\(pid):") }
    }
    private func removeWindowObserver(pid: Int32, id: UInt32) {
        if let observer = observers[pid], let previous = observedWindows[pid]?[id] {
            previous.lifetime.cancel()
            for name in [kAXUIElementDestroyedNotification,kAXWindowMiniaturizedNotification,kAXWindowDeminiaturizedNotification,kAXMovedNotification,kAXResizedNotification,kAXTitleChangedNotification] {
                notificationTransport.unregister(observer,element:previous.element,name:name)
            }
        }
        observedWindows[pid]?[id] = nil
        registrations = registrations.filter { !$0.key.hasPrefix("\(pid):\(id):") }
        pendingRegistrations = pendingRegistrations.filter { !$0.key.hasPrefix("\(pid):\(id):") }
    }
    func resetObservers() { for pid in Array(observers.keys) { forgetObserver(pid) } }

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
    func action(_ identity: WindowIdentity, _ action: String, completion: @escaping (Bool) -> Void = { _ in }) {
        queue.async {
            guard !self.eligibilityHistory.isExcluded(identity), let e = self.resolve(identity), let app = NSRunningApplication(processIdentifier: identity.pid) else {
                DispatchQueue.main.async { completion(false) }; return
            }
            var ok = false
            if action == "minimize" {
                let accepted = AXUIElementSetAttributeValue(e, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
                guard accepted else { DispatchQueue.main.async { completion(false) }; return }
                self.confirmMinimized(identity,attempts: 10,completion: completion)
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

    private func confirmMinimized(_ identity: WindowIdentity, attempts: Int, completion: @escaping (Bool) -> Void) {
        // AX success acknowledges the request; some apps apply it asynchronously
        // or refuse it. Report the actual state instead of a misleading success.
        guard let element = resolve(identity) else { DispatchQueue.main.async { completion(false) }; return }
        if AX.bool(element,kAXMinimizedAttribute) { DispatchQueue.main.async { completion(true) }; return }
        guard attempts > 0 else { DispatchQueue.main.async { completion(false) }; return }
        queue.asyncAfter(deadline: .now()+0.1) { self.confirmMinimized(identity,attempts: attempts-1,completion: completion) }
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
    private struct Key: Hashable {
        let id: WindowIdentity; let quality: PreviewCaptureQuality; let fullSize: Bool
        let width: Int; let height: Int
        init(id:WindowIdentity,quality:PreviewCaptureQuality,fullSize:Bool,size:CGSize?) {
            self.id = id; self.quality = quality; self.fullSize = fullSize
            width = size.map { max(1,Int($0.width.rounded())) } ?? 0
            height = size.map { max(1,Int($0.height.rounded())) } ?? 0
        }
        var size: CGSize? { width == 0 ? nil : CGSize(width:width,height:height) }
    }
    private struct Cached { let image: NSImage; let captured: Date; var accessed: Date; let bytes: Int; let generation: UInt64; let guardApproved: Bool; let focusRevision: UInt64 }
    private var cache: [Key:Cached] = [:]
    private struct ProtectedThumbnail {
        let image: NSImage
        let bytes: Int
        var accessed: Date
    }
    // Latest verified thumbnail per live window under Stage Manager protection.
    // Bounded at 50% of maximumCacheBytes (or 20 MiB micro-cap when budget is Off).
    private var protectedPreviews: [WindowIdentity:ProtectedThumbnail] = [:]
    var displayedThumbnails: Set<WindowIdentity> = []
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
            armExpirySweep()
        }
    }
    var maximumProtectedBytes: Int {
        guard protectionActive else { return 0 }
        return maximumCacheBytes > 0 ? maximumCacheBytes / 2 : 20 * 1024 * 1024
    }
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
        protectedPreviews[id] = ProtectedThumbnail(image: image, bytes: Self.imageBytes(image), accessed: now())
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
                protectedPreviews[key.id] = ProtectedThumbnail(image: entry.image, bytes: entry.bytes, accessed: entry.accessed)
            }
            trimProtectedPreviews()
            queueFocusedRefresh(focusedWindows)
        }
        trimCache()
        for changed in Array(protectionObservers.values) { changed() }
    }
    private var rejectedWindows: Set<WindowIdentity> = []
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
        if !permitted { return "Allow Screen Recording for previews" }
        if protectionActive && rejectedWindows.contains(id) { return "Bring this window to the front once" }
        return "Preview unavailable"
    }
    var cacheLifespan: Double = 30 { didSet { armExpirySweep() } }
    var maximumCacheBytes = PreviewCacheBudget.economical.bytes { didSet { trimCache() } }
    private var minimizedWindows: Set<WindowIdentity> = []
    private var nativeFullscreenWindows: Set<WindowIdentity> = []
    private var windowSizes: [WindowIdentity:CGSize] = [:]
    func updateWindowStates(_ windows: [TrackedWindow]) {
        let focused=Set(windows.filter(\.focused).map(\.identity))
        let newlyFocused=focused.subtracting(focusedWindows)
        if focused != focusedWindows { focusRefreshTask?.cancel(); focusRefreshTask=nil }
        focusedWindows=focused
        minimizedWindows = Set(windows.filter(\.minimized).map(\.identity))
        nativeFullscreenWindows = Set(windows.filter { $0.nativeFullscreen == true }.map(\.identity))
        for window in windows {
            windowSizes[window.identity] = window.frame.size
        }
        if !newlyFocused.isEmpty, stageManagerProtection {
            // Focus is another demand event: seed a normal image even when the
            // system was enabled after the last preview interaction.
            let revision=protectionRevision
            beginPreviewSession()
            if protectionActive, revision == protectionRevision { queueFocusedRefresh(newlyFocused) }
        }
        trimCache()
    }
    private var protections: [UUID:Key] = [:]
    private var cacheGeneration: UInt64 = 0
    private var reclaimOnRelease: Set<Key> = []
    private var memoryPressure: DispatchSourceMemoryPressure?
    private var expirySweepWork: DispatchWorkItem?
    var cachedBytes: Int { cache.values.reduce(0) { $0 + $1.bytes } }
    var fullSizeCacheBytes: Int { cache.filter { $0.key.fullSize }.values.reduce(0) { $0 + $1.bytes } }
    var cacheEntryCount: Int { cache.count }
    private let captureImage: ((WindowIdentity,PreviewCaptureQuality) async -> NSImage?)?
    private var content: SCShareableContent?
    private var contentDate = Date.distantPast
    private var contentRequest: (token: UUID,task: Task<Result<SCShareableContent,Error>,Never>)?
    private let permission: () -> Bool
    private let now: () -> Date
    private final class Request {
        let key: Key
        var id: WindowIdentity { key.id }
        var waiters: [UUID:CheckedContinuation<NSImage?,Never>] = [:]
        var running = false
        var deadline: DispatchWorkItem?
        var task: Task<Void,Never>?
        init(_ key: Key) { self.key = key }
    }
    private var requests: [Key:Request] = [:]
    private var waiting: [Request] = []
    private var active = 0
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
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask:[.warning,.critical],queue:.main)
        pressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let event = DispatchSource.MemoryPressureEvent(rawValue: self.memoryPressure?.data ?? 0)
                self.handleMemoryPressure(event)
            }
        }
        memoryPressure = pressure; pressure.resume()
    }
    deinit { memoryPressure?.cancel(); focusRefreshTask?.cancel(); expirySweepWork?.cancel() }
    var permitted: Bool { permission() }
    func requestPermission() async {
        _ = try? await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly: true)
    }
    func cached(_ id: WindowIdentity, quality: PreviewCaptureQuality? = nil, fullSize: Bool = false, size: CGSize? = nil) -> NSImage? {
        let key = Key(id:id,quality:quality ?? smallQuality,fullSize:fullSize,size:size)
        guard var entry = cache[key] else { return nil }
        entry.accessed = now(); cache[key] = entry
        return entry.image
    }
    func isFresh(_ id: WindowIdentity, quality: PreviewCaptureQuality, fullSize: Bool, size: CGSize? = nil) -> Bool {
        guard cacheLifespan > 0, let entry = cache[Key(id:id,quality:quality,fullSize:fullSize,size:size)] else { return false }
        return (!protectionActive || entry.focusRevision == (focusRevisions[id] ?? 0)) && now().timeIntervalSince(entry.captured) < cacheLifespan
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
        armExpirySweep()
    }
    func clearCachedImages() {
        focusRefreshTask?.cancel(); focusRefreshTask=nil
        expirySweepWork?.cancel(); expirySweepWork = nil
        cache.removeAll(); reclaimOnRelease.removeAll()
        content = nil; contentDate = .distantPast
        // Clear affects the refresh cache, not protected last-good image references.
        // An already submitted screenshot can finish after Clear. Retire its
        // request so that completion cannot repopulate the cleared cache.
        let retired = requests.values
        requests.removeAll(); waiting.removeAll()
        for request in retired { finishRetiredRequest(request) }
    }
    func handleMemoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
        releaseUnusedImages()
        guard event.contains(.critical) else { return }
        content = nil; contentDate = .distantPast
        protectedPreviews = protectedPreviews.filter { id, _ in
            displayedThumbnails.contains(id) || protections.values.contains { $0.id == id }
        }
        armExpirySweep()
    }
    func releaseUnusedImages() {
        let protected = Set(protections.values)
        reclaimOnRelease.formUnion(protected)
        cache = cache.filter { protected.contains($0.key) }
        content = nil; contentDate = .distantPast
        trimCache()
    }
    func purgeExpiredCache() {
        let currentTime = now()
        if cacheLifespan > 0 {
            let activeProtected = Set(protections.values)
            cache = cache.filter { key, entry in
                activeProtected.contains(key) || currentTime.timeIntervalSince(entry.captured) < cacheLifespan
            }
        }
        let contentTTL = max(5.0, cacheLifespan)
        if content != nil && currentTime.timeIntervalSince(contentDate) >= contentTTL {
            content = nil; contentDate = .distantPast
        }
        armExpirySweep()
    }
    private func armExpirySweep() {
        expirySweepWork?.cancel()
        expirySweepWork = nil
        let currentTime = now()
        var nextDeadline: Date?
        if cacheLifespan > 0, !cache.isEmpty {
            let activeProtected = Set(protections.values)
            let earliestCaptured = cache.filter { !activeProtected.contains($0.key) }.values.map(\.captured).min()
            if let earliestCaptured {
                nextDeadline = earliestCaptured.addingTimeInterval(cacheLifespan)
            }
        }
        if content != nil {
            let contentExpiry = contentDate.addingTimeInterval(max(5.0, cacheLifespan))
            nextDeadline = nextDeadline.map { min($0, contentExpiry) } ?? contentExpiry
        }
        guard let nextDeadline else { return }
        let delay = max(0.05, nextDeadline.timeIntervalSince(currentTime))
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.expirySweepWork = nil
                self.purgeExpiredCache()
            }
        }
        expirySweepWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    func capture(_ id: WindowIdentity, fresh: Bool = false, quality: PreviewCaptureQuality? = nil,
                 fullSize: Bool = false, allowStale: Bool = true, size: CGSize? = nil) async -> NSImage? {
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
                let request = requests[key] ?? Request(key)
                if requests[key] == nil {
                    // Cancelled/retired requests leave waiting immediately. When
                    // genuine demand still fills the queue, prefer the newest
                    // hover over an older capture that has not been submitted.
                    if active >= 2 && waiting.count >= Self.maximumWaiting {
                        RefreshDiagnostics.shared.record("snapshot.queue-limit",fields:["pid":id.pid,"window":id.windowID])
                        retire(waiting[0])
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
                }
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
        // A timeout only completes the UI wait. An unresponsive system call
        // keeps its physical slot until its callback actually returns.
    }
    private func startWaiting() {
        while active < 2 && !waiting.isEmpty {
            let request = waiting.removeFirst()
            guard requests[request.key] === request, !request.waiters.isEmpty else { continue }
            request.running = true; active += 1
            request.task = Task { [self] in
                let guarded = protectionActive, focusRevision = focusRevisions[request.id] ?? 0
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
                if guarded && image == nil { rejected=true }
                if guarded, !request.key.fullSize, let image, requests[request.key] === request {
                    storeProtectedThumbnail(image, for: request.id)
                }
                active -= 1
                request.task = nil
                if requests[request.key] === request {
                    requests[request.key] = nil
                    request.deadline?.cancel(); request.deadline = nil
                    if rejected { rejectedWindows.insert(request.id) }
                    if image != nil { rejectedWindows.remove(request.id) }
                    // Submitted captures cannot be recalled. Keep their result for
                    // a quick return hover even if its original waiter moved away.
                    // retain() removes retired requests, so closed windows cannot
                    // be resurrected by this completion.
                    if let image, maximumCacheBytes > 0 {
                        cacheGeneration &+= 1
                        cache[request.key] = Cached(image:image,captured:now(),accessed:now(),bytes:Self.imageBytes(image),generation:cacheGeneration,guardApproved:approved,focusRevision:focusRevision)
                        if request.key.fullSize { removeSupersededFullSizes(for:request.id) }
                        trimCache()
                    }
                    let result = image
                    let waiters = request.waiters; request.waiters.removeAll()
                    for waiter in waiters.values { waiter.resume(returning:result) }
                }
                startWaiting()
            }
        }
    }
    private func nativeCapture(_ id: WindowIdentity, quality: PreviewCaptureQuality, size: CGSize?, retryMissing: Bool = true) async -> NSImage? {
        guard permitted, !Task.isCancelled else { return nil }
        let logicalSize = size ?? windowSizes[id]
        let backend = WindowSnapshotBackend.select(majorVersion:ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                                                    nativeFullscreen:nativeFullscreenWindows.contains(id))
        if backend == .skyLight {
            guard let cg = await WindowSnapshotProvider.shared.capture(id,quality:quality), !Task.isCancelled else { return nil }
            return NSImage(cgImage:cg,size:logicalSize ?? CGSize(width:cg.width,height:cg.height))
        }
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
                    case .success(let value): content = value; contentDate = now()
                    case .failure(let error):
                        RefreshDiagnostics.shared.record("snapshot.shareable-content-failed",fields:["error":error.localizedDescription])
                    }
                }
            }
        }
        guard !Task.isCancelled else { return nil }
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
        guard let cg = await WindowSnapshotCapture.capture(window:window,configuration:config,backend:backend), permitted, !Task.isCancelled else { return nil }
        armExpirySweep()
        return NSImage(cgImage:cg,size:baseLogical)
    }
    func retain(_ ids: Set<WindowIdentity>) {
        minimizedWindows.formIntersection(ids); nativeFullscreenWindows.formIntersection(ids)
        windowSizes = windowSizes.filter { ids.contains($0.key) }
        rejectedWindows.formIntersection(ids); focusedWindows.formIntersection(ids)
        displayedThumbnails.formIntersection(ids)
        focusRevisions=focusRevisions.filter { ids.contains($0.key) }
        if focusedWindows.isEmpty { focusRefreshTask?.cancel(); focusRefreshTask=nil }
        cache = cache.filter { ids.contains($0.key.id) }
        protectedPreviews = protectedPreviews.filter { ids.contains($0.key) }
        protections = protections.filter { ids.contains($0.value.id) }
        reclaimOnRelease = reclaimOnRelease.filter { ids.contains($0.id) }
        armExpirySweep()
        for (key,request) in requests where !ids.contains(key.id) {
            requests[key] = nil
            finishRetiredRequest(request)
        }
        waiting.removeAll { requests[$0.key] !== $0 }
    }
}
