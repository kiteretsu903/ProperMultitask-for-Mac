import AppKit
import ApplicationServices
import TaskbarCore

final class WindowGestureRuntime: @unchecked Sendable {
    private let source: WindowTrackpadSource
    private let capture: WindowScrollCapture
    private let targeter: WindowGestureTargeter
    private let lock = NSLock()
    private var recognizer = WindowSwipeRecognizer()
    private var settings = WindowGestureSettings()
    private var resolvedEngine = WindowSnapResolvedEngine.unavailable("")
    private var systemFingers = Set<Int>()
    private var threeFingerOrigin: WindowTouchPoint?
    private var generation: UInt = 0
    private var running = false
    private var recognizedCaptureToken: UInt?
    private var allowBundle: @MainActor (String?) -> Bool = { _ in true }

    var onAction: ((WindowGestureAction, WindowGestureTargeter.Target, UInt) -> Void)?
    var onHealthChange: (() -> Void)?

    var available: Bool { source.available }
    var deviceCount: Int { source.deviceCount }
    var healthy: Bool { capture.isHealthy }

    init(
        source: WindowTrackpadSource = WindowTrackpadSource(),
        capture: WindowScrollCapture = WindowScrollCapture(),
        targeter: WindowGestureTargeter = WindowGestureTargeter()
    ) {
        self.source = source
        self.capture = capture
        self.targeter = targeter
        source.onDeviceOverlap = { [weak capture] in capture?.contaminateSession() }
        source.onContactCount = { [weak capture] in capture?.observeContactCount($0) }
        source.onContactFrame = { [weak self] in self?.handle($0) }
        source.onContaminate = { [weak self] in
            self?.lock.withLock { self?.generation &+= 1 }
            self?.capture.contaminateSession()
        }
        source.onReset = { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                self.generation &+= 1
                self.recognizer = WindowSwipeRecognizer(thresholds: self.settings.sensitivity.thresholds)
                self.threeFingerOrigin = nil
            }
            self.targeter.reset()
            self.capture.contaminateSession()
        }
        capture.onHealthChange = { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { self.generation &+= 1 }
            DispatchQueue.main.async { [weak self] in self?.onHealthChange?() }
        }
    }

    func start(
        settings: WindowGestureSettings,
        engine: WindowSnapResolvedEngine,
        systemFingers: Set<Int>,
        accessibilityTrusted: Bool,
        allowBundle: @escaping @MainActor (String?) -> Bool
    ) -> Bool {
        stop()
        guard settings.enabled, [3, 4].contains(settings.fingers),
              !systemFingers.contains(settings.fingers),
              source.available else { return false }
        lock.withLock {
            generation &+= 1
            self.settings = settings
            self.resolvedEngine = engine
            self.systemFingers = systemFingers
            self.allowBundle = allowBundle
            recognizer = WindowSwipeRecognizer(thresholds: settings.sensitivity.thresholds)
            threeFingerOrigin = nil
            running = true
        }
        capture.start(allowedFingerCounts: [settings.fingers], accessibilityTrusted: accessibilityTrusted)
        guard source.start() else {
            stop()
            return false
        }
        return true
    }

    func updateEngine(_ engine: WindowSnapResolvedEngine) {
        lock.withLock {
            self.resolvedEngine = engine
        }
    }

    func stop() {
        lock.withLock {
            running = false
            generation &+= 1
        }
        source.stop()
        targeter.reset()
        capture.stop()
    }

    func refreshDevices() {
        source.refreshDevices()
    }

    func recheck(accessibilityTrusted: Bool) {
        capture.recheck(accessibilityTrusted: accessibilityTrusted)
    }

    func invalidateSession() {
        lock.withLock {
            generation &+= 1
            recognizedCaptureToken = nil
            threeFingerOrigin = nil
            recognizer.cancelUntilLift()
        }
        targeter.reset()
        capture.contaminateSession()
    }

    func accepts(generation: UInt) -> Bool {
        let (active, expectedCapture) = lock.withLock {
            (running && self.generation == generation, recognizedCaptureToken)
        }
        return active && capture.isHealthy && expectedCapture == capture.actionToken
    }

    private func handle(_ frame: WindowTouchFrame) {
        lock.lock()
        guard running else { lock.unlock(); return }
        let configuration = settings
        let currentEngine = resolvedEngine
        let bundleCheck = allowBundle
        let event = recognizer.process(frame)
        if recognizer.identitiesChanged || recognizer.rejected { generation &+= 1 }
        let rejected = recognizer.rejected
        let recognizerEligible = frame.touches.count == configuration.fingers
            && (recognizer.eligibleDirection.map { configuration[$0].isExecutable(with: currentEngine) } ?? false)
        let candidateAction = event.flatMap {
            $0.fingers == configuration.fingers && configuration[$0.direction].isExecutable(with: currentEngine)
                ? configuration[$0.direction] : nil
        }
        if candidateAction != nil { generation &+= 1 }
        let token = generation
        var contaminated = recognizer.identitiesChanged && recognizer.hasFired
        if systemFingers.contains(3), frame.touches.count == 3 {
            let center = WindowTouchFrame.centroid(of: frame.touches)
            if let origin = threeFingerOrigin {
                let dx = center.x - origin.x, dy = center.y - origin.y
                contaminated = contaminated || dx * dx + dy * dy >= 0.02 * 0.02
            } else {
                threeFingerOrigin = center
            }
        } else {
            threeFingerOrigin = nil
        }
        lock.unlock()

        targeter.observeFrame(contactCount: frame.touches.count, allowBundle: bundleCheck)
        let targetIneligible = targeter.currentEligibility == .ineligible
        let eligible = recognizerEligible && !targetIneligible
        let action = targetIneligible ? nil : candidateAction

        if contaminated || rejected || targetIneligible { capture.contaminateSession() }
        capture.observeMotion(eligible: eligible, committed: false)
        guard let action, let captureToken = capture.authorizeAction() else { return }
        lock.withLock { recognizedCaptureToken = captureToken }
        targeter.withPreparedWindow { [weak self] target in
            guard let self else { return }
            guard let target else {
                self.capture.contaminateSession()
                return
            }
            guard self.capture.commitAction(token: captureToken), self.accepts(generation: token) else { return }
            self.source.claimSwipeOwnership()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.accepts(generation: token) else { return }
                self.onAction?(action, target, token)
            }
        }
    }
}

@MainActor final class WindowGlobalGesture {
    private let runtime: WindowGestureRuntime
    private let executor = WindowSnapExecutor()
    private let desktop: any ShelfDesktopMonitoring
    private let readSystemSettings: () -> ShelfGestureSystemSettings
    private let permission: () -> Bool
    private let makeMonitor: (@escaping () -> Void) -> any ShelfGestureDeviceMonitor
    private let rectangleInstalledProvider: () -> Bool
    private let rectangleRunningProvider: () -> Bool
    private let supportsMacOSTiling: Bool
    private var monitor: (any ShelfGestureDeviceMonitor)?

    private var requestedSettings = WindowGestureSettings()
    private var paused = false
    private var shelfVisible = false
    private var excludedBundles: Set<String> = []
    private var rectangleDisabledApps: Set<String> = []
    private var rectangleFullIgnorePrefixes: [String]?
    private var lastSettingsRead = 0.0
    private var lastEngineCheck = 0.0
    private var hasReadSystemSettings = false
    private var activeSettings: WindowGestureSettings?
    private var activeOccupiedFingers = Set<Int>()
    private struct EngineState: Equatable {
        let installed: Bool
        let running: Bool
        let engine: WindowSnapResolvedEngine
    }
    private var lastObserved: EngineState?
    private var desktopObserving = false
    private var ignoringDesktopChanges = false
    private var isReconfiguring = false
    private var pendingReconfigure = false
    private let actionEpoch = ActionEpoch()

    private(set) var systemSettings = ShelfGestureSystemSettings()
    private(set) var status = L10n.tr("Off")
    private(set) var settingsFeedback: GestureSettingsFeedback = .none
    private(set) var registered = false
    private(set) var captureFailed = false
    private(set) var awaitingPermission = false
    private(set) var systemConflict = false

    var desktopMode: ShelfDesktopMode { desktop.mode }
    var awaitingDesktopRecovery: Bool { desktopObserving && desktop.mode != .normal }
    var deviceCount: Int { runtime.deviceCount }
    var rectangleInstalled: Bool { rectangleInstalledProvider() }
    var rectangleRunning: Bool { rectangleRunningProvider() }
    var resolvedEngine: WindowSnapResolvedEngine { engineState(for: requestedSettings.snapMode).engine }

    private var partialRectangleStatus: String {
        requestedSettings.snapMode == .macOS
            ? L10n.tr("Some mapped actions require Rectangle. Switch Snap with to Automatic or Rectangle.")
            : L10n.tr("Ready (some actions require Rectangle)")
    }

    private func engineState(for mode: WindowGestureSnapMode) -> EngineState {
        let installed = rectangleInstalled, running = rectangleRunning
        return EngineState(installed: installed, running: running, engine: .resolve(
            mode: mode, rectangleInstalled: installed, rectangleRunning: running,
            supportsMacOSTiling: supportsMacOSTiling))
    }

    var needsEngineAlert: Bool {
        guard requestedSettings.enabled else { return false }
        switch resolvedEngine {
        case .unavailable:
            return requestedSettings.hasAnyAction
        case .macOS:
            return requestedSettings.hasRectangleOnlyAction
        case .rectangle:
            return false
        }
    }

    var needsRectangleLaunch: Bool {
        needsEngineAlert && rectangleInstalled && !rectangleRunning && requestedSettings.snapMode != .macOS
    }

    var needsRecovery: Bool {
        requestedSettings.enabled && !paused && !awaitingPermission && !systemConflict
            && !needsEngineAlert && requestedSettings.hasExecutableAction(with: resolvedEngine)
            && (captureFailed || (registered && !runtime.healthy))
    }

    var engineSummary: String {
        switch resolvedEngine {
        case .rectangle:
            return L10n.tr("Using Rectangle (inherits Rectangle gaps, cycling, and restore history).")
        case .macOS:
            return L10n.tr("Using macOS Window Tiling.")
        case .unavailable(let message):
            return message
        }
    }

    var changed: (() -> Void)?
    var onMacOSTileDispatched: (@MainActor (WindowGestureTargeter.Target, CGRect?, @escaping @Sendable () -> Bool) -> Void)?

    init(
        bus: TrackpadMultitouchBus = .shared,
        desktop: (any ShelfDesktopMonitoring)? = nil,
        systemSettings: @escaping () -> ShelfGestureSystemSettings = { .read() },
        permission: @escaping () -> Bool = { WindowControlPermission.granted },
        makeMonitor: @escaping (@escaping () -> Void) -> any ShelfGestureDeviceMonitor = { ShelfTrackpadMonitor(changed: $0) },
        rectangleInstalled: @escaping () -> Bool = {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: RectanglePreferences.domain) != nil
        },
        rectangleRunning: @escaping () -> Bool = {
            NSRunningApplication.runningApplications(withBundleIdentifier: RectanglePreferences.domain)
                .contains(where: { !$0.isTerminated })
        },
        supportsMacOSTiling: Bool = {
            if #available(macOS 15.0, *) { return true }
            return false
        }()
    ) {
        self.runtime = WindowGestureRuntime(source: WindowTrackpadSource(bus: bus))
        self.desktop = desktop ?? ShelfDesktopObserver()
        self.readSystemSettings = systemSettings
        self.permission = permission
        self.makeMonitor = makeMonitor
        self.rectangleInstalledProvider = rectangleInstalled
        self.rectangleRunningProvider = rectangleRunning
        self.supportsMacOSTiling = supportsMacOSTiling

        self.desktop.changed = { [weak self] in self?.refreshEligibility() }
        self.executor.onMacOSTileDispatched = { [weak self] target, initialFrame, isCurrent in
            DispatchQueue.main.async { [weak self] in
                self?.onMacOSTileDispatched?(target, initialFrame, isCurrent)
            }
        }
        self.runtime.onAction = { [weak self] action, target, generation in
            self?.handleAction(action, target: target, generation: generation)
        }
        self.runtime.onHealthChange = { [weak self] in
            guard let self, self.activeSettings != nil else { return }
            if !self.runtime.healthy {
                self.runtime.recheck(accessibilityTrusted: self.permission())
            }
            self.updateRuntimeStatus(engine: self.resolvedEngine)
        }
    }

    static func smartDefaultFingers(occupied: Set<Int>) -> Int {
        occupied.contains(4) && !occupied.contains(3) ? 3 : 4
    }

    func updateVisibleShelf(_ visible: Bool) {
        guard shelfVisible != visible else { return }
        shelfVisible = visible
        reconfigure()
    }

    func configure(
        settings: WindowGestureSettings,
        excludedApps: Set<String>,
        paused: Bool = false
    ) {
        let normalized = settings.normalized
        let state = normalized.enabled ? engineState(for: normalized.snapMode) : nil
        if state?.engine == .rectangle { refreshRectangleIgnoredApps() }
        self.requestedSettings = normalized
        self.excludedBundles = excludedApps
        self.paused = paused
        reconfigure(state: state)
    }

    func refreshSystemSettings() {
        lastSettingsRead = ProcessInfo.processInfo.systemUptime
        hasReadSystemSettings = true
        let latest = readSystemSettings()
        if latest != systemSettings {
            systemSettings = latest
            reconfigure()
        } else if requestedSettings.enabled, desktopObserving {
            desktop.check()
        }
    }

    func refreshEngineStateIfChanged() {
        let state = engineState(for: requestedSettings.snapMode)
        if state != lastObserved { refreshEngineState(state) }
        else { lastEngineCheck = ProcessInfo.processInfo.systemUptime }
    }

    func refreshEngineState() {
        refreshEngineState(engineState(for: requestedSettings.snapMode))
    }

    private func refreshEngineState(_ state: EngineState) {
        lastEngineCheck = ProcessInfo.processInfo.systemUptime
        lastObserved = state
        RefreshDiagnostics.shared.record("gesture.engine-refresh", fields: ["rectangleRunning": state.running])
        guard requestedSettings.enabled else { changed?(); return }
        if state.engine == .rectangle { refreshRectangleIgnoredApps() }
        reconfigure(state: state)
    }

    func refreshDevicesIfMissing() {
        guard requestedSettings.enabled, !paused, !shelfVisible, registered, deviceCount == 0 else { return }
        restartDevices()
    }

    func checkPermission() {
        guard requestedSettings.enabled, !paused else { return }
        if desktopObserving { desktop.check() }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastEngineCheck >= 5 {
            RefreshDiagnostics.shared.record("gesture.engine-check")
            refreshEngineStateIfChanged()
        }
        if now - lastSettingsRead >= 15 {
            refreshSystemSettings()
        }
        guard registered else { return }
        guard permission() else {
            teardownRuntime()
            captureFailed = false
            awaitingPermission = true
            status = L10n.fmt("%@ permission required.", WindowControlPermission.name)
            settingsFeedback = .warning(status)
            changed?()
            return
        }
        if !runtime.healthy {
            runtime.recheck(accessibilityTrusted: true)
            if !runtime.healthy {
                teardownRuntime()
                captureFailed = true
                status = L10n.tr("Gesture capture stopped.")
                settingsFeedback = .warning(status)
                changed?()
            } else if captureFailed {
                updateRuntimeStatus(engine: resolvedEngine)
            }
        }
    }

    func invalidateSession() {
        actionEpoch.bump()
        runtime.invalidateSession()
    }

    func stop() {
        requestedSettings.enabled = false
        paused = false
        captureFailed = false
        awaitingPermission = false
        systemConflict = false
        actionEpoch.bump()
        teardownRuntime()
        status = L10n.tr("Off")
        settingsFeedback = .none
        changed?()
    }

    private func refreshRectangleIgnoredApps() {
        let ignored = RectanglePreferences().ignoredApps()
        rectangleDisabledApps = ignored.disabled
        rectangleFullIgnorePrefixes = ignored.fullIgnorePrefixes
    }

    private func restartDevices() {
        guard requestedSettings.enabled, !paused, !shelfVisible, registered else { return }
        runtime.refreshDevices()
        reconfigure(forceRestart: true)
    }

    private func refreshEligibility() {
        guard !ignoringDesktopChanges, requestedSettings.enabled else { return }
        reconfigure()
    }

    private func reconfigure(forceRestart: Bool = false, state: EngineState? = nil) {
        guard !isReconfiguring else {
            pendingReconfigure = true
            return
        }
        isReconfiguring = true
        defer {
            isReconfiguring = false
            if pendingReconfigure {
                pendingReconfigure = false
                reconfigure()
            }
        }

        awaitingPermission = false
        guard requestedSettings.enabled else {
            captureFailed = false
            systemConflict = false
            teardownRuntime()
            status = L10n.tr("Off")
            settingsFeedback = .none
            changed?()
            return
        }
        guard !paused else {
            systemConflict = false
            teardownRuntime()
            if !captureFailed {
                status = L10n.tr("Paused")
                settingsFeedback = .none
            }
            changed?()
            return
        }
        if !hasReadSystemSettings || ProcessInfo.processInfo.systemUptime - lastSettingsRead >= 15 {
            systemSettings = readSystemSettings()
            lastSettingsRead = ProcessInfo.processInfo.systemUptime
            hasReadSystemSettings = true
        }
        let occupied = systemSettings.occupiedSwipeFingers
        systemConflict = occupied.contains(requestedSettings.fingers)

        let current = state ?? engineState(for: requestedSettings.snapMode)
        lastEngineCheck = ProcessInfo.processInfo.systemUptime
        lastObserved = current
        let engine = current.engine
        let partialEngineFeedback: GestureSettingsFeedback = (engine == .macOS && requestedSettings.hasRectangleOnlyAction)
            ? .warning(partialRectangleStatus) : .none
        var blocked: (status: String, feedback: GestureSettingsFeedback)?
        if !permission() {
            awaitingPermission = true
            let message = L10n.fmt("%@ permission required.", WindowControlPermission.name)
            blocked = (message, .warning(message))
        } else if systemConflict {
            let message = requestedSettings.fingers == 3
                ? L10n.tr("macOS is using three-finger gestures. Choose four fingers or change Trackpad settings.")
                : L10n.tr("macOS is using four-finger gestures. Choose three fingers or change Trackpad settings.")
            blocked = (message, .warning(message))
        } else if !runtime.available {
            let message = L10n.tr("Trackpad gestures are unavailable on this system.")
            blocked = (message, .warning(message))
        } else if !requestedSettings.hasAnyAction {
            let message = L10n.tr("Choose an action for at least one direction.")
            blocked = (message, .note(message))
        } else if case .unavailable(let message) = engine {
            blocked = (message, .warning(message))
        } else if !requestedSettings.hasExecutableAction(with: engine) {
            let message = requestedSettings.snapMode == .macOS
                ? L10n.tr("Mapped actions require Rectangle. Switch Snap with to Automatic or Rectangle.")
                : L10n.tr("Mapped actions require Rectangle.")
            blocked = (message, .warning(message))
        }

        if let blocked {
            captureFailed = false
            teardownRuntime()
            status = blocked.status
            settingsFeedback = blocked.feedback
            changed?()
            return
        }

        if shelfVisible {
            teardownRuntime()
            if !captureFailed {
                status = L10n.tr("Paused while App Panel is open.")
                settingsFeedback = partialEngineFeedback
            }
            changed?()
            return
        }

        if !desktopObserving {
            desktopObserving = true
            ignoringDesktopChanges = true
            _ = desktop.start()
            ignoringDesktopChanges = false
        }
        if desktop.mode != .normal {
            teardownRuntime(keepDesktopObserver: true)
            if !captureFailed {
                updateDesktopModeStatus()
                settingsFeedback = partialEngineFeedback
            }
            changed?()
            return
        }

        if monitor == nil {
            let monitor = makeMonitor { [weak self] in self?.restartDevices() }
            guard monitor.start() else {
                teardownRuntime()
                pendingReconfigure = false
                captureFailed = true
                status = L10n.tr("Trackpad monitoring unavailable.")
                settingsFeedback = .warning(status)
                changed?()
                return
            }
            self.monitor = monitor
        }

        if forceRestart || activeSettings != requestedSettings || activeOccupiedFingers != occupied || !registered {
            let started = runtime.start(
                settings: requestedSettings,
                engine: engine,
                systemFingers: occupied,
                accessibilityTrusted: true
            ) { [weak self] bundleID in
                guard let self else { return false }
                let engine = self.resolvedEngine
                if engine == .rectangle { self.refreshRectangleIgnoredApps() }
                return self.allowsGestures(for: bundleID, engine: engine)
            }
            guard started else {
                teardownRuntime()
                pendingReconfigure = false
                captureFailed = true
                status = L10n.tr("Gesture capture unavailable.")
                settingsFeedback = .warning(status)
                changed?()
                return
            }
            activeSettings = requestedSettings
            activeOccupiedFingers = occupied
            registered = true
        } else {
            runtime.updateEngine(engine)
            runtime.recheck(accessibilityTrusted: true)
        }
        updateRuntimeStatus(engine: engine)
    }

    private func teardownRuntime(keepDesktopObserver: Bool = false) {
        activeSettings = nil
        activeOccupiedFingers = []
        registered = false
        runtime.stop()
        if !keepDesktopObserver {
            monitor?.stop()
            monitor = nil
            if desktopObserving {
                desktopObserving = false
                ignoringDesktopChanges = true
                desktop.stop()
                ignoringDesktopChanges = false
            }
        }
    }

    private func updateDesktopModeStatus() {
        switch desktop.mode {
        case .showDesktop: status = L10n.tr("Paused during Show Desktop")
        case .missionControl: status = L10n.tr("Paused during Mission Control")
        case .unknown: status = L10n.tr("Waiting for desktop state")
        case .normal: status = L10n.tr("Ready")
        }
    }

    private func updateRuntimeStatus(engine: WindowSnapResolvedEngine) {
        guard activeSettings != nil else { return }
        captureFailed = !runtime.healthy
        if captureFailed {
            status = L10n.tr("Gesture capture is unavailable. Gestures are paused.")
            settingsFeedback = .warning(status)
        } else if engine == .macOS && requestedSettings.hasRectangleOnlyAction {
            status = partialRectangleStatus
            settingsFeedback = .warning(status)
        } else if runtime.deviceCount == 0 {
            status = L10n.tr("No trackpad connected")
            settingsFeedback = .note(status)
        } else {
            status = L10n.tr("Ready")
            settingsFeedback = .none
        }
        changed?()
    }

    private func allowsGestures(for bundleID: String?, engine: WindowSnapResolvedEngine) -> Bool {
        WindowGestureAppFilter.allowsGestures(
            bundleID: bundleID,
            userExcluded: excludedBundles,
            usingRectangle: engine == .rectangle,
            rectangleDisabled: rectangleDisabledApps,
            rectangleFullIgnorePrefixes: rectangleFullIgnorePrefixes
        )
    }

    private func handleAction(_ action: WindowGestureAction, target: WindowGestureTargeter.Target, generation: UInt) {
        guard desktop.allowsInterception() else {
            desktop.check()
            return
        }
        let engine = resolvedEngine
        if engine == .rectangle {
            refreshRectangleIgnoredApps()
        }
        guard runtime.accepts(generation: generation),
              action.isExecutable(with: engine),
              let app = NSRunningApplication(processIdentifier: target.pid),
              !app.isTerminated,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              allowsGestures(for: app.bundleIdentifier, engine: engine) else { return }

        let actionToken = actionEpoch.bump()
        let runtime = self.runtime
        let epoch = self.actionEpoch
        let bundleID = app.bundleIdentifier
        let userExcluded = excludedBundles
        let usingRectangle = engine == .rectangle
        let rectDisabled = rectangleDisabledApps
        let rectPrefixes = rectangleFullIgnorePrefixes
        let isCurrent: @Sendable () -> Bool = {
            epoch.current == actionToken
                && runtime.accepts(generation: generation)
                && !app.isTerminated
                && WindowGestureAppFilter.allowsGestures(
                    bundleID: bundleID,
                    userExcluded: userExcluded,
                    usingRectangle: usingRectangle,
                    rectangleDisabled: rectDisabled,
                    rectangleFullIgnorePrefixes: rectPrefixes
                )
        }
        executor.execute(action, engine: engine, target: target, isCurrent: isCurrent)
    }
}

private final class ActionEpoch: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt = 0
    var current: UInt { lock.withLock { value } }
    @discardableResult func bump() -> UInt {
        lock.withLock {
            value &+= 1
            return value
        }
    }
}
