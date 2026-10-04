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
    var needsAttention: Bool { !registered || deviceCount == 0 || systemSettings.launchpad != false || desktop.mode != .normal }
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
    var changed: (() -> Void)?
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
            if decision == .pass, self.systemSettings.showDesktop != false,
               self.source.snapshot().token == token, self.source.snapshot().direction == .outward {
                self.desktop.noteSystemSpread()
            }
            guard self.pendingAction?.token == token else { return }
            if decision == .own { self.deliverPending(requireOwnership:true) }
            else if decision == .pass { self.clearPending() }
        }
        input.action = { [weak self] direction, token in
            let scheduled = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async { [weak self] in
                guard let self, self.registered, self.directionAllowed(direction), self.source.accepts(token),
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
    private func clearPending() { actionDeadline?.cancel(); actionDeadline = nil; pendingAction = nil }
    private func deliverPending(requireOwnership: Bool) {
        guard let pending = pendingAction else { return }
        guard registered, eventTap.active, directionAllowed(pending.direction), source.accepts(pending.token),
              ProcessInfo.processInfo.systemUptime-pending.time < 0.5,
              (eventTap.owns(pending.token) || (!requireOwnership && eventTap.allowsRawFallback(pending.direction))) else { clearPending(); return }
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
            guard let self else { return }; self.clearPending(); self.source.stop(); self.desktop.stop(); self.registered = false
            self.status = "Gesture capture stopped. Retry to reconnect."; self.changed?()
        }
        guard source.start() else { eventTap.stop(); status = "Trackpad input unavailable on this Mac."; changed?(); return }
        let monitor = makeMonitor { [weak self] in self?.restartDevices() }
        guard monitor.start() else { source.stop(); eventTap.stop(); status = "Trackpad device monitoring unavailable."; changed?(); return }
        self.monitor = monitor; registered = true; refreshEligibility()
    }
    private func restartDevices() {
        guard requested, !paused, registered else { return }
        clearPending(); source.stop()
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
            clearPending(); source.stop(); eventTap.stop(); desktop.stop(); registered = false; status = "Gesture capture stopped. Check Accessibility permission, then retry."; changed?()
        }
    }
    func updateVisible(_ visible: Bool) { source.updateVisible(visible) }
    func invalidateSession() { eventTap.invalidateSession() }
    func stop() {
        clearPending(); monitor?.stop(); monitor = nil
        source.stop(); eventTap.stop(); desktop.stop(); registered = false; status = "Off"
    }
    func refreshSystemSettings() {
        lastSettingsRead = ProcessInfo.processInfo.systemUptime
        let value = readSystemSettings()
        if value != systemSettings { systemSettings = value; refreshEligibility() }
        desktop.check()
    }
    private func directionAllowed(_ direction: ShelfPinchDirection) -> Bool {
        desktop.mode == .normal && (direction == .outward || systemSettings.launchpad == false)
    }
    private func refreshEligibility() {
        source.updateEligibility(inward:directionAllowed(.inward),outward:directionAllowed(.outward))
        if let action = pendingAction, !directionAllowed(action.direction) { clearPending() }
        guard registered else { return }
        updateStatus(); changed?()
    }
    private func updateStatus() {
        if source.deviceCount == 0 { status = "Waiting for a trackpad…" }
        else if desktop.mode == .showDesktop { status = "System Show Desktop is active — pinch in restores your windows." }
        else if desktop.mode == .missionControl { status = "Paused while Mission Control is active." }
        else if systemSettings.launchpad != false { status = "Opening gesture paused. Turn off Launchpad’s pinch gesture in Trackpad Settings, then check again." }
        else if desktop.mode == .unknown { status = "Waiting for a normal application window. Desktop state is uncertain, so the system keeps the gesture." }
        else { status = "Ready — pinch in to open, spread out to close." }
    }
}
