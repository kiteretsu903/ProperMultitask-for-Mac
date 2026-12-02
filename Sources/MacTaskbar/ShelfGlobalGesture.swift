import AppKit
import ApplicationServices

@MainActor final class ShelfGlobalGesture {
    let source: any ShelfTrackpadInputProviding
    private let eventTap: any ShelfGestureCapture
    private let desktop: any ShelfDesktopMonitoring
    private let readSystemSettings: () -> ShelfGestureSystemSettings
    private var lastSettingsRead = 0.0
    private(set) var systemSettings = ShelfGestureSystemSettings(launchpad:nil,showDesktop:nil)
    var desktopMode: ShelfDesktopMode { desktop.mode }
    var needsAttention: Bool { !registered || deviceCount == 0 || systemSettings.openingConflict || systemSettings.openingUnknown || desktop.mode != .normal }
    private var monitor: (any ShelfGestureDeviceMonitor)?
    private let permission: () -> Bool
    private let makeMonitor: (@escaping () -> Void) -> any ShelfGestureDeviceMonitor
    private var requested = false
    private var paused = false
    private var pendingAction: (direction:ShelfPinchDirection,token:UInt,time:Double)?
    private var actionDeadline: DispatchWorkItem?
    private(set) var status = "Off"
    private(set) var registered = false
    var deviceCount: Int { source.deviceCount }
    var trigger: ((ShelfPinchDirection) -> Void)?
    var progress: ((ShelfPinchSnapshot) -> Void)?
    private var activeProgress: ShelfPinchSnapshot?
    private var finishedProgressToken: UInt?
    private var settlingProgress: ShelfPinchSnapshot?
    private var latestCaptureDecision: (token:UInt,decision:ShelfPinchCapture.Decision,time:TimeInterval)?
    private var presentationConfirmation: (token:UInt,time:TimeInterval)?

    var changed: (() -> Void)?
    var diagnostic: ((String,[String:Any]) -> Void)?
    init(source: (any ShelfTrackpadInputProviding)? = nil, capture: (any ShelfGestureCapture)? = nil,
         desktop: (any ShelfDesktopMonitoring)? = nil,
         systemSettings: @escaping () -> ShelfGestureSystemSettings = { .read() },
         permission: @escaping () -> Bool = { AXIsProcessTrusted() },
         makeMonitor: @escaping (@escaping () -> Void) -> any ShelfGestureDeviceMonitor = { ShelfTrackpadMonitor(changed:$0) }) {
        let input = source ?? ShelfTrackpadSource()
        self.source = input; eventTap = capture ?? ShelfPinchEventTap(source:input)
        self.desktop = desktop ?? ShelfDesktopObserver(); readSystemSettings = systemSettings
        self.permission = permission; self.makeMonitor = makeMonitor
        self.desktop.changed = { [weak self] in self?.refreshEligibility() }
        eventTap.decisionChanged = { [weak self] decision, token in
            guard let self else { return }
            if self.latestCaptureDecision?.token != token || self.latestCaptureDecision?.decision != decision {
                self.latestCaptureDecision = (token,decision,ProcessInfo.processInfo.systemUptime)
                self.diagnostic?("gestureOwnershipDecision",["token":token,"decision":String(describing:decision)])
            }
            if decision == .pass, self.systemSettings.showDesktop != false,
               self.source.snapshot().token == token, self.source.snapshot().direction == .outward {
                self.desktop.noteSystemSpread()
            }
            if decision == .own, self.progress != nil {
                let sample = self.source.snapshot(), queued = ProcessInfo.processInfo.systemUptime
                guard sample.token == token else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if self.latestCaptureDecision?.token == token, self.latestCaptureDecision?.decision == .pass { return }
                    let current = self.source.snapshot()
                    // Keep a captured terminal after native retirement; otherwise
                    // initialize from the newest same-token pose at handoff.
                    let newest = sample.phase != .ended && current.token == token && current.direction != nil ? current : sample
                    self.receiveProgress(newest,queued:queued,ownershipGranted:true)
                }
            } else if decision == .pass, self.activeProgress?.token == token || self.settlingProgress?.token == token { self.abortProgress() }
            guard self.pendingAction?.token == token else { return }
            if decision == .own { self.deliverPending(requireOwnership:true) }
            else if decision == .pass { self.clearPending() }
        }
        let mailbox = ShelfGestureMailbox()
        mailbox.deliver = { [weak self] sample, queued in self?.receiveProgress(sample,queued:queued) }
        input.update = { sample in mailbox.publish(sample) }
        input.action = { [weak self] direction, token in
            let scheduled = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async { [weak self] in
                guard let self, self.progress == nil, self.registered, self.directionAllowed(direction), self.source.accepts(token),
                      ProcessInfo.processInfo.systemUptime-scheduled < 0.4 else { return }
                self.clearPending(); self.pendingAction = (direction,token,scheduled)
                if self.eventTap.owns(token) { self.deliverPending(requireOwnership:true); return }
                // Only an explicitly disabled system action permits raw-only
                // input. Enabled or unknown actions require matching ownership;
                // inward and outward Dock settings are independent.
                let work = DispatchWorkItem { [weak self] in self?.deliverPending(requireOwnership:false) }
                self.actionDeadline = work
                DispatchQueue.main.asyncAfter(deadline:.now()+0.22,execute:work)
            }
        }
    }
    private func receiveProgress(_ sample: ShelfPinchSnapshot, queued: Double, ownershipGranted: Bool = false) {
        guard let progress, let direction = sample.direction else { return }
        if sample.phase == .cancelled {
            if activeProgress?.token == sample.token || settlingProgress?.token == sample.token { abortProgress() }; return
        }
        guard sample.token != finishedProgressToken else { return }
        if let previous = activeProgress, sample.isOlderTracking(than:previous) { return }
        if sample.phase == .ended, activeProgress?.token == sample.token {
            diagnostic?("gestureProgressAccepted",["token":sample.token,"phase":"ended","queued":queued,
                                                    "hardwareTime":sample.inputTime ?? -1,"inputReceivedAt":sample.receivedTime ?? -1])
            activeProgress = nil; settlingProgress = sample; finishedProgressToken = sample.token
            if !eventTap.owns(sample.token) { source.finishCapture(sample.token) }
            progress(sample); return
        }
        guard registered, eventTap.active, source.accepts(sample.token), directionAllowed(direction), sample.ownsGesture,
              ProcessInfo.processInfo.systemUptime-queued < 0.4,
              ownershipGranted || eventTap.owns(sample.token) || (systemSettings.allowsRawFallback(direction) && eventTap.allowsRawFallback(direction)) else { return }
        if let old = activeProgress, old.token != sample.token { abortProgress() }
        if let old = settlingProgress, old.token != sample.token {
            // A fresh pinch can take over the displayed pose from an in-flight
            // release if it starts on the side that release is settling to.
            guard (direction == .outward) == old.releasesVisible else { return }
            settlingProgress = nil
        }
        if activeProgress == sample { return }
        if activeProgress?.token != sample.token, sample.phase == .tracking {
            let capture = latestCaptureDecision
            let now = ProcessInfo.processInfo.systemUptime
            presentationConfirmation = (sample.token,capture?.token == sample.token && capture?.decision == .own
                ? capture?.time ?? now : now)
        }
        if activeProgress?.token != sample.token || sample.phase == .ended {
            diagnostic?("gestureProgressAccepted",["token":sample.token,"phase":String(describing:sample.phase),
                                                    "queued":queued,"hardwareTime":sample.inputTime ?? -1,
                                                    "inputReceivedAt":sample.receivedTime ?? -1])
        }
        activeProgress = sample.phase == .tracking ? sample : nil
        if sample.phase == .ended { settlingProgress = sample; finishedProgressToken = sample.token }
        progress(sample)
        if sample.phase == .ended, !eventTap.owns(sample.token) { source.finishCapture(sample.token) }
    }
    /// Refresh a pose already admitted by this service, without consuming a
    /// terminal or changing capture ownership while AppKit prepares its window.
    func latestAuthorizedPose(for admitted: ShelfPinchSnapshot) -> ShelfPinchSnapshot? {
        authorizedDisplayInput(for:admitted,includeHistory:false)?.pose
    }

    func firstDisplayInput(for admitted: ShelfPinchSnapshot) -> ShelfPinchFirstDisplayInput? {
        authorizedDisplayInput(for:admitted,includeHistory:true)
    }

    private func authorizedDisplayInput(for admitted: ShelfPinchSnapshot, includeHistory: Bool) -> ShelfPinchFirstDisplayInput? {
        guard let direction = admitted.direction, registered, eventTap.active,
              directionAllowed(direction), source.accepts(admitted.token),
              !(latestCaptureDecision?.token == admitted.token && latestCaptureDecision?.decision == .pass),
              eventTap.owns(admitted.token)
                || (latestCaptureDecision?.token == admitted.token && latestCaptureDecision?.decision == .own)
                || (systemSettings.allowsRawFallback(direction) && eventTap.allowsRawFallback(direction)) else { return nil }
        let (current,samples) = includeHistory ? source.presentationSnapshotWithTrackingSamples() : (source.presentationSnapshot(),[])
        guard current.token == admitted.token, current.direction == direction,
              current.phase != .cancelled, current.ownsGesture,
              current.amount.isFinite, current.velocity.isFinite,
              current.rawAmount?.isFinite != false, current.rawVelocity?.isFinite != false,
              current.inputTime?.isFinite != false, current.receivedTime?.isFinite != false,
              current.terminalReceivedTime?.isFinite != false else { return nil }
        let received = current.phase == .ended ? current.terminalReceivedTime ?? current.receivedTime : current.receivedTime
        guard let received, received.isFinite else { return nil }
        let age = ProcessInfo.processInfo.systemUptime-received
        guard age >= 0, age < 0.4 else { return nil }
        if let time = current.inputTime, let old = admitted.inputTime, time < old { return (admitted,nil) }
        if current.inputTime == nil || admitted.inputTime == nil,
           let time = current.receivedTime, let old = admitted.receivedTime, time < old { return (admitted,nil) }
        if !samples.isEmpty, let confirmation = presentationConfirmation, confirmation.token == current.token {
            return (current,.init(confirmedAt:confirmation.time,samples:samples))
        }
        return (current,nil)
    }

    private func abortProgress() {
        guard var sample = activeProgress ?? settlingProgress else { return }; activeProgress = nil; settlingProgress = nil; finishedProgressToken = sample.token
        sample.phase = .cancelled; progress?(sample)
    }
    private func clearPending() { actionDeadline?.cancel(); actionDeadline = nil; pendingAction = nil }
    private func deliverPending(requireOwnership: Bool) {
        guard let pending = pendingAction else { return }
        guard registered, eventTap.active, directionAllowed(pending.direction), source.accepts(pending.token),
              ProcessInfo.processInfo.systemUptime-pending.time < 0.5,
              (eventTap.owns(pending.token) || (!requireOwnership && systemSettings.allowsRawFallback(pending.direction) && eventTap.allowsRawFallback(pending.direction))) else { clearPending(); return }
        if !eventTap.owns(pending.token) { source.finishCapture(pending.token) }
        clearPending(); trigger?(pending.direction)
    }
    func configure(enabled: Bool, paused: Bool = false) {
        if requested == enabled, self.paused == paused, (!enabled || paused || registered) { return }
        stop(); requested = enabled; self.paused = paused
        guard enabled else { changed?(); return }
        guard !paused else { status = "Paused"; changed?(); return }
        guard permission() else { status = "Accessibility permission required."; changed?(); return }
        systemSettings = readSystemSettings(); lastSettingsRead = ProcessInfo.processInfo.systemUptime
        _ = desktop.start(); refreshEligibility()
        guard eventTap.start() else { status = "System gesture capture unavailable. Check Accessibility permission, then retry."; changed?(); return }
        eventTap.failed = { [weak self] in
            guard let self else { return }; self.abortProgress(); self.clearPending(); self.source.stop(); self.desktop.stop(); self.registered = false
            self.status = "Gesture capture stopped. Retry to reconnect."; self.changed?()
        }
        guard source.start() else { eventTap.stop(); status = "Trackpad input unavailable on this Mac."; changed?(); return }
        let monitor = makeMonitor { [weak self] in self?.restartDevices() }
        guard monitor.start() else { source.stop(); eventTap.stop(); status = "Trackpad device monitoring unavailable."; changed?(); return }
        self.monitor = monitor; registered = true; refreshEligibility()
    }
    private func restartDevices() {
        guard requested, !paused, registered else { return }
        abortProgress(); clearPending(); source.stop()
        // Keep the active tap across device enumeration so the tail of an
        // already-owned native pinch cannot leak to Dock during hotplug.
        guard permission(), eventTap.active, source.start() else {
            source.stop(); eventTap.stop(); registered = false; status = "Trackpad input disconnected. Retry to reconnect."; changed?(); return
        }
        refreshEligibility()
    }
    func checkPermission() {
        guard requested, !paused, registered else { return }
        desktop.check()
        if ProcessInfo.processInfo.systemUptime-lastSettingsRead >= 1 { refreshSystemSettings() }
        if !permission() || !eventTap.active {
            abortProgress(); clearPending(); source.stop(); eventTap.stop(); desktop.stop(); registered = false; status = "Gesture capture stopped. Check Accessibility permission, then retry."; changed?()
        }
    }
    func updateVisible(_ visible: Bool) { source.updateVisible(visible) }
    func completePresentation(_ token: UInt) {
        // A deferred tracking gesture can expire before its terminal reaches
        // the main queue. Retire this presentation without resetting contacts.
        if activeProgress?.token == token {
            activeProgress = nil; finishedProgressToken = token; source.finishCapture(token)
        }
        if settlingProgress?.token == token { settlingProgress = nil }
    }
    func invalidateSession() { abortProgress(); eventTap.invalidateSession() }
    func stop() {
        latestCaptureDecision = nil
        abortProgress(); clearPending(); monitor?.stop(); monitor = nil
        source.stop(); eventTap.stop(); desktop.stop(); registered = false; status = "Off"
    }
    func refreshSystemSettings() {
        lastSettingsRead = ProcessInfo.processInfo.systemUptime
        let value = readSystemSettings()
        if value != systemSettings { systemSettings = value; refreshEligibility() }
        desktop.check()
    }
    private func directionAllowed(_ direction: ShelfPinchDirection) -> Bool {
        // System settings are advisory. Actual event ownership decides whether
        // we can open without also triggering the native system action.
        desktop.mode == .normal
    }
    private func refreshEligibility() {
        if let sample = activeProgress, let direction = sample.direction, !directionAllowed(direction) { abortProgress() }
        source.updateEligibility(inward:directionAllowed(.inward),outward:directionAllowed(.outward))
        if let sample = activeProgress ?? settlingProgress,
           (sample.phase == .tracking && !source.accepts(sample.token)) || !directionAllowed(sample.direction ?? .inward) { abortProgress() }
        if let action = pendingAction, !directionAllowed(action.direction) { clearPending() }
        guard registered else { return }
        updateStatus(); changed?()
    }
    private func updateStatus() {
        if source.deviceCount == 0 { status = "Waiting for a trackpad…" }
        else if desktop.mode == .showDesktop { status = "System Show Desktop is active — pinch in restores your windows." }
        else if desktop.mode == .missionControl { status = "Paused while Mission Control is active." }
        else if desktop.mode == .unknown { status = "Waiting for a normal application window. Desktop state is uncertain, so the system keeps the gesture." }
        else if systemSettings.openingConflict { status = "Ready — system \(systemSettings.openingName!) pinch is on. Turn it off in Trackpad Settings to avoid conflicts. Only captured gestures open App Panel." }
        else if systemSettings.openingUnknown { status = "Ready — system \(systemSettings.openingName!) pinch setting is unknown. Only captured gestures open App Panel." }
        else { status = "Ready — pinch in to open, spread out to close." }
    }
}

/// Keep only the newest pose per session, preserving terminals across a quick
/// next gesture. The queue stays bounded if the main thread is busy.
final class ShelfGestureMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [(ShelfPinchSnapshot,Double)] = []
    private var scheduled = false
    var deliver: (@MainActor (ShelfPinchSnapshot,Double) -> Void)?
    func publish(_ sample: ShelfPinchSnapshot) {
        lock.lock()
        if let last = pending.last?.0, last.token == sample.token {
            // A late publication from an unlocked raw callback cannot replace
            // an already queued release or cancellation with an older pose.
            if last.phase == .cancelled || (last.phase == .ended && sample.phase != .cancelled) { lock.unlock(); return }
            if sample.isOlderTracking(than:last) { lock.unlock(); return }
            pending.removeLast()
        }
        pending.append((sample,ProcessInfo.processInfo.systemUptime))
        if pending.count > 4 { pending.removeFirst() }
        let submit = !scheduled; scheduled = true; lock.unlock()
        guard submit else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock(); let values = self.pending; self.pending = []; self.scheduled = false; self.lock.unlock()
            MainActor.assumeIsolated { for (sample,time) in values { self.deliver?(sample,time) } }
        }
    }
}
