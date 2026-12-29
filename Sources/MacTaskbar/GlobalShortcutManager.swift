import AppKit
import ApplicationServices
import Carbon
import TaskbarCore

enum GlobalShortcutTrigger: Equatable, Hashable {
    case action(ShortcutAction)
    case taskbarSlot(Int)
}

enum ShortcutRegistrationState: Equatable {
    case off
    case paused
    case recording
    case ready(String)
    case awaitingPermission(String)
    case failed(String)
    case layoutConflict(String)
    case unavailable(String)

    var isRegistered: Bool {
        if case .ready = self { return true }
        return false
    }

    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }

    var isLayoutConflict: Bool {
        if case .layoutConflict = self { return true }
        return false
    }

    var isAwaitingPermission: Bool {
        if case .awaitingPermission = self { return true }
        return false
    }

    var message: String {
        switch self {
        case .off: return L10n.tr("Off")
        case .paused: return L10n.tr("Paused")
        case .recording: return L10n.tr("Recording shortcut…")
        case .ready(let value),
             .awaitingPermission(let value),
             .failed(let value),
             .layoutConflict(let value),
             .unavailable(let value):
            return value
        }
    }
}

private let globalHotKeySignature: UInt32 = 0x4d545350
private let globalHotKeyHandler: EventHandlerUPP = { _, event, context in
    guard let event, let context else { return OSStatus(eventNotHandledErr) }
    var id = EventHotKeyID()
    guard GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &id
    ) == noErr, id.signature == globalHotKeySignature else {
        return OSStatus(eventNotHandledErr)
    }
    return MainActor.assumeIsolated {
        let handled = Unmanaged<GlobalShortcutManager>.fromOpaque(context)
            .takeUnretainedValue()
            .receiveHotKey(id: id.id, kind: GetEventKind(event))
        return handled ? noErr : OSStatus(eventNotHandledErr)
    }
}

@MainActor final class GlobalShortcutManager {
    private enum DoubleTapState: Equatable {
        case idle
        case firstDown(at: TimeInterval)
        case firstUp(at: TimeInterval)
        case secondDown(at: TimeInterval)
    }

    private static let rightCommandKeyCode: UInt16 = 54
    private static let maxTapHold: TimeInterval = 0.35
    private static let maxDoubleTapGap: TimeInterval = 0.40
    private static let relevantModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift, .function]
    static let slotHoldDelay: TimeInterval = 0.20

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var secondaryGlobalMonitor: Any?
    private var secondaryLocalMonitor: Any?
    private let lease: ShelfSystemHotKeyLease
    private let allowSystemOverride: Bool
    private let permission: () -> Bool
    private let registerHotKey: ((UInt32, KeyCombo, UnsafeMutableRawPointer?) -> (OSStatus, (() -> Void)?))?
    private var carbonEventHandler: EventHandlerRef?
    private var unregisterHotKeys: [() -> Void] = []
    private var triggerByID: [UInt32: GlobalShortcutTrigger] = [:]
    private var pressedHotKeyIDs = Set<UInt32>()

    private(set) var keyboardLayout: KeyboardLayoutProfile = KeyboardLayout.current()
    private(set) var requestedSettings = ShortcutSettings.disabled
    private(set) var requestedTaskbarEnabled = true
    private(set) var requestedAppPanelEnabled = true
    private(set) var requestedStickiesEnabled = true
    private(set) var requestedRunningAppsEnabled = true
    private(set) var actionStates: [ShortcutAction: ShortcutRegistrationState] = [:]
    private(set) var taskbarSlotsState: ShortcutRegistrationState = .off
    private(set) var registeredSlotNumbers = Set<Int>()
    private(set) var slotOverlayVisible = false
    private var slotHoldCancelled = false
    private var slotHoldWork: DispatchWorkItem?
    private var slotReleaseSafetyTimer: Timer?
    private var doubleTapState: DoubleTapState = .idle
    private var doubleTapExpiryWork: DispatchWorkItem?

    private var configured = false
    private var recording = false
    private var paused = false
    private var leaseReleaseError = false
    private var leasedHotKeyID: UInt32?
    private var activeOwnedLeaseCombo: KeyCombo?
    private var externallySupersededLaunchpadCombo: KeyCombo?
    private var slotOverlayMonitorPendingPermission = false
    private var slotOverlayMonitorFailed = false

    var onTrigger: ((GlobalShortcutTrigger) -> Void)?
    var onSlotOverlayChanged: ((Bool) -> Void)?
    var onWillAcquireSystemHotKeyLease: (() -> Void)?
    var changed: (() -> Void)?

    init(
        directory: URL,
        allowSystemOverride: Bool,
        control: any ShelfSystemHotKeyControlling = ShelfSystemHotKey.shared,
        permission: @escaping () -> Bool = { WindowControlPermission.granted },
        registerHotKey: ((UInt32, KeyCombo, UnsafeMutableRawPointer?) -> (OSStatus, (() -> Void)?))? = nil
    ) {
        lease = ShelfSystemHotKeyLease(directory: directory, control: control)
        self.allowSystemOverride = allowSystemOverride
        self.permission = permission
        self.registerHotKey = registerHotKey
        if !lease.release() {
            leaseReleaseError = true
        }
    }

    deinit {
        MainActor.assumeIsolated {
            slotHoldWork?.cancel()
            slotReleaseSafetyTimer?.invalidate()
            doubleTapExpiryWork?.cancel()
            if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
            if let localMonitor { NSEvent.removeMonitor(localMonitor) }
            if let secondaryGlobalMonitor { NSEvent.removeMonitor(secondaryGlobalMonitor) }
            if let secondaryLocalMonitor { NSEvent.removeMonitor(secondaryLocalMonitor) }
        }
    }

    var ownsSystemHotKeyLease: Bool { leasedHotKeyID != nil || lease.owned(by: getpid()) }

    var restorationRequired: Bool {
        !recording && !paused && lease.pending && (leaseReleaseError || !hasActiveLeaseConsumer)
    }

    private var hasActiveLeaseConsumer: Bool {
        guard configured, let leasedHotKeyID else { return false }
        return triggerByID[leasedHotKeyID] != nil
    }

    var appPanelState: ShortcutRegistrationState {
        actionStates[.toggleAppPanel] ?? .off
    }

    var appPanelRegistered: Bool {
        appPanelState.isRegistered
    }

    private static func allowsAction(
        _ action: ShortcutAction,
        taskbarEnabled: Bool,
        appPanelEnabled: Bool
    ) -> Bool {
        switch action {
        case .openSettings:
            return true
        case .toggleAppPanel:
            return appPanelEnabled
        case .toggleRunningApps, .toggleStickies, .newSticky, .newFloatingSticky,
             .previousTaskbarWindow, .nextTaskbarWindow, .toggleAutoHideTaskbar, .toggleDesktopScope:
            return taskbarEnabled
        }
    }

    var hasAnyEnabled: Bool {
        (requestedAppPanelEnabled && requestedSettings.appPanelMode != .off) ||
            (requestedTaskbarEnabled && requestedSettings.taskbarSlotModifier != .off) ||
            requestedSettings.activeSingleBindings(
                stickiesEnabled: requestedStickiesEnabled,
                runningAppsEnabled: requestedRunningAppsEnabled
            ).contains {
                Self.allowsAction(
                    $0.0,
                    taskbarEnabled: requestedTaskbarEnabled,
                    appPanelEnabled: requestedAppPanelEnabled
                )
            }
    }

    var hasRegistrationFailure: Bool {
        actionStates.values.contains(where: \.isFailure) || taskbarSlotsState.isFailure
    }

    var hasLayoutConflict: Bool {
        actionStates.values.contains(where: \.isLayoutConflict)
    }

    var awaitingPermission: Bool {
        actionStates.values.contains(where: \.isAwaitingPermission)
    }

    var needsPermissionRetry: Bool {
        awaitingPermission || slotOverlayMonitorPendingPermission
    }

    var activeRegisteredCount: Int {
        var count = actionStates.values.filter(\.isRegistered).count
        if taskbarSlotsState.isRegistered { count += 1 }
        return count
    }

    var summaryStatus: String {
        if leaseReleaseError || restorationRequired {
            return L10n.tr("Launchpad shortcut needs restoration.")
        }
        if paused { return L10n.tr("Paused") }
        if recording { return L10n.tr("Recording shortcut…") }
        if hasRegistrationFailure { return L10n.tr("Attention needed") }
        if awaitingPermission { return L10n.fmt("%@ permission required.", WindowControlPermission.name) }
        let count = activeRegisteredCount
        if count == 0 {
            return hasLayoutConflict ? L10n.tr("Unavailable on current layout") : L10n.tr("Off")
        }
        if count == 1, appPanelRegistered {
            return appPanelState.message
        }
        return L10n.fmt("%lld active", count)
    }

    var appPanelSummaryStatus: String {
        guard requestedAppPanelEnabled else { return L10n.tr("Off") }
        if leaseReleaseError && requestedSettings.appPanelMode == .custom {
            return L10n.tr("Launchpad shortcut needs restoration.")
        }
        switch requestedSettings.appPanelMode {
        case .off:
            return L10n.tr("Off")
        case .doubleTapRightCommand:
            return appPanelState.message
        case .custom:
            if requestedSettings.bindings[.toggleAppPanel] == nil { return L10n.tr("Not set") }
            return appPanelState.message
        }
    }

    var stickiesSummaryStatus: String {
        let configured = ShortcutAction.stickiesActions.filter { requestedSettings.bindings[$0] != nil }
        if configured.isEmpty { return L10n.tr("None configured") }
        return configured.map {
            L10n.fmt("%1$@: %2$@", $0.title, keyboardLayout.title(for: requestedSettings.bindings[$0]!))
        }.joined(separator: ", ")
    }

    var runningAppsSummaryStatus: String {
        guard let combo = requestedSettings.bindings[.toggleRunningApps] else {
            return L10n.tr("Not set")
        }
        return keyboardLayout.title(for: combo)
    }

    var statusFingerprint: String {
        let actionPart = ShortcutAction.allCases
            .map { "\($0.rawValue)=\(actionStates[$0]?.message ?? "Off")" }
            .joined(separator: "|")
        return "\(keyboardLayout.identifier)|\(requestedTaskbarEnabled)|\(requestedAppPanelEnabled)|\(paused)|\(recording)|\(restorationRequired)|\(taskbarSlotsState.message)|\(slotOverlayVisible)|\(actionPart)"
    }

    func state(for action: ShortcutAction) -> ShortcutRegistrationState {
        actionStates[action] ?? .off
    }

    func updateKeyboardLayout(_ layout: KeyboardLayoutProfile) {
        let previous = keyboardLayout
        keyboardLayout = layout
        guard configured, !paused, !recording else { changed?(); return }
        // Changing the displayed letter alone must not release registered physical shortcuts.
        let actions = requestedSettings.activeSingleBindings(
            stickiesEnabled: requestedStickiesEnabled, runningAppsEnabled: requestedRunningAppsEnabled
        ).filter { Self.allowsAction($0.0, taskbarEnabled: requestedTaskbarEnabled, appPanelEnabled: requestedAppPanelEnabled) }
        if !actions.contains(where: { previous.isReservedBySystem($0.1) != layout.isReservedBySystem($0.1) }) {
            for (action, combo) in actions {
                if state(for: action).isRegistered {
                    actionStates[action] = .ready(L10n.fmt("Ready (%@)", layout.title(for: combo)))
                } else if state(for: action).isLayoutConflict {
                    actionStates[action] = .layoutConflict(L10n.fmt("%@ is reserved by macOS on the current keyboard layout.", layout.title(for: combo)))
                }
            }
            changed?()
            return
        }
        configured = false
        configure(
            settings: requestedSettings,
            taskbarEnabled: requestedTaskbarEnabled,
            appPanelEnabled: requestedAppPanelEnabled,
            stickiesEnabled: requestedStickiesEnabled,
            runningAppsEnabled: requestedRunningAppsEnabled
        )
    }

    func configure(
        settings: ShortcutSettings,
        taskbarEnabled: Bool = true,
        appPanelEnabled: Bool = true,
        stickiesEnabled: Bool,
        runningAppsEnabled: Bool = true,
        forceLaunchpadTakeover: Bool = false
    ) {
        let normalized = settings.normalized
        let canReuseConfiguration = configured &&
            !paused &&
            !recording &&
            !restorationRequired &&
            !hasRegistrationFailure &&
            !needsPermissionRetry &&
            !forceLaunchpadTakeover &&
            requestedSettings == normalized &&
            requestedTaskbarEnabled == taskbarEnabled &&
            requestedAppPanelEnabled == appPanelEnabled &&
            requestedStickiesEnabled == stickiesEnabled &&
            requestedRunningAppsEnabled == runningAppsEnabled
        if canReuseConfiguration { return }

        requestedSettings = normalized
        requestedTaskbarEnabled = taskbarEnabled
        requestedAppPanelEnabled = appPanelEnabled
        requestedStickiesEnabled = stickiesEnabled
        requestedRunningAppsEnabled = runningAppsEnabled
        paused = false
        recording = false
        unregister()

        var configuredCombos = normalized.activeSingleBindings(stickiesEnabled: true, runningAppsEnabled: true).map(\.1)
        if normalized.taskbarSlotModifier != .off {
            configuredCombos.append(contentsOf: normalized.taskbarSlotModifier.slotCombos().map(\.1))
        }

        var candidates: [(trigger: GlobalShortcutTrigger, id: UInt32, combo: KeyCombo)] = []
        var layoutConflictedActions: [(action: ShortcutAction, combo: KeyCombo)] = []
        for (action, combo) in normalized.activeSingleBindings(
            stickiesEnabled: stickiesEnabled,
            runningAppsEnabled: runningAppsEnabled
        ) where Self.allowsAction(action, taskbarEnabled: taskbarEnabled, appPanelEnabled: appPanelEnabled) {
            if keyboardLayout.isReservedBySystem(combo) {
                layoutConflictedActions.append((action, combo))
            } else {
                candidates.append((.action(action), action.hotKeyID, combo))
            }
        }
        let taskbarSlotsEnabled = taskbarEnabled && normalized.taskbarSlotModifier != .off
        if taskbarSlotsEnabled {
            for (slot, combo) in normalized.taskbarSlotModifier.slotCombos() {
                candidates.append((.taskbarSlot(slot), TaskbarSlotModifier.hotKeyID(forSlot: slot), combo))
            }
        }

        if forceLaunchpadTakeover {
            externallySupersededLaunchpadCombo = nil
        } else if let superseded = externallySupersededLaunchpadCombo,
                  !configuredCombos.contains(where: { $0.sameBinding(superseded) }) {
            externallySupersededLaunchpadCombo = nil
        }
        let previousOwnedLeaseCombo = activeOwnedLeaseCombo
        if let activeOwned = activeOwnedLeaseCombo,
           !candidates.contains(where: { $0.combo.sameBinding(activeOwned) }) {
            activeOwnedLeaseCombo = nil
        }

        let currentSystemHotKey = (candidates.isEmpty && previousOwnedLeaseCombo == nil) ? nil : lease.control.read()
        let matchingSystem = currentSystemHotKey.flatMap { system in
            candidates.first { system.matches($0.combo) }
        }
        let keepOwnedLease = allowSystemOverride &&
            matchingSystem.map { lease.reusable(for: $0.combo, owner: getpid()) } == true

        if !forceLaunchpadTakeover,
           let previousOwned = previousOwnedLeaseCombo,
           configuredCombos.contains(where: { $0.sameBinding(previousOwned) }),
           let system = currentSystemHotKey,
           system.matches(previousOwned),
           !(allowSystemOverride && lease.reusable(for: previousOwned, owner: getpid())) {
            externallySupersededLaunchpadCombo = previousOwned
            activeOwnedLeaseCombo = nil
        }

        var leaseAcquisitionError: String?
        if !keepOwnedLease {
            if lease.release() {
                leaseReleaseError = false
            } else {
                leaseReleaseError = true
            }
        }

        if let match = matchingSystem, !keepOwnedLease {
            let preserveExternal = externallySupersededLaunchpadCombo?.sameBinding(match.combo) == true
            if preserveExternal {
                // External edits to the system Launchpad hotkey stay intact until
                // the user re-assigns the binding or explicitly retries.
            } else if lease.pending {
                leaseAcquisitionError = L10n.tr("Launchpad shortcut needs restoration.")
            } else {
                if allowSystemOverride, currentSystemHotKey?.enabled == true {
                    onWillAcquireSystemHotKeyLease?()
                }
                do {
                    try lease.acquire(match.combo, allowed: allowSystemOverride)
                    leaseReleaseError = false
                    leasedHotKeyID = match.id
                } catch {
                    leaseAcquisitionError = error.localizedDescription
                }
            }
        } else if let match = matchingSystem, keepOwnedLease {
            leasedHotKeyID = match.id
        }

        configured = true
        actionStates = [:]
        taskbarSlotsState = .off
        registeredSlotNumbers = []

        if taskbarEnabled {
            for action in ShortcutAction.stickiesActions where !stickiesEnabled && normalized.bindings[action] != nil {
                actionStates[action] = .unavailable(L10n.tr("Stickies is turned off."))
            }
            if !runningAppsEnabled && normalized.bindings[.toggleRunningApps] != nil {
                actionStates[.toggleRunningApps] = .unavailable(L10n.tr("Running Apps is turned off."))
            }
        }

        for entry in layoutConflictedActions {
            actionStates[entry.action] = .layoutConflict(
                L10n.fmt("%@ is reserved by macOS on the current keyboard layout.", keyboardLayout.title(for: entry.combo))
            )
        }

        var failedSlots: [Int] = []
        let context = Unmanaged.passUnretained(self).toOpaque()

        for entry in candidates {
            if let match = matchingSystem, entry.id == match.id, let leaseAcquisitionError {
                switch entry.trigger {
                case .action(let action):
                    actionStates[action] = .failed(leaseAcquisitionError)
                case .taskbarSlot(let slot):
                    failedSlots.append(slot)
                }
                continue
            }

            let (status, unregisterClosure) = registerSingleHotKey(id: entry.id, combo: entry.combo, context: context)
            guard status == noErr, let unregisterClosure else {
                if entry.id == leasedHotKeyID {
                    leasedHotKeyID = nil
                    activeOwnedLeaseCombo = nil
                    if !lease.release() {
                        leaseReleaseError = true
                    }
                }
                let message = Self.errorDescription(for: status)
                switch entry.trigger {
                case .action(let action):
                    actionStates[action] = .failed(message)
                case .taskbarSlot(let slot):
                    failedSlots.append(slot)
                }
                continue
            }

            if entry.id == leasedHotKeyID {
                activeOwnedLeaseCombo = entry.combo
            }
            unregisterHotKeys.append(unregisterClosure)
            triggerByID[entry.id] = entry.trigger
            switch entry.trigger {
            case .action(let action):
                actionStates[action] = .ready(L10n.fmt("Ready (%@)", keyboardLayout.title(for: entry.combo)))
            case .taskbarSlot(let slot):
                registeredSlotNumbers.insert(slot)
            }
        }

        if taskbarSlotsEnabled {
            if failedSlots.isEmpty && registeredSlotNumbers.count == 9 {
                taskbarSlotsState = .ready(L10n.fmt("Ready (%@)", normalized.taskbarSlotModifier.summaryTitle))
            } else if !registeredSlotNumbers.isEmpty {
                let failedList = failedSlots.sorted().map(String.init).joined(separator: ", ")
                taskbarSlotsState = .failed(L10n.fmt("Slots %@ are already in use by macOS or another app.", failedList))
            } else {
                taskbarSlotsState = .failed(L10n.tr("Already in use by macOS or another app."))
            }
        }

        let needsDoubleTap = appPanelEnabled && normalized.appPanelMode == .doubleTapRightCommand
        let needsModifierHold = taskbarSlotsEnabled
        if needsDoubleTap || needsModifierHold {
            if permission() {
                slotOverlayMonitorPendingPermission = false
                if !installEventMonitors() {
                    if needsDoubleTap {
                        actionStates[.toggleAppPanel] = .failed(L10n.tr("Shortcut monitor unavailable."))
                    }
                    if needsModifierHold {
                        slotOverlayMonitorFailed = true
                        if !taskbarSlotsState.isFailure {
                            taskbarSlotsState = .failed(L10n.tr("Modifier preview monitor unavailable."))
                        }
                    }
                } else {
                    slotOverlayMonitorFailed = false
                    if needsDoubleTap {
                        actionStates[.toggleAppPanel] = .ready(L10n.tr("Ready (Double-tap Right ⌘)"))
                    }
                }
            } else {
                if needsModifierHold {
                    slotOverlayMonitorPendingPermission = true
                }
                if needsDoubleTap {
                    actionStates[.toggleAppPanel] = .awaitingPermission(L10n.fmt("%@ permission required.", WindowControlPermission.name))
                }
            }
        }

        changed?()
    }

    func stop() {
        paused = false
        recording = false
        configured = false
        requestedSettings = .disabled
        requestedTaskbarEnabled = true
        requestedAppPanelEnabled = true
        activeOwnedLeaseCombo = nil
        externallySupersededLaunchpadCombo = nil
        unregister()
        if lease.release() {
            leaseReleaseError = false
        } else {
            leaseReleaseError = true
        }
        actionStates = [:]
        taskbarSlotsState = .off
        changed?()
    }

    func pause() {
        if paused { return }
        recording = false
        unregister()
        if !lease.pending || lease.owned(by: getpid()) {
            paused = true
            leaseReleaseError = false
        } else {
            paused = false
            leaseReleaseError = true
        }
        for action in ShortcutAction.allCases where Self.allowsAction(action, taskbarEnabled: requestedTaskbarEnabled, appPanelEnabled: requestedAppPanelEnabled) &&
            (actionStates[action] != nil ||
            (action == .toggleAppPanel && requestedSettings.appPanelMode != .off) ||
            requestedSettings.bindings[action] != nil) {
            actionStates[action] = paused ? .paused : .failed(L10n.tr("Launchpad shortcut needs restoration."))
        }
        if requestedTaskbarEnabled && requestedSettings.taskbarSlotModifier != .off {
            taskbarSlotsState = paused ? .paused : .failed(L10n.tr("Launchpad shortcut needs restoration."))
        }
        changed?()
    }

    func pauseForRecording() {
        paused = false
        recording = true
        unregister()
        for action in ShortcutAction.allCases where Self.allowsAction(action, taskbarEnabled: requestedTaskbarEnabled, appPanelEnabled: requestedAppPanelEnabled) && actionStates[action] != nil {
            actionStates[action] = .recording
        }
        if requestedTaskbarEnabled && requestedSettings.taskbarSlotModifier != .off {
            taskbarSlotsState = .recording
        }
        changed?()
    }

    func cancelModifierShortcuts() {
        setDoubleTapState(.idle)
        slotHoldCancelled = true
        cancelSlotOverlay()
    }
    func cancelSlotOverlay() {
        slotHoldWork?.cancel()
        slotHoldWork = nil
        slotReleaseSafetyTimer?.invalidate()
        slotReleaseSafetyTimer = nil
        if slotOverlayVisible {
            slotOverlayVisible = false
            onSlotOverlayChanged?(false)
        }
        syncSecondaryCancelMonitors()
    }

    @discardableResult
    func receiveHotKey(id: UInt32, kind: UInt32) -> Bool {
        guard configured, !paused, !recording, let trigger = triggerByID[id] else { return false }
        if kind == UInt32(kEventHotKeyReleased) {
            pressedHotKeyIDs.remove(id)
            return true
        }
        guard kind == UInt32(kEventHotKeyPressed), !pressedHotKeyIDs.contains(id) else { return false }
        pressedHotKeyIDs.insert(id)
        setDoubleTapState(.idle)
        if case .taskbarSlot = trigger, !slotOverlayVisible {
            slotHoldWork?.cancel()
            slotHoldWork = nil
            slotHoldCancelled = true
        }
        syncSecondaryCancelMonitors()
        onTrigger?(trigger)
        return true
    }

    private func setDoubleTapState(_ next: DoubleTapState) {
        doubleTapExpiryWork?.cancel()
        doubleTapExpiryWork = nil
        doubleTapState = next
        let delay: TimeInterval?
        switch next {
        case .idle:
            delay = nil
        case .firstDown, .secondDown:
            delay = Self.maxTapHold + 0.05
        case .firstUp:
            delay = Self.maxDoubleTapGap + 0.05
        }
        guard let delay else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.doubleTapExpiryWork = nil
            guard self.doubleTapState == next else { return }
            self.doubleTapState = .idle
            self.syncSecondaryCancelMonitors()
        }
        doubleTapExpiryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func handleDoubleTapInput(
        type: NSEvent.EventType,
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        timestamp: TimeInterval
    ) {
        guard configured, !paused, !recording,
              requestedAppPanelEnabled,
              requestedSettings.appPanelMode == .doubleTapRightCommand,
              appPanelRegistered else { return }
        switch type {
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
            setDoubleTapState(.idle)
            syncSecondaryCancelMonitors()
            return
        case .flagsChanged:
            break
        default:
            return
        }
        guard keyCode == Self.rightCommandKeyCode else {
            setDoubleTapState(.idle)
            syncSecondaryCancelMonitors()
            return
        }
        let relevant = modifierFlags.intersection(Self.relevantModifiers)
        if relevant == [.command] {
            switch doubleTapState {
            case .idle:
                setDoubleTapState(.firstDown(at: timestamp))
            case .firstUp(let upTime):
                let gap = timestamp - upTime
                setDoubleTapState((gap >= 0 && gap <= Self.maxDoubleTapGap)
                    ? .secondDown(at: timestamp)
                    : .firstDown(at: timestamp))
            case .firstDown, .secondDown:
                setDoubleTapState(.idle)
            }
        } else if relevant.isEmpty {
            switch doubleTapState {
            case .firstDown(let downTime):
                let hold = timestamp - downTime
                setDoubleTapState((hold >= 0 && hold <= Self.maxTapHold)
                    ? .firstUp(at: timestamp)
                    : .idle)
            case .secondDown(let downTime):
                let hold = timestamp - downTime
                setDoubleTapState(.idle)
                if hold >= 0 && hold <= Self.maxTapHold {
                    onTrigger?(.action(.toggleAppPanel))
                }
            case .idle, .firstUp:
                setDoubleTapState(.idle)
            }
        } else {
            setDoubleTapState(.idle)
        }
        syncSecondaryCancelMonitors()
    }

    func handleSlotHoldInput(type: NSEvent.EventType, modifierFlags: NSEvent.ModifierFlags) {
        guard configured, !paused, !recording, requestedTaskbarEnabled, requestedSettings.taskbarSlotModifier != .off else { return }
        let expected = NSEvent.ModifierFlags(rawValue: UInt(requestedSettings.taskbarSlotModifier.modifierMask))
        let relevant = modifierFlags.intersection(Self.relevantModifiers)
        switch type {
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
            if slotHoldWork != nil || slotOverlayVisible || relevant == expected {
                slotHoldCancelled = true
                cancelSlotOverlay()
            }
        case .flagsChanged:
            if relevant == expected {
                guard !slotOverlayVisible, !slotHoldCancelled, slotHoldWork == nil else { return }
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.slotHoldWork = nil
                    guard self.configured, !self.paused, !self.recording,
                          self.requestedTaskbarEnabled,
                          !self.slotHoldCancelled,
                          self.requestedSettings.taskbarSlotModifier != .off else { return }
                    self.showSlotOverlay()
                }
                slotHoldWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.slotHoldDelay, execute: work)
            } else {
                slotHoldWork?.cancel()
                slotHoldWork = nil
                if relevant.isEmpty {
                    slotHoldCancelled = false
                }
                if slotOverlayVisible {
                    cancelSlotOverlay()
                }
            }
        default:
            break
        }
        syncSecondaryCancelMonitors()
    }

    private func showSlotOverlay() {
        guard !slotOverlayVisible else { return }
        slotOverlayVisible = true
        slotReleaseSafetyTimer?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.slotOverlayVisible else { return }
                let expected = self.requestedSettings.taskbarSlotModifier.modifierMask
                let mask = UInt64(
                    CGEventFlags.maskShift.rawValue |
                    CGEventFlags.maskControl.rawValue |
                    CGEventFlags.maskAlternate.rawValue |
                    CGEventFlags.maskCommand.rawValue |
                    CGEventFlags.maskSecondaryFn.rawValue
                )
                let current = CGEventSource.flagsState(.combinedSessionState).rawValue & mask
                if current != expected {
                    if current == 0 { self.slotHoldCancelled = false }
                    self.cancelSlotOverlay()
                }
            }
        }
        timer.tolerance = 0.05
        slotReleaseSafetyTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        onSlotOverlayChanged?(true)
    }

    private func handleNSEvent(_ event: NSEvent) {
        let keyCode: UInt16
        switch event.type {
        case .flagsChanged, .keyDown:
            keyCode = event.keyCode
        default:
            keyCode = 0
        }
        handleDoubleTapInput(
            type: event.type,
            keyCode: keyCode,
            modifierFlags: event.modifierFlags,
            timestamp: event.timestamp
        )
        handleSlotHoldInput(type: event.type, modifierFlags: event.modifierFlags)
    }

    private func installEventMonitors() -> Bool {
        let mask: NSEvent.EventTypeMask = [.flagsChanged]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.handleNSEvent(event) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.handleNSEvent(event) }
            return event
        }
        guard globalMonitor != nil, localMonitor != nil else {
            if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
            if let localMonitor { NSEvent.removeMonitor(localMonitor) }
            globalMonitor = nil
            localMonitor = nil
            removeSecondaryCancelMonitors()
            return false
        }
        syncSecondaryCancelMonitors()
        return true
    }

    private func syncSecondaryCancelMonitors() {
        let needsCancel = configured && !paused && !recording && globalMonitor != nil && localMonitor != nil && (
            (requestedAppPanelEnabled && requestedSettings.appPanelMode == .doubleTapRightCommand && appPanelRegistered && doubleTapState != .idle) ||
            (requestedTaskbarEnabled && requestedSettings.taskbarSlotModifier != .off && (slotHoldWork != nil || slotOverlayVisible))
        )
        if needsCancel {
            guard secondaryGlobalMonitor == nil, secondaryLocalMonitor == nil else { return }
            let mask: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
            secondaryGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
                MainActor.assumeIsolated { self?.handleNSEvent(event) }
            }
            secondaryLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                MainActor.assumeIsolated { self?.handleNSEvent(event) }
                return event
            }
        } else {
            removeSecondaryCancelMonitors()
        }
    }

    private func removeSecondaryCancelMonitors() {
        if let secondaryGlobalMonitor { NSEvent.removeMonitor(secondaryGlobalMonitor) }
        if let secondaryLocalMonitor { NSEvent.removeMonitor(secondaryLocalMonitor) }
        secondaryGlobalMonitor = nil
        secondaryLocalMonitor = nil
    }

    private func registerSingleHotKey(
        id: UInt32,
        combo: KeyCombo,
        context: UnsafeMutableRawPointer
    ) -> (OSStatus, (() -> Void)?) {
        if let registerHotKey {
            return registerHotKey(id, combo, context)
        }
        if carbonEventHandler == nil {
            let types = [
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
            ]
            var handler: EventHandlerRef?
            let installResult = InstallEventHandler(
                GetApplicationEventTarget(),
                globalHotKeyHandler,
                types.count,
                types,
                context,
                &handler
            )
            guard installResult == noErr, let handler else {
                return (installResult, nil)
            }
            carbonEventHandler = handler
        }

        var hotKeyRef: EventHotKeyRef?
        let result = RegisterEventHotKey(
            combo.keyCode,
            combo.carbonModifiers,
            EventHotKeyID(signature: globalHotKeySignature, id: id),
            GetApplicationEventTarget(),
            UInt32(kEventHotKeyExclusive),
            &hotKeyRef
        )
        guard result == noErr, let hotKeyRef else {
            return (result, nil)
        }
        return (noErr, {
            UnregisterEventHotKey(hotKeyRef)
        })
    }

    private func unregister() {
        cancelSlotOverlay()
        slotHoldCancelled = false
        slotOverlayMonitorPendingPermission = false
        slotOverlayMonitorFailed = false
        leasedHotKeyID = nil
        for release in unregisterHotKeys { release() }
        unregisterHotKeys.removeAll()
        if let carbonEventHandler {
            RemoveEventHandler(carbonEventHandler)
            self.carbonEventHandler = nil
        }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        removeSecondaryCancelMonitors()
        triggerByID.removeAll()
        pressedHotKeyIDs.removeAll()
        registeredSlotNumbers.removeAll()
        setDoubleTapState(.idle)
    }

    private static func errorDescription(for status: OSStatus) -> String {
        if status == OSStatus(eventHotKeyExistsErr) {
            return L10n.tr("Already in use by macOS or another app.")
        }
        return L10n.fmt("Shortcut unavailable (error %lld).", Int(status))
    }
}
