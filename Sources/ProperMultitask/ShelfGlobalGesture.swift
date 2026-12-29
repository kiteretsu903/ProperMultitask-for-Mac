import AppKit
import ApplicationServices
import TaskbarCore

enum GestureSettingsFeedback: Equatable {
    case none
    case note(String)
    case warning(String)

    func summary(enabled: Bool) -> String {
        if case .warning(let message) = self { return message }
        return enabled ? L10n.tr("Enabled") : L10n.tr("Off")
    }

    var isWarning: Bool {
        if case .warning = self { return true }
        return false
    }
}

@MainActor final class ShelfGlobalGesture {
    let source: any ShelfTrackpadInputProviding
    private let eventTap: any ShelfGestureCapture
    private let desktop: any ShelfDesktopMonitoring
    var desktopMode: ShelfDesktopMode { desktop.mode }
    var settingsFeedback: GestureSettingsFeedback {
        guard requested, !paused else { return .none }
        if !registered { return .warning(status) }
        return deviceCount == 0 ? .note(status) : .none
    }
    private var monitor: (any ShelfGestureDeviceMonitor)?
    private let permission: () -> Bool
    private let makeMonitor: (@escaping () -> Void) -> any ShelfGestureDeviceMonitor
    private var requested = false
    private(set) var paused = false
    private var portalVisible = false
    private var gestureOpeningActive = false
    private let targetDisplayLock = NSLock()
    private nonisolated(unsafe) var targetDisplayMode: ShelfGestureDisplay = .pointer
    private nonisolated(unsafe) var targetVisibleDisplayID: CGDirectDisplayID?
    private(set) var status = L10n.tr("Off")
    private(set) var registered = false
    private(set) var captureFailed = false
    private(set) var awaitingPermission = false
    var deviceCount: Int { source.deviceCount }
    var progress: ((ShelfPinchSnapshot) -> Void)?
    private var activeProgress: ShelfPinchSnapshot?
    private var finishedProgressToken: UInt?
    private var settlingProgress: ShelfPinchSnapshot?
    private var latestCaptureDecision: (token: UInt, decision: ShelfPinchCapture.Decision, time: TimeInterval)?
    private var presentationConfirmation: (token: UInt, time: TimeInterval)?

    var changed: (() -> Void)?
    var diagnostic: ((String, [String: Any]) -> Void)?

    init(
        source: (any ShelfTrackpadInputProviding)? = nil,
        capture: (any ShelfGestureCapture)? = nil,
        desktop: (any ShelfDesktopMonitoring)? = nil,
        permission: @escaping () -> Bool = { WindowControlPermission.granted },
        makeMonitor: @escaping (@escaping () -> Void) -> any ShelfGestureDeviceMonitor = { ShelfTrackpadMonitor(changed: $0) }
    ) {
        let input = source ?? ShelfTrackpadSource()
        let desktopMonitor = desktop ?? ShelfDesktopObserver()
        let allowInterception: @Sendable () -> Bool = { [weak desktopMonitor] in
            desktopMonitor?.allowsInterception() ?? true
        }
        input.desktopAllowsInterception = allowInterception
        self.source = input
        self.eventTap = capture ?? ShelfPinchEventTap(source: input, desktopAllowsInterception: allowInterception)
        self.desktop = desktopMonitor
        self.permission = permission
        self.makeMonitor = makeMonitor
        self.desktop.setTargetDisplay { [weak self] in
            self?.resolvedTargetDisplayID()
        }
        self.desktop.changed = { [weak self] in self?.refreshEligibility() }
        eventTap.decisionChanged = { [weak self] decision, token in
            guard let self else { return }
            if self.latestCaptureDecision?.token != token || self.latestCaptureDecision?.decision != decision {
                self.latestCaptureDecision = (token, decision, ProcessInfo.processInfo.systemUptime)
                self.diagnostic?("gestureOwnershipDecision", ["token": token, "decision": String(describing: decision)])
            }
            if decision == .own, self.progress != nil, self.activeProgress?.token != token {
                let sample = self.source.snapshot(), queued = ProcessInfo.processInfo.systemUptime
                if sample.token == token, sample.direction != nil {
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        if self.latestCaptureDecision?.token == token, self.latestCaptureDecision?.decision == .pass { return }
                        let current = self.source.snapshot()
                        let newest = sample.phase != .ended && current.token == token && current.direction != nil ? current : sample
                        self.receiveProgress(newest, queued: queued)
                    }
                }
            } else if decision == .pass, self.activeProgress?.token == token || self.settlingProgress?.token == token {
                self.abortProgress()
            }
        }
        let mailbox = ShelfGestureMailbox()
        mailbox.deliver = { [weak self] sample, queued in self?.receiveProgress(sample, queued: queued) }
        input.update = { sample in mailbox.publish(sample) }
    }

    private nonisolated func resolvedTargetDisplayID() -> CGDirectDisplayID? {
        targetDisplayLock.withLock {
            if let visibleID = targetVisibleDisplayID { return visibleID }
            return targetDisplayMode == .main ? CGMainDisplayID() : nil
        }
    }

    private func receiveProgress(_ sample: ShelfPinchSnapshot, queued: Double) {
        guard let progress, let direction = sample.direction else { return }
        if sample.phase == .cancelled {
            if activeProgress?.token == sample.token || settlingProgress?.token == sample.token { abortProgress() }
            return
        }
        guard sample.token != finishedProgressToken else { return }
        if let previous = activeProgress, sample.isOlderTracking(than: previous) { return }
        if sample.phase == .ended, activeProgress?.token == sample.token {
            diagnostic?("gestureProgressAccepted", [
                "token": sample.token,
                "phase": "ended",
                "queued": queued,
                "hardwareTime": sample.inputTime ?? -1,
                "inputReceivedAt": sample.receivedTime ?? -1,
            ])
            activeProgress = nil
            settlingProgress = sample
            finishedProgressToken = sample.token
            if direction == .inward && sample.releasesVisible {
                gestureOpeningActive = true
                syncPanelActive()
            } else if !portalVisible {
                gestureOpeningActive = false
                syncPanelActive()
            }
            source.finishCapture(sample.token)
            progress(sample)
            return
        }
        if desktop.mode != .normal { desktop.check() }
        let tapOwnsToken = latestCaptureDecision?.token == sample.token && latestCaptureDecision?.decision == .own
        let tapPassedToken = latestCaptureDecision?.token == sample.token && latestCaptureDecision?.decision == .pass
        guard registered, eventTap.active, source.accepts(sample.token), directionAllowed(), sample.ownsGesture,
              !tapPassedToken,
              (!sample.awaitingSwipeArbitration || tapOwnsToken),
              ProcessInfo.processInfo.systemUptime - queued < 0.4 else { return }
        if let old = activeProgress, old.token != sample.token { abortProgress() }
        if let old = settlingProgress, old.token != sample.token {
            // A fresh pinch can take over the displayed pose from an in-flight
            // release if it starts on the side that release is settling to.
            guard (direction == .outward) == old.releasesVisible else { return }
            settlingProgress = nil
        }
        if activeProgress == sample { return }
        if direction == .inward, sample.phase == .tracking || sample.releasesVisible {
            gestureOpeningActive = true
            syncPanelActive()
        }
        if activeProgress?.token != sample.token, sample.phase == .tracking {
            let capture = latestCaptureDecision
            let now = ProcessInfo.processInfo.systemUptime
            presentationConfirmation = (sample.token, capture?.token == sample.token && capture?.decision == .own
                ? capture?.time ?? now : now)
        }
        if activeProgress?.token != sample.token || sample.phase == .ended {
            diagnostic?("gestureProgressAccepted", [
                "token": sample.token,
                "phase": String(describing: sample.phase),
                "queued": queued,
                "hardwareTime": sample.inputTime ?? -1,
                "inputReceivedAt": sample.receivedTime ?? -1,
            ])
        }
        activeProgress = sample.phase == .tracking ? sample : nil
        if sample.phase == .ended { settlingProgress = sample; finishedProgressToken = sample.token }
        progress(sample)
        if sample.phase == .ended { source.finishCapture(sample.token) }
    }

    /// Refresh a pose already admitted by this service, without consuming a
    /// terminal or changing capture ownership while AppKit prepares its window.
    func latestAuthorizedPose(for admitted: ShelfPinchSnapshot) -> ShelfPinchSnapshot? {
        authorizedDisplayInput(for: admitted, includeHistory: false)?.pose
    }

    func firstDisplayInput(for admitted: ShelfPinchSnapshot) -> ShelfPinchFirstDisplayInput? {
        authorizedDisplayInput(for: admitted, includeHistory: true)
    }

    private func authorizedDisplayInput(for admitted: ShelfPinchSnapshot, includeHistory: Bool) -> ShelfPinchFirstDisplayInput? {
        guard let direction = admitted.direction, registered, eventTap.active,
              directionAllowed(), source.accepts(admitted.token),
              !(latestCaptureDecision?.token == admitted.token && latestCaptureDecision?.decision == .pass) else { return nil }
        let (current, samples) = includeHistory ? source.presentationSnapshotWithTrackingSamples() : (source.presentationSnapshot(), [])
        guard current.token == admitted.token, current.direction == direction,
              current.phase != .cancelled, current.ownsGesture else { return nil }
        let received = current.phase == .ended ? current.terminalReceivedTime ?? current.receivedTime : current.receivedTime
        guard let received else { return nil }
        let age = ProcessInfo.processInfo.systemUptime - received
        guard age >= 0, age < 0.4 else { return nil }
        if let time = current.inputTime, let old = admitted.inputTime, time < old { return (admitted, nil) }
        if current.inputTime == nil || admitted.inputTime == nil,
           let time = current.receivedTime, let old = admitted.receivedTime, time < old { return (admitted, nil) }
        if !samples.isEmpty, let confirmation = presentationConfirmation, confirmation.token == current.token {
            return (current, .init(confirmedAt: confirmation.time, samples: samples))
        }
        return (current, nil)
    }

    private func abortProgress() {
        guard var sample = activeProgress ?? settlingProgress else { return }
        activeProgress = nil
        settlingProgress = nil
        finishedProgressToken = sample.token
        if !portalVisible {
            gestureOpeningActive = false
            syncPanelActive()
        }
        sample.phase = .cancelled
        progress?(sample)
    }

    func configure(enabled: Bool, paused: Bool = false) {
        if requested == enabled, self.paused == paused, (!enabled || paused || registered) { return }
        stop(); requested = enabled; self.paused = paused
        guard enabled else { changed?(); return }
        guard !paused else { status = L10n.tr("Paused"); changed?(); return }
        guard permission() else { awaitingPermission = true; status = L10n.fmt("%@ permission required.", WindowControlPermission.name); changed?(); return }
        _ = desktop.start(); refreshEligibility()
        guard eventTap.start() else { desktop.stop(); captureFailed = true; status = L10n.tr("Gesture capture unavailable."); changed?(); return }
        eventTap.failed = { [weak self] in
            guard let self else { return }
            self.teardownRuntime()
            if !self.permission() {
                self.awaitingPermission = true
                self.status = L10n.fmt("%@ permission required.", WindowControlPermission.name)
            } else {
                self.captureFailed = true
                self.status = L10n.tr("Gesture capture stopped.")
            }
            self.changed?()
        }
        guard source.start() else { eventTap.stop(); desktop.stop(); status = L10n.tr("No trackpad found."); changed?(); return }
        let monitor = makeMonitor { [weak self] in self?.restartDevices() }
        guard monitor.start() else { source.stop(); eventTap.stop(); desktop.stop(); captureFailed = true; status = L10n.tr("Trackpad monitoring unavailable."); changed?(); return }
        self.monitor = monitor; registered = true; syncPanelActive(); refreshEligibility()
    }

    func refreshDevicesIfMissing() {
        guard requested, !paused, registered, deviceCount == 0 else { return }
        restartDevices()
    }

    private func restartDevices() {
        guard requested, !paused, registered else { return }
        abortProgress(); source.stop()
        guard permission() else {
            teardownRuntime(); awaitingPermission = true
            status = L10n.fmt("%@ permission required.", WindowControlPermission.name); changed?(); return
        }
        // Keep the active tap across device enumeration so the tail of an
        // already-owned native pinch cannot leak to Dock during hotplug.
        guard eventTap.recover(), source.start() else {
            teardownRuntime(); captureFailed = true
            status = L10n.tr("Trackpad disconnected."); changed?(); return
        }
        syncPanelActive()
        refreshEligibility()
    }

    func checkPermission() {
        guard requested, !paused, registered else { return }
        desktop.check()
        guard permission() else {
            teardownRuntime(); awaitingPermission = true
            status = L10n.fmt("%@ permission required.", WindowControlPermission.name); changed?(); return
        }
        if !eventTap.recover() {
            teardownRuntime(); captureFailed = true
            status = L10n.tr("Gesture capture stopped."); changed?()
        }
    }

    func updateDisplayMode(_ mode: ShelfGestureDisplay) {
        targetDisplayLock.withLock { targetDisplayMode = mode }
    }

    func updateVisible(_ visible: Bool, displayID: CGDirectDisplayID? = nil) {
        portalVisible = visible
        targetDisplayLock.withLock { targetVisibleDisplayID = visible ? displayID : nil }
        if !visible, activeProgress?.direction != .inward {
            gestureOpeningActive = false
        }
        syncPanelActive()
    }

    func completePresentation(_ token: UInt) {
        // A deferred tracking gesture can expire before its terminal reaches
        // the main queue. Retire this presentation without resetting contacts.
        if activeProgress?.token == token {
            activeProgress = nil; finishedProgressToken = token; source.finishCapture(token)
        }
        if settlingProgress?.token == token { settlingProgress = nil }
        if !portalVisible {
            gestureOpeningActive = false
            syncPanelActive()
        }
    }

    func invalidateSession() {
        abortProgress()
        eventTap.invalidateSession()
    }

    private func syncPanelActive() {
        let active = portalVisible || gestureOpeningActive
        source.updateVisible(active)
        eventTap.updatePanelActive(active)
    }

    private func teardownRuntime() {
        abortProgress(); monitor?.stop(); monitor = nil
        source.stop(); eventTap.stop(); desktop.stop(); registered = false
        gestureOpeningActive = false
        syncPanelActive()
    }

    func stop() {
        latestCaptureDecision = nil; captureFailed = false; awaitingPermission = false; requested = false; paused = false
        teardownRuntime(); status = L10n.tr("Off")
    }

    private func directionAllowed() -> Bool {
        desktop.mode == .normal
    }

    private func refreshEligibility() {
        source.updateEligibility(inward: true, outward: true)
        if let sample = activeProgress ?? settlingProgress,
           (sample.phase == .tracking && !source.accepts(sample.token)) || !directionAllowed() { abortProgress() }
        guard registered else { return }
        updateStatus(); changed?()
    }

    private func updateStatus() {
        if source.deviceCount == 0 { status = L10n.tr("No trackpad connected") }
        else if desktop.mode == .showDesktop { status = L10n.tr("Paused during Show Desktop") }
        else if desktop.mode == .missionControl { status = L10n.tr("Paused during Mission Control") }
        else if desktop.mode == .unknown { status = L10n.tr("Waiting for desktop state") }
        else { status = L10n.tr("Ready") }
    }
}

/// Keep only the newest pose per session, preserving terminals across a quick
/// next gesture. The queue stays bounded if the main thread is busy.
final class ShelfGestureMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [(ShelfPinchSnapshot, Double)] = []
    private var scheduled = false
    var deliver: (@MainActor (ShelfPinchSnapshot, Double) -> Void)?

    func publish(_ sample: ShelfPinchSnapshot) {
        lock.lock()
        if let last = pending.last?.0, last.token == sample.token {
            // A late publication from an unlocked raw callback cannot replace
            // an already queued release or cancellation with an older pose.
            if last.phase == .cancelled || (last.phase == .ended && sample.phase != .cancelled) { lock.unlock(); return }
            if sample.isOlderTracking(than: last) { lock.unlock(); return }
            pending.removeLast()
        }
        pending.append((sample, ProcessInfo.processInfo.systemUptime))
        if pending.count > 4 { pending.removeFirst() }
        let submit = !scheduled; scheduled = true; lock.unlock()
        guard submit else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock(); let values = self.pending; self.pending = []; self.scheduled = false; self.lock.unlock()
            MainActor.assumeIsolated { for (sample, time) in values { self.deliver?(sample, time) } }
        }
    }
}
