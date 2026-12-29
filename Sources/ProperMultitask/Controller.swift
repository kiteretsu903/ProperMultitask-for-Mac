import AppKit
import SwiftUI
import TaskbarCore

@MainActor final class TaskbarController {
    let service = WindowService()
    let snapshots: SnapshotService
    let settings: Settings
    let rectangle: RectangleCompatibility
    let stateDirectory: URL
    let preview: PreviewController
    lazy var clipboard = ClipboardController(host: self, loadKey: { try ClipboardCrypto.loadKey(create: $0) })
    let stickies: StickiesController
    let runningAppsMonitor = RunningAppsMonitor()
    let runningApps = RunningAppsController()
    private(set) var verifiedWindowLaunches: [Int32: TimeInterval] = [:]
    var verifiedWindowPIDs: Set<Int32> { liveVerifiedWindowPIDs() }
    private(set) var cachedRunningAppsSnapshot = RunningAppsSnapshot.empty
    enum FocusFeedback: Equatable {
        case focused(WindowIdentity)
        case minimized(WindowIdentity)
    }
    private(set) var focusFeedback: FocusFeedback?
    private(set) var focusFeedbackRevision = 0
    // Keep the marker through the restore animation and require sustained AX agreement.
    private var focusFeedbackStarted: TimeInterval = 0
    private var focusFeedbackMatchingSince: TimeInterval?
    private var focusFeedbackMatches = 0
    private var focusFeedbackProbe: DispatchWorkItem?
    private var capsuleActionRevision = 0
    private var capsuleActionPermit = WindowService.ActionPermit()
    @discardableResult
    private func beginCapsuleAction() -> (revision: Int, permit: WindowService.ActionPermit) {
        capsuleActionPermit.cancel()
        let permit = WindowService.ActionPermit()
        capsuleActionPermit = permit
        capsuleActionRevision &+= 1
        return (capsuleActionRevision, permit)
    }
    let shelf: ShelfPortal
    private let allowSystemIntegration: Bool
    let writeStatusFile: Bool
    let globalGesture = ShelfGlobalGesture()
    let windowGesture = WindowGlobalGesture()
    lazy var windowSwitcher = WindowSwitcher(controller:self)
    let globalShortcut: GlobalShortcutManager
    private(set) var slotBadgeDisplayID: UInt32?
    let loginLaunch: LoginLaunchService
    private(set) var launchedAtLogin = false
    private var openingInputSuspensions = Set<Notification.Name>()
    private var openingInputSuspended: Bool { !openingInputSuspensions.isEmpty }
    private var shortcutRecording = false
    private var openingInputsStopped = false
    private struct WakeInputRetry: OptionSet {
        let rawValue: Int
        static let shortcut = Self(rawValue: 1 << 0)
        static let gestureRegistration = Self(rawValue: 1 << 1)
        static let gestureDevices = Self(rawValue: 1 << 2)
        static let windowGestureRegistration = Self(rawValue: 1 << 3)
        static let windowGestureDevices = Self(rawValue: 1 << 4)
    }
    private var pendingWakeInputRetries: WakeInputRetry = []
    private var wakeInputRetryWork: DispatchWorkItem?
    private let statusWriter = StatusSnapshotWriter()
    private lazy var orderWriter: StateFileWriter<TaskbarOrder> = {
        let url = orderURL
        let writer = StateFileWriter<TaskbarOrder>(label: "app.propermultitask.order-writer") { order in
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),withIntermediateDirectories: true)
            try JSONEncoder().encode(order).write(to: url,options: .atomic)
        }
        writer.onFailure = { [weak self] error in self?.notice = L10n.fmt("Could not save taskbar order: %@", error.localizedDescription) }
        return writer
    }()
    private(set) lazy var motionWork: MotionWorkGate = {
        let gate = MotionWorkGate()
        gate.shouldDefer = { [weak self] in self?.shelf.presentationAnimating == true }
        gate.shouldDeferInventory = { [weak self] in self?.shelf.presentationDefersInventory == true }
        return gate
    }()
    let workArea = WorkAreaController()
    let fileDragProbe = TaskbarFileDragProbe()
    let badgeReader = AppBadgeReader()
    var badgeTimer: Timer?
    var displays: [DisplayState] = []
    var windows: [TrackedWindow] = []
    private(set) var appIcons: [TaskbarAppIdentity:NSImage] = [:]
    private var pinnedIcons: [String:NSImage] = [:]
    var onStatusMenuChange: (() -> Void)?
    private var handlingSpaceChange = false
    var windowOrder = TaskbarOrder()
    var reorderDisplayID: UInt32?
    var orderURL: URL { stateDirectory.appendingPathComponent("window-order.json") }
    var panels: [UInt32: BarPanel] = [:]
    let desktopPanelCache = DesktopPanelCache()
    var activeSpaces: [String: UInt64] = [:]
    private let readActiveSpaces: () -> [String: ActiveSpace]
    private let separateSpaces: Bool
    private(set) var pendingSpaceTransitions: [UInt32:ActiveSpace.Kind] = [:]
    private(set) var desktopDiscoveryPending = Set<UInt32>()
    private var deferredDesktopDiscovery: [UInt32:Set<Int32>] = [:]
    private var deferredDiscoveryUpdates = Set<UInt32>()
    private(set) var nativeFullscreenSpaces: [UInt32:UInt64] = [:]
    private(set) var spaceRevision: UInt64 = 0
    private(set) var lastSpaceTransition: [String: Any] = [:]
    var notice = ""
    var settingsWindow: SettingsWindow?
    lazy var permissionGuide = PermissionGuide(controller: self)
    var onboarding: Onboarding?

    private var lastAccessibilityGranted = WindowControlPermission.granted
    private var isReconcilingUnifiedExclusions = false
    private let overflowMenuPresenter = AppContextMenuPresenter()
    var scanInFlight = false
    var refreshSchedule = RefreshSchedule()
    private(set) var inventoryRevision: UInt64 = 0
    private var inventoryStopped = false
    var debounce: DispatchWorkItem?
    var hover: DispatchWorkItem?
    private var previewHoverRevision = 0
    private weak var previewHoverButton: TaskButton?
    private weak var previewAnchorButton: TaskButton?
    private var previewHoverWindows: [WindowIdentity] = []
    private var suppressedPreviewCapsule: (displayID: UInt32,key: String)?
    private var suppressedUtilityHover: (displayID: UInt32, kind: HoverPopoverKind)?
    var previewDismissTimer: Timer?
    var previewOutsideSince: TimeInterval?
    private var previewWarmup: Task<Void,Never>?
    var hoverDisplayID: UInt32?
    var fullscreenDetector = FullscreenDetector()
    var fullscreenFollowup: DispatchWorkItem?
    var admissionFollowup: DispatchWorkItem?
    private var admissionFollowupPIDs: Set<Int32>?
    struct PendingAXRetryState {
        var attempts: Int
        var startedAt: TimeInterval
        var launched: TimeInterval?
        var work: DispatchWorkItem?
    }
    var pendingAXRetries: [Int32: PendingAXRetryState] = [:]
    private static let pendingAXBackoff: [TimeInterval] = [0.04, 0.06, 0.10, 0.20]
    private static let pendingAXMaxAttempts = 25
    private static let pendingAXMaxDuration: TimeInterval = 8.0
    private var latencyActivity: NSObjectProtocol?
    var fullscreenReveal: [UInt32: FullscreenReveal] = [:]
    var fullscreenPointerTimer: Timer?
    var trackingMenu = false
    var timer: Timer?
    var validityTimer: Timer?
    private var validityTimerInterval: TimeInterval = 0
    private var validityBurstUntil: TimeInterval = 0
    private var badgeTimerInterval: TimeInterval = 0
    private var lastBadgeRefreshAt: TimeInterval = 0
    private var lastActivityAt: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var systemAsleep = false
    private var watchdogStarted = false
    private var hasRenderedInitialScan = false
    var missing: [WindowIdentity: Int] = [:]
    var scanCount = 0
    var tokens: [NSObjectProtocol] = []
    private var inputSourceObserver: NSObjectProtocol?
    private var lockObserver: NSObjectProtocol?
    private var unlockObserver: NSObjectProtocol?
    var runningAppsObserver: NSKeyValueObservation?
    private var appearanceObserver: NSKeyValueObservation?
    private var runningBundleIDs = Set<String>()
    var globalMouseMonitor: Any?
    private var globalMotionMonitor: Any?
    var localMouseMonitor: Any?
    private enum MouseMonitorScope: Equatable { case none, taskbar, switcher, shelf }
    private var mouseMonitorScope: MouseMonitorScope = .none
    private var appliedRenderingMode: SurfaceRenderingMode = .normal
    private var appliedTheme = ""
    private var appliedOverlayOpacity: Double = 0
    private var appliedRectangleBarHeight: Double = 0
    private var appliedTaskbarEnabled = true
    private var appliedAppPanelEnabled = true
    private var appliedWindowSwitcherEnabled = true

    var sharedWindowInventoryActive: Bool {
        settings.taskbarEnabled || settings.windowSwitcherEnabled
    }
    var screenRecordingRequired: Bool {
        // Group and overflow clicks still preview windows when hover is off.
        sharedWindowInventoryActive
    }
    var appPanelPinchActive: Bool {
        settings.appPanelEnabled && settings.shelfGestureEnabled
    }

    init(stateDirectory: URL, settingsSuite: String? = nil, writeStatusFile: Bool = false,
         readActiveSpaces: (() -> [String: ActiveSpace])? = nil,
         snapshotService: SnapshotService? = nil,
         separateSpaces: Bool = NSScreen.screensHaveSeparateSpaces, globalShortcutService: GlobalShortcutManager? = nil) {
        snapshots = snapshotService ?? SnapshotService()
        self.stateDirectory = stateDirectory
        self.separateSpaces = separateSpaces
        self.writeStatusFile = writeStatusFile
        self.readActiveSpaces = readActiveSpaces ?? { PrivateWindowAPI.shared.activeSpaceStates() }
        let allowSystemIntegration = settingsSuite == nil
        self.allowSystemIntegration = allowSystemIntegration
        shelf = ShelfPortal(directory: stateDirectory)
        stickies = StickiesController(url: stateDirectory.appendingPathComponent("stickies.json"))
        settings = Settings(suite: settingsSuite)
        preview = PreviewController(settings:settings)
        let snapshotConsumers = settings.taskbarEnabled || settings.windowSwitcherEnabled
        snapshots.stageManagerProtection = snapshotConsumers && settings.previewStageManagerProtection
        snapshots.smallQuality = settings.previewSmallQuality
        snapshots.maximumCacheBytes = (snapshotConsumers && settings.previewImageCaching) ? SnapshotService.defaultMaximumCacheBytes : 0
        snapshots.preferredThumbnailHeight = settings.previewHeight
        rectangle = RectangleCompatibility(directory: stateDirectory,allowed: allowSystemIntegration)
        globalShortcut = globalShortcutService ?? GlobalShortcutManager(directory:stateDirectory,allowSystemOverride:allowSystemIntegration)
        loginLaunch = LoginLaunchService(allowed:allowSystemIntegration)
        do {
            windowOrder = try JSONDecoder().decode(TaskbarOrder.self, from: Data(contentsOf: orderURL))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
        } catch {
            notice = L10n.fmt("Could not load taskbar order: %@", error.localizedDescription)
        }
    }
    func start(launchedAtLogin: Bool = false) {
        self.launchedAtLogin = launchedAtLogin
        if latencyActivity == nil {
            latencyActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Keep taskbar window lifecycle responsive"
            )
        }
        appliedRenderingMode = settings.style.renderingMode
        appliedTheme = settings.theme
        appliedOverlayOpacity = settings.backgroundOpacity
        appliedTaskbarEnabled = settings.taskbarEnabled
        appliedAppPanelEnabled = settings.appPanelEnabled
        appliedWindowSwitcherEnabled = settings.windowSwitcherEnabled
        appliedRectangleBarHeight = (!settings.taskbarEnabled || settings.autoHideTaskbar) ? 0 : settings.barStyle.metrics.barHeight
        snapshots.stageManagerProtection = screenRecordingRequired && settings.previewStageManagerProtection
        snapshots.maximumCacheBytes = (screenRecordingRequired && settings.previewImageCaching) ? SnapshotService.defaultMaximumCacheBytes : 0
        fileDragProbe.changed = { [weak self] in self?.updateMousePassthrough() }
        preview.onRequestPermission = { [weak self] in self?.permissionGuide.begin(.previews) }
        preview.onActivityChanged = { [weak self] in
            self?.syncPreviewCacheActivity()
            self?.previewInteractionChanged()
        }
        preview.onGeometryChanged = { [weak self] in
            self?.preview.reconcileFullSizeHover()
            self?.previewInteractionChanged()
        }
        service.scanPublication.shouldDefer = { [weak self] in self?.shelf.presentationDefersInventory == true }
        shelf.onSettings = { [weak self] in self?.showSettings(page: .general) }
        shelf.openerContextMenu = { [weak self] in self?.appsContextMenu() }
        shelf.onManageCategories = { [weak self] group in
            guard let self else { return }
            self.showSettings(page:.launchpad); self.settingsWindow?.showCategoryManager(selecting:group)
        }
        shelf.onCategoriesChanged = { [weak self] in
            guard let self else { return }
            self.reconcileUnifiedExclusions()
            self.settingsWindow?.updateStatus()
            self.onStatusMenuChange?()
        }
        shelf.isPinnedToTaskbar = { [weak self] id in self?.settings.pinnedTaskbarApps.contains(id) ?? false }
        shelf.onTogglePinToTaskbar = { [weak self] id in self?.togglePinApp(id) }
        shelf.onVisibilityUpdated = { [weak self] ids, hidden in self?.syncUnifiedExclusionsFromShelf(ids,hidden:hidden) }
        shelf.onAlertAction = { [weak self] id in self?.performSetupAlertAction(id) }
        shelf.onIgnoreAlert = { [weak self] id in self?.ignoreSetupAlert(id) }
        shelf.onIgnoreAllAlerts = { [weak self] in self?.ignoreAllSetupAlerts() }
        shelf.onRefreshSetupAlerts = { [weak self] in self?.refreshSetupAlerts() }
        shelf.onPersistenceChanged = { [weak self] in self?.settingsWindow?.updateStatus() }
        shelf.requestBadgeRefresh = { [weak self] in self?.refreshNotificationBadges() }
        badgeReader.changed = { [weak self] in
            guard let self else { return }
            if self.settings.appPanelEnabled {
                self.shelf.updateNotificationBadges(self.badgeReader.badges)
            }
            if self.settings.taskbarEnabled && self.settings.taskbarNotificationBadges { self.render() }
        }
        shelf.configureNotificationBadges(enabled: settings.appPanelEnabled && settings.shelfNotificationBadges, badges: badgeReader.badges)
        if settings.appPanelEnabled && settings.shelfNotificationBadges {
            lastBadgeRefreshAt = ProcessInfo.processInfo.systemUptime
            badgeReader.refresh()
        }
        scheduleBadgeTimerIfNeeded()
        shelf.onVisibilityChange = { [weak self] visible, displayID in
            guard let self else { return }
            self.globalGesture.updateVisible(visible, displayID: displayID)
            self.windowGesture.updateVisibleShelf(visible)
            if !self.settings.taskbarEnabled {
                self.syncMouseMonitors()
            }
            self.scheduleBadgeTimerIfNeeded()
        }
        shelf.onPresenceChange = { [weak self] presence in
            guard let self else { return }
            guard !self.handlingSpaceChange else { return }
            if presence.occupiesTaskbar {
                self.clipboard.hide(animated: false)
                self.globalShortcut.cancelSlotOverlay()
                self.cancelPreviewHover(); self.preview.hide(); self.stickies.hide(animated: false); self.runningApps.hide(animated: false)
            }
            if self.settings.taskbarEnabled {
                self.updateFullscreenReveal(renderChanges: false); self.render()
            } else {
                self.syncMouseMonitors()
            }
            self.scheduleBadgeTimerIfNeeded()
        }
        stickies.onWillPresent = { [weak self] in
            self?.clipboard.hide(animated: false)
            self?.globalShortcut.cancelSlotOverlay()
            self?.cancelPreviewHover()
            self?.preview.hide()
            self?.runningApps.hide(animated: false)
            if self?.shelf.occupied == true { self?.shelf.dismiss(.escape) }
        }
        stickies.onPresentationChanged = { [weak self] in
            guard let self else { return }
            self.syncGlobalMotion(at: NSEvent.mouseLocation)
            self.updateFullscreenReveal(renderChanges: false)
            if self.settings.autoHideTaskbar || !self.fullscreenHiddenDisplays.isEmpty {
                self.render()
            }
            self.updateStickiesButtonSelection()
        }
        stickies.onDataChanged = { [weak self] in
            guard let settingsWindow = self?.settingsWindow, settingsWindow.window.isVisible else { return }
            settingsWindow.updateStatus()
        }
        stickies.onOpenSettings = { [weak self] in
            self?.showSettings(page: .stickies)
        }
        stickies.onCardHeightChanged = { [weak self] height in
            self?.settings.stickiesCardHeight = height
        }
        stickies.setEnabled(settings.taskbarEnabled && settings.stickiesEnabled, style: settings.style, cardSize: settings.stickiesCardSize,
                            customCardHeight: settings.stickiesCardHeight.map { CGFloat($0) })
        stickies.start()
        clipboard.onPresentationChanged = { [weak self] in
            guard let self else { return }
            self.syncGlobalMotion(at:NSEvent.mouseLocation)
            self.updateFullscreenReveal(renderChanges:false)
            for (id,bar) in self.panels {
                bar.clipboardButton.selected = self.clipboard.locked && self.clipboard.displayID == id
                bar.clipboardButton.applyStyle(self.settings.barStyle)
            }
            if self.settings.autoHideTaskbar { self.render() }
        }
        clipboard.start()
        runningAppsMonitor.onChange = { [weak self] in self?.handleRunningAppsChanged() }
        runningApps.snapshotProvider = { [weak self] in self?.currentRunningAppsSnapshot() ?? .empty }
        runningApps.iconProvider = { [weak self] entry in
            self?.runningAppsMonitor.icon(for: entry) ?? TaskbarIconCache.fallbackApplicationIcon
        }
        runningApps.onRefreshBackgroundApps = { [weak self] in self?.runningAppsMonitor.refreshBackgroundApps() }
        runningApps.onWillPresent = { [weak self] in
            self?.clipboard.hide(animated: false)
            self?.globalShortcut.cancelSlotOverlay()
            self?.cancelPreviewHover()
            self?.preview.hide()
            self?.stickies.hide(animated: false)
            if self?.shelf.occupied == true { self?.shelf.dismiss(.escape) }
        }
        runningApps.onPresentationChanged = { [weak self] in
            guard let self else { return }
            self.syncGlobalMotion(at: NSEvent.mouseLocation)
            self.updateFullscreenReveal(renderChanges: false)
            if self.settings.autoHideTaskbar || !self.fullscreenHiddenDisplays.isEmpty {
                self.render()
            }
            self.updateRunningAppsButtonSelection()
        }
        runningApps.onOpenApp = { [weak self] entry in self?.runningAppsMonitor.openApp(entry) }
        runningApps.onQuitApp = { [weak self] entry, force in
            guard let self else { return }
            self.runningAppsMonitor.quitApp(
                entry,
                force: force,
                stopBackgroundAfterExit: self.settings.stopBackgroundOnQuit
            )
        }
        runningApps.onStopBackgroundApp = { [weak self] entry, force in self?.runningAppsMonitor.stopBackgroundApp(entry, force: force) }
        runningApps.onOpenBackgroundActivitySettings = { [weak self] in self?.runningAppsMonitor.openBackgroundActivitySettings() }
        runningAppsMonitor.onBackgroundStopFailure = { [weak self] entry in
            self?.runningApps.handleBackgroundStopFailure(entry)
        }
        runningApps.onQuitAllWindowless = { [weak self] presentedTargets in
            self?.quitAllPresentedWindowless(presentedTargets)
        }
        runningApps.contextMenuProvider = { [weak self] entry in
            self?.runningAppsEntryContextMenu(entry) ?? AppMenu()
        }
        let runningAppsActive = settings.taskbarEnabled && settings.runningAppsEnabled
        runningAppsMonitor.setActive(runningAppsActive)
        runningApps.setEnabled(runningAppsActive, style: settings.style)
        if runningAppsActive {
            _ = currentRunningAppsSnapshot()
        }
        shelf.configure(settings.shelfConfiguration,alignment: settings.barAlignment,appearance: settings.shelfAppearance,animation: settings.shelfAnimation,style: settings.style,showMostUsed: settings.shelfShowMostUsed,centeredPresentation: !settings.taskbarEnabled,allowTaskbarPinning: settings.taskbarEnabled)
        if settings.appPanelEnabled { shelf.start() }
        workArea.configure(enabled: settings.taskbarEnabled && settings.keepTaskbarSpaceClear && !settings.autoHideTaskbar)
        displays = DisplayState.read()
        if !settings.taskbarEnabled && settings.windowSwitcherEnabled {
            activeSpaces = readActiveSpaces().mapValues(\.id)
        }
        service.onInventoryEvent = { [weak self] event in self?.scheduleRefresh(event) }
        settings.changed = { [weak self] in
            guard let self else { return }
            self.onboarding?.model.refresh()
            let previousInventoryActive = self.appliedTaskbarEnabled || self.appliedWindowSwitcherEnabled
            let taskbarChanged = self.appliedTaskbarEnabled != self.settings.taskbarEnabled
            let appPanelChanged = self.appliedAppPanelEnabled != self.settings.appPanelEnabled
            let switcherChanged = self.appliedWindowSwitcherEnabled != self.settings.windowSwitcherEnabled
            self.appliedTaskbarEnabled = self.settings.taskbarEnabled
            self.appliedAppPanelEnabled = self.settings.appPanelEnabled
            self.appliedWindowSwitcherEnabled = self.settings.windowSwitcherEnabled
            let nextInventoryActive = self.sharedWindowInventoryActive
            if appPanelChanged && !self.settings.appPanelEnabled {
                self.shelf.disable()
            } else if taskbarChanged && self.shelf.occupied {
                self.shelf.dismiss(.taskbarRebuild)
            }
            if taskbarChanged { self.clipboard.monitor.configure() }
            if taskbarChanged && !self.settings.taskbarEnabled {
                self.clipboard.hide(animated: false)
                self.disableTaskbarSurface()
            }
            if previousInventoryActive && !nextInventoryActive {
                self.snapshots.stopProtectedPreviews()
                self.snapshots.updateWindowStates([])
                self.snapshots.retain([])
                self.pauseWindowInventory()
            }
            let snapshotConsumers = self.screenRecordingRequired
            self.snapshots.stageManagerProtection = snapshotConsumers && self.settings.previewStageManagerProtection
            self.snapshots.smallQuality = self.settings.previewSmallQuality
            self.snapshots.maximumCacheBytes = (snapshotConsumers && self.settings.previewImageCaching) ? SnapshotService.defaultMaximumCacheBytes : 0
            self.snapshots.preferredThumbnailHeight = self.settings.previewHeight
            if !snapshotConsumers {
                self.snapshots.stopProtectedPreviews()
                self.snapshots.retain([])
            }
            let pinnedSet = Set(self.settings.pinnedTaskbarApps)
            self.pinnedIcons = self.pinnedIcons.filter { pinnedSet.contains($0.key) }
            let modeChanged = self.appliedRenderingMode != self.settings.style.renderingMode
            let themeChanged = self.appliedTheme != self.settings.theme
            let overlayChanged = self.appliedOverlayOpacity != self.settings.backgroundOpacity
            self.appliedRenderingMode = self.settings.style.renderingMode
            self.appliedTheme = self.settings.theme
            self.appliedOverlayOpacity = self.settings.backgroundOpacity
            self.shelf.configure(self.settings.shelfConfiguration,alignment: self.settings.barAlignment,appearance: self.settings.shelfAppearance,animation: self.settings.shelfAnimation,style: self.settings.style,showMostUsed: self.settings.shelfShowMostUsed,centeredPresentation: !self.settings.taskbarEnabled,allowTaskbarPinning: self.settings.taskbarEnabled)
            if appPanelChanged && self.settings.appPanelEnabled {
                self.shelf.start()
            }
            if switcherChanged && self.settings.windowSwitcherEnabled {
                // A scan started before enablement must not seed the switcher's window order.
                self.inventoryRevision &+= 1
            }
            self.configureOpeningShortcut()
            let shelfBadgesEnabled = self.settings.appPanelEnabled && self.settings.shelfNotificationBadges
            let taskbarBadgesEnabled = self.settings.taskbarEnabled && self.settings.taskbarNotificationBadges
            self.shelf.configureNotificationBadges(enabled: shelfBadgesEnabled, badges: self.badgeReader.badges)
            if taskbarBadgesEnabled || (shelfBadgesEnabled && self.shelf.intent.wantsVisible) {
                self.refreshNotificationBadges()
            } else if !shelfBadgesEnabled {
                self.clearNotificationBadges()
            }
            self.scheduleBadgeTimerIfNeeded()
            let nextRectangleBarHeight = (!self.settings.taskbarEnabled || self.settings.autoHideTaskbar) ? 0 : self.settings.barStyle.metrics.barHeight
            let rectangleHeightChanged = self.appliedRectangleBarHeight != nextRectangleBarHeight
            self.appliedRectangleBarHeight = nextRectangleBarHeight
            if rectangleHeightChanged {
                self.rectangle.handleExplicitHeightChange(self)
            } else {
                self.rectangle.refresh(self)
            }
            self.workArea.configure(enabled: self.settings.taskbarEnabled && self.settings.keepTaskbarSpaceClear && !self.settings.autoHideTaskbar)
            self.stickies.setEnabled(self.settings.taskbarEnabled && self.settings.stickiesEnabled, style: self.settings.style, cardSize: self.settings.stickiesCardSize,
                                     customCardHeight: self.settings.stickiesCardHeight.map { CGFloat($0) })
            let runningAppsActive = self.settings.taskbarEnabled && self.settings.runningAppsEnabled
            self.runningAppsMonitor.setActive(runningAppsActive)
            self.runningApps.setEnabled(runningAppsActive, style: self.settings.style)
            if runningAppsActive {
                let updatedRunningSnapshot = self.currentRunningAppsSnapshot()
                if self.runningApps.isVisible {
                    self.runningApps.updateSnapshot(updatedRunningSnapshot)
                }
            } else {
                self.cachedRunningAppsSnapshot = .empty
            }
            self.syncMouseMonitors()
            if !previousInventoryActive && nextInventoryActive {
                self.service.resumeContentChecks()
                if !self.settings.taskbarEnabled {
                    self.activeSpaces = self.readActiveSpaces().mapValues(\.id)
                }
                self.scheduleCalibrationTimer()
                self.startValidityChecks()
                self.refresh()
            }
            if taskbarChanged && self.settings.taskbarEnabled {
                self.enableTaskbarSurface()
            } else if self.settings.taskbarEnabled {
                if switcherChanged && self.settings.windowSwitcherEnabled {
                    self.refresh()
                } else {
                    self.scheduleRefresh()
                }
                for id in Array(self.fullscreenReveal.keys) { self.fullscreenReveal[id]?.resetDwell() }
                self.updateFullscreenReveal(renderChanges: false)
                if modeChanged || themeChanged || overlayChanged {
                    self.cancelPreviewHover()
                    self.applyTaskbarAppearance()
                } else { self.preview.hide() }
                self.render()
                if appPanelChanged && self.settings.appPanelEnabled {
                    self.reconcileUnifiedExclusions()
                }
            }
            self.refreshSetupAlerts()
            self.settingsWindow?.updateStatus()
            self.writeStatus()
        }
        loginLaunch.changed = { [weak self] in self?.writeStatus(); self?.refreshSetupAlerts() }
        rectangle.changed = { [weak self] in
            self?.windowGesture.refreshEngineState()
            self?.writeStatus()
            self?.settingsWindow?.updateStatus()
        }
        rebuildPanels()
        shelf.onGestureInterruption = { [weak self] in self?.globalGesture.invalidateSession() }
        shelf.onGestureSettled = { [weak self] token in self?.globalGesture.completePresentation(token) }
        globalGesture.progress = { [weak self] sample in
            self?.handleShelfGestureProgress(sample,latestSample:{ [weak self] in
                self?.globalGesture.latestAuthorizedPose(for:sample)
            },firstDisplayInput:{ [weak self] in
                self?.globalGesture.firstDisplayInput(for:sample)
            })
        }
        if shelf.gestureDiagnosticsEnabled {
            globalGesture.diagnostic = { [weak self] name, details in self?.shelf.recordGestureDiagnostic(name,details:details) }
        }
        globalGesture.changed = { [weak self] in
            self?.startValidityChecks()
            self?.writeStatus()
            self?.refreshSetupAlerts()
        }
        windowGesture.changed = { [weak self] in
            self?.startValidityChecks()
            self?.writeStatus()
            self?.refreshSetupAlerts()
        }
        windowGesture.onMacOSTileDispatched = { [weak self] target, initialFrame, isCurrent in
            guard let self else { return }
            self.workArea.expediteNativeTile(target: target, initialFrame: initialFrame, controller: self, isCurrent: isCurrent)
        }
        globalShortcut.onTrigger = { [weak self] trigger in self?.handleGlobalShortcut(trigger) }
        globalShortcut.onSlotOverlayChanged = { [weak self] visible in self?.setTaskbarSlotBadgesVisible(visible) }
        globalShortcut.onWillAcquireSystemHotKeyLease = { [weak self] in self?.armShortcutRecoveryWatchdog() }
        globalShortcut.changed = { [weak self] in
            self?.startWatchdogIfNeeded()
            self?.writeStatus()
            self?.refreshSetupAlerts()
        }
        inputSourceObserver = DistributedNotificationCenter.default().addObserver(
            forName: KeyboardLayout.inputSourceChangedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateKeyboardLayout(KeyboardLayout.current()) }
        }
        updateKeyboardLayout(KeyboardLayout.current())
        configureOpeningShortcut()
        refreshSetupAlerts()
        syncMouseMonitors()
        for (name,active) in [(NSMenu.didBeginTrackingNotification,true),(NSMenu.didEndTrackingNotification,false)] {
            tokens.append(NotificationCenter.default.addObserver(forName: name,object: nil,queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.trackingMenu = active
                    if active && !self.preview.fullSize.selectionHeld { self.preview.fullSize.cancel() }
                    self.pointerDidMove()
                    if !active && self.settings.taskbarEnabled { self.resumeDesktopPreparationIfNeeded() }
                }
            })
        }
        scheduleCalibrationTimer()
        startValidityChecks()
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification, NSWorkspace.didHideApplicationNotification] {
            tokens.append(workspace.addObserver(forName: name,object: nil,queue: .main) { [weak self] note in
                MainActor.assumeIsolated { self?.workspaceInventoryEvent(note) }
            })
        }
        tokens.append(workspace.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification,object: nil,queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self,
                      (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == "com.apple.systempreferences" else { return }
                if self.settings.windowGesturesEnabled {
                    self.windowGesture.refreshSystemSettings()
                    self.windowGesture.refreshEngineState()
                }
                self.refreshSetupAlerts()
            }
        })
        tokens.append(workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,object: nil,queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.activeSpaceDidChange() }
        })
        runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        appearanceObserver = NSApplication.shared.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.inventoryStopped, self.settings.taskbarEnabled else { return }
                let style = self.settings.style
                guard style.followsSystemAppearance, !style.usesLiquidGlass else { return }
                self.applyTaskbarAppearance()
                self.runningApps.applyStyle(style)
                self.stickies.applyStyle(style, cardSize: self.settings.stickiesCardSize,
                                         customCardHeight: self.settings.stickiesCardHeight.map { CGFloat($0) })
            }
        }
        runningAppsObserver = NSWorkspace.shared.observe(\.runningApplications, options: []) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.inventoryStopped else { return }
                if self.settings.windowGesturesEnabled {
                    self.windowGesture.refreshEngineStateIfChanged()
                }
                guard self.settings.taskbarEnabled else { return }
                // Menu-bar apps can change a pin without a window or a launch notification.
                let current = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
                let previous = self.runningBundleIDs
                self.runningBundleIDs = current
                if self.settings.pinnedTaskbarApps.contains(where: { current.contains($0) != previous.contains($0) }) {
                    self.desktopPanelCache.contents.removeAll()
                    self.render()
                }
            }
        }
        tokens.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,object: nil,queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.recordActivity()
                self.retryWakeOpeningInputsIfNeeded()
                if self.settings.windowGesturesEnabled {
                    self.windowGesture.refreshSystemSettings()
                    self.windowGesture.refreshEngineState()
                }
                self.loginLaunch.refresh()
                self.refreshSetupAlerts()
                self.triggerValidityBurst()
                if (self.settings.taskbarEnabled && self.settings.taskbarNotificationBadges) || (self.settings.appPanelEnabled && self.settings.shelfNotificationBadges && self.shelf.intent.wantsVisible) {
                    self.refreshNotificationBadges()
                }
                self.scheduleBadgeTimerIfNeeded()
            }
        })
        tokens.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,object: nil,queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
            guard let self else { return }
            self.globalGesture.invalidateSession()
            self.windowGesture.invalidateSession()
            self.screenParametersDidChange(DisplayState.read())
            }
        })
        lockObserver = DistributedNotificationCenter.default().addObserver(
            forName:Notification.Name("com.apple.screenIsLocked"),object:nil,queue:.main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.clipboard.monitor.setLocked(true) }
        }
        unlockObserver = DistributedNotificationCenter.default().addObserver(
            forName:Notification.Name("com.apple.screenIsUnlocked"),object:nil,queue:.main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.clipboard.monitor.setLocked(false); self?.snapshots.recoverFirstFrames() }
        }
        for (sleep,wake) in [(NSWorkspace.willSleepNotification,NSWorkspace.didWakeNotification),
                             (NSWorkspace.screensDidSleepNotification,NSWorkspace.screensDidWakeNotification),
                             (NSWorkspace.sessionDidResignActiveNotification,NSWorkspace.sessionDidBecomeActiveNotification)] {
            tokens.append(workspace.addObserver(forName:sleep,object:nil,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.systemAsleep = true
                    self.clipboard.monitor.setAsleep(true)
                    self.timer?.invalidate(); self.timer = nil
                    self.badgeTimer?.invalidate(); self.badgeTimer = nil; self.badgeTimerInterval = 0
                    self.validityTimer?.invalidate(); self.validityTimer = nil; self.validityTimerInterval = 0
                    self.fullscreenPointerTimer?.invalidate(); self.fullscreenPointerTimer = nil
                    self.preview.hide(animated:false); self.stickies.hide(animated:false); self.runningApps.hide(animated:false); self.suspendOpeningInputs(sleep)
                }
            })
            tokens.append(workspace.addObserver(forName:wake,object:nil,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.resumeOpeningInputs(sleep)
                    guard !self.openingInputSuspended else { return }
                    self.systemAsleep = false
                    self.clipboard.monitor.setAsleep(false)
                    self.snapshots.recoverFirstFrames()
                    self.recordActivity()
                    self.scheduleCalibrationTimer()
                    self.scheduleBadgeTimerIfNeeded()
                    self.triggerValidityBurst()
                    self.startValidityChecks()
                    self.refresh()
                    if !self.sharedWindowInventoryActive { self.rectangle.refresh(self) }
                }
            })
        }
        refresh()
        if !settings.taskbarEnabled { rectangle.refresh(self) }
    }
    private func applyTaskbarAppearance() {
        preview.applyStyle(settings.style)
        // Include inactive desktops and retiring surfaces even during deferred layout.
        let bars = Array(panels.values) + Array(desktopPanelCache.panels.values)
            + Array(desktopPanelCache.fullscreen.values) + desktopPanelCache.retiring
        let style = settings.barStyle
        for bar in bars {
            bar.background.configure(style)
            if !bar.pinnedDivider.isHidden { bar.pinnedDivider.configure(style, size: bar.pinnedDivider.bounds.size) }
            (bar.buttons + [bar.shelfButton, bar.runningAppsButton, bar.stickiesButton, bar.clipboardButton]).forEach { $0.applyStyle(style) }
        }
    }
    private func syncMouseMonitors() {
        guard !inventoryStopped else { removeMouseMonitors(); return }
        let desired: MouseMonitorScope
        if settings.taskbarEnabled {
            desired = .taskbar
        } else if windowSwitcher.active {
            desired = .switcher
        } else if settings.appPanelEnabled && shelf.intent.wantsVisible {
            desired = .shelf
        } else {
            desired = .none
        }
        if desired == .none {
            removeMouseMonitors()
            return
        }
        if mouseMonitorScope != desired {
            removeMouseMonitors()
        }
        switch desired {
        case .taskbar:
            installMouseMonitors(
                events: [.mouseMoved,.leftMouseDown,.rightMouseDown,.leftMouseDragged,.rightMouseDragged,.leftMouseUp,.rightMouseUp,.otherMouseDown,.otherMouseUp],
                scope: .taskbar
            )
        case .switcher:
            installMouseMonitors(events: [.mouseMoved, .leftMouseDown], scope: .switcher)
        case .shelf:
            installMouseMonitors(events: [.mouseMoved], scope: .shelf)
        case .none:
            break
        }
    }
    private func installMouseMonitors(events: NSEvent.EventTypeMask, scope: MouseMonitorScope) {
        mouseMonitorScope = scope
        let globalNonMotion = events.subtracting(.mouseMoved)
        if !globalNonMotion.isEmpty, globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: globalNonMotion) { [weak self] event in
                MainActor.assumeIsolated { self?.pointerDidMove(event: event.type) }
            }
        }
        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                MainActor.assumeIsolated { self?.pointerDidMove(event: event.type) }; return event
            }
        }
        syncGlobalMotion(at: NSEvent.mouseLocation)
    }
    private func syncGlobalMotion(at point: NSPoint) {
        guard localMouseMonitor != nil else { return }
        // The bar's tracking area wakes us even over click-through gaps.
        // Hidden edges and open surfaces still need motion outside our windows.
        let needed = mouseMonitorScope == .shelf || mouseMonitorScope == .switcher || shelf.occupied || windowSwitcher.active ||
            preview.panel != nil || preview.isPreparing || clipboard.visible || stickies.isVisible || runningApps.isVisible ||
            !fullscreenHiddenDisplays.isEmpty || settings.autoHideTaskbar ||
            panels.values.contains { $0.isVisible && $0.frame.contains(point) }
        if needed, globalMotionMonitor == nil {
            globalMotionMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                MainActor.assumeIsolated { self?.pointerDidMove(event: event.type) }
            }
        } else if !needed, let monitor = globalMotionMonitor {
            NSEvent.removeMonitor(monitor)
            globalMotionMonitor = nil
        }
    }
    private func removeMouseMonitors() {
        mouseMonitorScope = .none
        if let monitor = globalMotionMonitor {
            NSEvent.removeMonitor(monitor)
            globalMotionMonitor = nil
        }
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
            localMouseMonitor = nil
        }
    }
    private func tearDownTaskbarPanels() {
        for panel in panels.values { panel.stopPresentation() }
        panels.removeAll()
        desktopPanelCache.removeAll()
        desktopPanelCache.needsDeferredPreparation = false
        fullscreenReveal.removeAll()
        fullscreenPointerTimer?.invalidate(); fullscreenPointerTimer = nil
        fileDragProbe.reset()
        fullscreenDetector.reset()
        slotBadgeDisplayID = nil
        reorderDisplayID = nil
        hoverDisplayID = nil
        suppressedPreviewCapsule = nil
        suppressedUtilityHover = nil
        desktopDiscoveryPending.removeAll()
        deferredDesktopDiscovery.removeAll()
        deferredDiscoveryUpdates.removeAll()
        pendingSpaceTransitions.removeAll()
        nativeFullscreenSpaces.removeAll()
    }
    private func pauseWindowInventory() {
        timer?.invalidate(); timer = nil
        validityBurstUntil = 0
        debounce?.cancel(); debounce = nil
        fullscreenFollowup?.cancel(); fullscreenFollowup = nil
        admissionFollowup?.cancel(); admissionFollowup = nil; admissionFollowupPIDs = nil
        for state in pendingAXRetries.values { state.work?.cancel() }
        pendingAXRetries.removeAll()
        focusFeedbackProbe?.cancel(); focusFeedbackProbe = nil; focusFeedback = nil
        capsuleActionPermit.cancel(); capsuleActionRevision &+= 1
        motionWork.cancelPending()
        _ = refreshSchedule.begin()
        inventoryRevision &+= 1
        service.resetObservers()
        service.stopContentChecks()
        windows.removeAll()
        verifiedWindowLaunches.removeAll()
        missing.removeAll()
        appIcons.removeAll()
        hasRenderedInitialScan = false
    }
    private func disableTaskbarSurface() {
        cancelPreviewHover()
        preview.hide(animated: false)
        runningApps.hide(animated: false)
        runningAppsMonitor.setActive(false)
        cachedRunningAppsSnapshot = .empty
        previewDismissTimer?.invalidate(); previewDismissTimer = nil; previewOutsideSince = nil
        fullscreenFollowup?.cancel(); fullscreenFollowup = nil
        tearDownTaskbarPanels()
        syncMouseMonitors()
    }
    private func enableTaskbarSurface() {
        syncMouseMonitors()
        runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        runningAppsMonitor.setActive(settings.runningAppsEnabled)
        if settings.runningAppsEnabled {
            _ = currentRunningAppsSnapshot()
        }
        preview.applyStyle(settings.style)
        rebuildTaskbarAfterHiding()
        scheduleCalibrationTimer()
        startValidityChecks()
        refresh()
        reconcileUnifiedExclusions()
    }
    func rebuildTaskbarAfterHiding() {
        let latestSpaces = readActiveSpaces()
        activeSpaces = [:]
        updateSpaceDestinations(latestSpaces.mapValues(\.id), states: latestSpaces)
        rebuildPanels()
    }
    private func armShortcutRecoveryWatchdog() {
        guard allowSystemIntegration, !watchdogStarted, let path = Bundle.main.executableURL else { return }
        watchdogStarted = true
        let p = Process(); p.executableURL = path
        p.arguments = ["--watchdog",String(getpid()),"--state-dir",stateDirectory.path]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch {
            watchdogStarted = false
            notice = L10n.tr("Crash recovery for the App Panel shortcut could not start.")
        }
    }
    private func startWatchdogIfNeeded() {
        guard globalShortcut.ownsSystemHotKeyLease else { return }
        armShortcutRecoveryWatchdog()
    }
    func recordShortcut(_ recording: Bool) {
        shortcutRecording = recording; configureOpeningShortcut()
    }
    var canRetryShortcuts: Bool {
        !openingInputsStopped && !openingInputSuspended && !shortcutRecording &&
            (globalShortcut.restorationRequired || globalShortcut.hasRegistrationFailure)
    }
    func retryShortcuts() {
        guard !openingInputsStopped, !openingInputSuspended, !shortcutRecording else { return }
        globalShortcut.configure(
            settings: settings.shortcutSettings,
            taskbarEnabled: settings.taskbarEnabled,
            appPanelEnabled: settings.appPanelEnabled,
            stickiesEnabled: settings.stickiesEnabled,
            runningAppsEnabled: settings.runningAppsEnabled,
            forceLaunchpadTakeover: true
        )
        startWatchdogIfNeeded()
    }
    func suspendOpeningInputs(_ reason: Notification.Name) {
        openingInputSuspensions.insert(reason)
        wakeInputRetryWork?.cancel(); wakeInputRetryWork = nil; pendingWakeInputRetries = []
        configureOpeningShortcut()
    }
    func resumeOpeningInputs(_ reason: Notification.Name) {
        openingInputSuspensions.remove(reason)
        configureOpeningShortcut()
        guard !openingInputSuspended else { return }
        scheduleWakeInputRetry()
    }
    private func scheduleWakeInputRetry() {
        wakeInputRetryWork?.cancel(); wakeInputRetryWork = nil
        pendingWakeInputRetries = desiredWakeInputRetries()
        guard !pendingWakeInputRetries.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.wakeInputRetryWork = nil
            guard !self.openingInputsStopped, !self.openingInputSuspended, !self.shortcutRecording else { return }
            self.performWakeInputRetries(clearOnReturn: false)
        }
        wakeInputRetryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: work)
    }
    func stopOpeningInputs() {
        openingInputsStopped = true; shortcutRecording = false
        wakeInputRetryWork?.cancel(); wakeInputRetryWork = nil; pendingWakeInputRetries = []
        windowSwitcher.configure(enabled: settings.windowSwitcherEnabled, paused: true, shortcut: settings.shortcutSettings.switcherShortcut)
        globalShortcut.stop(); globalGesture.stop(); windowGesture.stop()
    }
    func resumeOpeningInputs() { openingInputsStopped = false; configureOpeningShortcut() }
    private func desiredWakeInputRetries() -> WakeInputRetry {
        guard !openingInputsStopped, !openingInputSuspended, !shortcutRecording else { return [] }
        var needed: WakeInputRetry = []
        if appPanelPinchActive, !globalGesture.awaitingPermission {
            if !globalGesture.registered { needed.insert(.gestureRegistration) }
            else if globalGesture.deviceCount == 0 { needed.insert(.gestureDevices) }
        }
        if settings.windowGesturesEnabled, !windowGesture.awaitingPermission {
            if !windowGesture.registered { needed.insert(.windowGestureRegistration) }
            else if windowGesture.deviceCount == 0 { needed.insert(.windowGestureDevices) }
        }
        if globalShortcut.restorationRequired || globalShortcut.hasRegistrationFailure || globalShortcut.needsPermissionRetry {
            needed.insert(.shortcut)
        }
        return needed
    }
    private func performWakeInputRetries(clearOnReturn: Bool) {
        guard !pendingWakeInputRetries.isEmpty else { return }
        let desired = desiredWakeInputRetries()
        if pendingWakeInputRetries.contains(.gestureRegistration), desired.contains(.gestureRegistration) {
            configureOpeningGestureInput()
            if globalGesture.registered, globalGesture.deviceCount == 0 {
                pendingWakeInputRetries.insert(.gestureDevices)
            }
        }
        if pendingWakeInputRetries.contains(.gestureDevices), desiredWakeInputRetries().contains(.gestureDevices) {
            globalGesture.refreshDevicesIfMissing()
        }
        if pendingWakeInputRetries.contains(.windowGestureRegistration), desired.contains(.windowGestureRegistration) {
            configureWindowGestureInput()
            if windowGesture.registered, windowGesture.deviceCount == 0 {
                pendingWakeInputRetries.insert(.windowGestureDevices)
            }
        }
        if pendingWakeInputRetries.contains(.windowGestureDevices), desiredWakeInputRetries().contains(.windowGestureDevices) {
            windowGesture.refreshDevicesIfMissing()
        }
        if pendingWakeInputRetries.contains(.shortcut), desired.contains(.shortcut) {
            configureOpeningShortcutInput()
        }
        if clearOnReturn {
            pendingWakeInputRetries = []
        } else {
            pendingWakeInputRetries.formIntersection(desiredWakeInputRetries())
        }
        if pendingWakeInputRetries.isEmpty {
            wakeInputRetryWork?.cancel(); wakeInputRetryWork = nil
        }
    }
    func retryWakeOpeningInputsIfNeeded() {
        performWakeInputRetries(clearOnReturn: wakeInputRetryWork == nil)
    }
    var canRetryOpeningGesture: Bool { appPanelPinchActive && !openingInputsStopped && !openingInputSuspended && !shortcutRecording }
    func retryOpeningGesture() { guard canRetryOpeningGesture else { return }; globalGesture.stop(); configureOpeningShortcut() }
    var canRetryWindowGesture: Bool { settings.windowGesturesEnabled && !openingInputsStopped && !openingInputSuspended && !shortcutRecording }
    func retryWindowGesture() {
        guard canRetryWindowGesture else { return }
        if shelf.intent.wantsVisible {
            shelf.dismiss(.settings)
            return
        }
        configureWindowGestureInput()
    }
    private func configureWindowGestureInput() {
        windowGesture.configure(
            settings: settings.windowGestureSettings,
            excludedApps: Set(settings.excludedWindowGestureApps),
            paused: openingInputsStopped || openingInputSuspended || shortcutRecording
        )
    }
    private func configureOpeningGestureInput() {
        if settings.appPanelEnabled && (settings.shelfGestureEnabled || settings.shelfAnimation.usesScale) {
            shelf.prepareGesturePresentation(target:{ [weak self] in
                guard let self, self.settings.appPanelEnabled,
                      let target = self.shelfPresentationTarget(self.settings.shelfGestureDisplay) else { return nil }
                return (target.anchor, target.display.screen)
            })
        } else { shelf.cancelGesturePreparation() }
        globalGesture.updateDisplayMode(settings.shelfGestureDisplay)
        globalGesture.configure(enabled: appPanelPinchActive && !openingInputsStopped, paused: openingInputSuspended || shortcutRecording)
    }
    private func configureOpeningShortcutInput() {
        configureSwitcher()
        if openingInputsStopped { globalShortcut.stop() }
        else if openingInputSuspended { globalShortcut.pause() }
        else if shortcutRecording { globalShortcut.pauseForRecording() }
        else {
            globalShortcut.configure(
                settings: settings.shortcutSettings,
                taskbarEnabled: settings.taskbarEnabled,
                appPanelEnabled: settings.appPanelEnabled,
                stickiesEnabled: settings.stickiesEnabled,
                runningAppsEnabled: settings.runningAppsEnabled
            )
        }
        startWatchdogIfNeeded()
    }
    func updateKeyboardLayout(_ layout: KeyboardLayoutProfile) {
        guard layout != globalShortcut.keyboardLayout else { return }
        globalShortcut.updateKeyboardLayout(layout)
        let wasFailed = windowSwitcher.failed
        configureSwitcher()
        if wasFailed != windowSwitcher.failed { refreshSetupAlerts() }
    }

    private func configureSwitcher() {
        windowSwitcher.configure(
            enabled: settings.windowSwitcherEnabled,
            paused: !allowSystemIntegration || openingInputsStopped || openingInputSuspended || shortcutRecording,
            shortcut: settings.shortcutSettings.switcherShortcut
        )
        snapshots.configureFirstFrames(enabled: allowSystemIntegration && settings.windowSwitcherEnabled &&
            settings.previewImageCaching, windows: windows)
    }
    func prepareForWindowSwitcher() {
        globalShortcut.cancelModifierShortcuts()
        if shelf.occupied { shelf.dismiss(.escape) }
        clipboard.hide(animated: false)
        stickies.hide(animated:false)
        runningApps.hide(animated:false)
        cancelPreviewHover()
        preview.hide(animated:false)
        syncMouseMonitors()
    }
    private func configureOpeningShortcut() {
        configureOpeningGestureInput()
        configureWindowGestureInput()
        configureOpeningShortcutInput()
        startValidityChecks()
    }
    private func toggleShelfFromShortcut() {
        toggleShelfFromOpeningInput(displayMode:.pointer)
    }
    func handleGlobalShortcut(_ trigger: GlobalShortcutTrigger) {
        guard !openingInputsStopped, !openingInputSuspended, !shortcutRecording else { return }
        recordActivity()
        triggerValidityBurst()
        scheduleBadgeTimerIfNeeded()
        switch trigger {
        case .action(let action):
            switch action {
            case .toggleAppPanel:
                guard settings.appPanelEnabled else { return }
                toggleShelfFromShortcut()
            case .toggleRunningApps:
                handleRunningAppsShortcut()
            case .toggleClipboard:
                if clipboard.visible { clipboard.hide() }
                else if let (_,bar) = shelfOpeningTarget(.pointer,retainingPanel:true) { showClipboard(bar,hover:false) }
            case .toggleStickies, .newSticky, .newFloatingSticky:
                handleStickyShortcut(action)
            case .previousTaskbarWindow:
                guard settings.taskbarEnabled else { return }
                stepTaskbarWindow(forward: false)
            case .nextTaskbarWindow:
                guard settings.taskbarEnabled else { return }
                stepTaskbarWindow(forward: true)
            case .toggleAutoHideTaskbar:
                guard settings.taskbarEnabled else { return }
                settings.autoHideTaskbar.toggle()
            case .toggleDesktopScope:
                guard settings.taskbarEnabled else { return }
                settings.allSpaces.toggle()
            case .openSettings:
                showSettings()
            }
        case .taskbarSlot(let slot):
            guard settings.taskbarEnabled else { return }
            activateTaskbarSlot(slot)
        }
    }
    private func handleRunningAppsShortcut() {
        guard settings.taskbarEnabled, settings.runningAppsEnabled else { return }
        cancelPreviewHover(); preview.hide(animated: false)
        stickies.hide(animated: false)
        if shelf.occupied { shelf.dismiss(.escape) }
        if runningApps.isVisible {
            runningApps.hide(animated: true)
            return
        }
        guard let (display, bar) = shelfOpeningTarget(.pointer, retainingPanel: true) else { return }
        runningApps.toggle(at: screenRect(bar.runningAppsButton), on: display.screen, style: settings.style)
    }
    private func showClipboard(_ bar: BarPanel, hover: Bool) {
        guard settings.taskbarEnabled, let screen = displays.first(where: { $0.geometry.id == bar.displayID })?.screen else { return }
        let handoff = hover ? activeHoverPopoverPose(on: bar.displayID, excluding: .clipboard) : nil
        handoff?.dismiss()
        cancelPreviewHover()
        preview.hide(animated:false)
        runningApps.hide(animated:false)
        stickies.hide(animated:false)
        if shelf.occupied { shelf.dismiss(.escape) }
        globalShortcut.cancelSlotOverlay()
        let rect = bar.clipboardButton.isHidden ? bar.frame : screenRect(bar.clipboardButton)
        clipboard.show(at:rect,screen:screen,id:bar.displayID,hover:hover,handoffFrom:handoff?.pose)
    }
    private func handleStickyShortcut(_ action: ShortcutAction) {
        guard settings.taskbarEnabled, settings.stickiesEnabled else { return }
        cancelPreviewHover(); preview.hide(animated: false)
        runningApps.hide(animated: false)
        if shelf.occupied { shelf.dismiss(.escape) }
        if action == .newFloatingSticky {
            stickies.createNewFloatingNote()
            return
        }
        if action == .toggleStickies && stickies.isVisible {
            stickies.hide(animated: true)
            return
        }
        guard let (display, bar) = shelfOpeningTarget(.pointer, retainingPanel: true) else { return }
        let open = action == .newSticky ? stickies.openLockedAndCreate : stickies.toggle
        open(screenRect(bar.stickiesButton), display.screen, settings.style,
             settings.stickiesCardSize, settings.stickiesCardHeight.map { CGFloat($0) })
    }
    func targetDisplayForTaskbarShortcut() -> DisplayState? {
        if let focused = windows.first(where: { navigationEntry(for: $0).isActivelyFocused }),
           let owner = Geometry.owner(of: focused.frame, displays: displays.map(\.geometry)),
           let display = displays.first(where: { $0.geometry.id == owner.id }) {
            return display
        }
        return shelfOpeningTarget(.pointer, retainingPanel: false)?.display ?? displays.first
    }
    private func navigationEntry(for window: TrackedWindow) -> TaskbarShortcutNavigation.WindowEntry<WindowIdentity> {
        let effectiveFocused: Bool
        let effectiveMinimized: Bool
        switch focusFeedback {
        case .focused(let id):
            effectiveFocused = window.identity == id
            effectiveMinimized = window.identity == id ? false : window.minimized
        case .minimized(let id):
            effectiveFocused = window.identity == id ? false : window.focused
            effectiveMinimized = window.identity == id ? true : window.minimized
        case nil:
            effectiveFocused = window.focused
            effectiveMinimized = window.minimized
        }
        return TaskbarShortcutNavigation.WindowEntry(
            id: window.identity,
            focused: effectiveFocused,
            minimized: effectiveMinimized,
            appHidden: window.appHidden
        )
    }
    private func orderedTaskbarWindows(on display: DisplayState) -> [TrackedWindow] {
        let allCurrent = taskbarWindows(on: display, space: activeSpace(for: display))
        let pinnedIDs = settings.pinnedTaskbarApps
        let pinnedSet = Set(pinnedIDs)
        let currentByApp = Dictionary(grouping: allCurrent, by: \.bundleID)
        var ordered: [TrackedWindow] = []
        for bundleID in pinnedIDs {
            if let members = currentByApp[bundleID] {
                ordered.append(contentsOf: members)
            }
        }
        ordered.append(contentsOf: allCurrent.filter { !pinnedSet.contains($0.bundleID) })
        return ordered
    }
    private func stepTaskbarWindow(forward: Bool) {
        if shelf.occupied { shelf.dismiss(.escape) }
        stickies.hide(animated: false)
        runningApps.hide(animated: false)
        cancelPreviewHover(); preview.hide(animated: false)
        guard let display = targetDisplayForTaskbarShortcut() else { return }
        let ordered = orderedTaskbarWindows(on: display)
        let entries = ordered.map { navigationEntry(for: $0) }
        guard let targetID = TaskbarShortcutNavigation.stepWindow(in: entries, forward: forward),
              let targetWindow = ordered.first(where: { $0.identity == targetID }) else { return }
        activate(targetWindow)
    }
    private func taskbarSlotEntries(
        on display: DisplayState,
        panel: BarPanel
    ) -> [(pinnedBundleID: String?, members: [TrackedWindow])] {
        let allCurrent = taskbarWindows(on: display, space: activeSpace(for: display))
        let computed = computeTaskbarLayout(display: display, panel: panel, allCurrent: allCurrent)
        return computed.layout.items.compactMap { item in
            if item.windows.isEmpty {
                let otherDesktopMembers = windows.filter { $0.bundleID == item.app }
                return (pinnedBundleID: item.app, members: otherDesktopMembers)
            }
            let members = item.windows.compactMap { computed.windowByToken[$0] }
            guard !members.isEmpty else { return nil }
            let pinnedID = computed.pinnedSet.contains(item.app) ? item.app : nil
            return (pinnedBundleID: pinnedID, members: members)
        }
    }
    func activateTaskbarSlot(_ slot: Int) {
        guard settings.taskbarEnabled else { return }
        if shelf.occupied { shelf.dismiss(.escape) }
        stickies.hide(animated: false)
        runningApps.hide(animated: false)
        cancelPreviewHover(); preview.hide(animated: false)
        let display = slotBadgeDisplayID.flatMap { id in displays.first { $0.geometry.id == id } }
            ?? targetDisplayForTaskbarShortcut()
        guard let display, let panel = panels[display.geometry.id] else { return }
        let slots = taskbarSlotEntries(on: display, panel: panel)
        guard slot >= 1, slot <= slots.count else { return }
        let entry = slots[slot - 1]
        let item = TaskbarShortcutNavigation.SlotItem(
            pinnedBundleID: entry.pinnedBundleID,
            windows: entry.members.map { navigationEntry(for: $0) }
        )
        guard let decision = TaskbarShortcutNavigation.resolveSlot(item) else { return }
        switch decision {
        case .launchPinned(let bundleID):
            openPinnedApp(bundleID)
        case .toggleSingleWindow(let id):
            if let window = entry.members.first(where: { $0.identity == id }) {
                activateFromCapsule(window)
            }
        case .activateWindow(let id):
            if let window = entry.members.first(where: { $0.identity == id }) {
                activate(window)
            }
        }
    }
    func setTaskbarSlotBadgesVisible(_ visible: Bool) {
        if visible {
            guard settings.taskbarEnabled, !openingInputsStopped, !openingInputSuspended, !shortcutRecording,
                  !shelf.occupied, !stickies.isVisible, !runningApps.isVisible,
                  let display = targetDisplayForTaskbarShortcut(),
                  let panel = panels[display.geometry.id] else { return }
            let displayID = display.geometry.id
            if fullscreenHiddenDisplays.contains(displayID) && fullscreenReveal[displayID]?.revealed != true {
                return
            }
            let registeredSlots = globalShortcut.registeredSlotNumbers
            let slotCount = taskbarSlotEntries(on: display, panel: panel).count
            let hasVisibleRegisteredSlot = (1...min(9, slotCount)).contains { registeredSlots.contains($0) }
            guard hasVisibleRegisteredSlot else { return }
            slotBadgeDisplayID = displayID
            for (otherID, otherPanel) in panels where otherID != displayID {
                otherPanel.buttons.forEach { $0.setShortcutBadge(nil, animated: false) }
            }
            var slotNumber = 0
            for button in panel.buttons {
                if button.reorderItem != nil, slotNumber < 9 {
                    slotNumber += 1
                    button.setShortcutBadge(registeredSlots.contains(slotNumber) ? slotNumber : nil, animated: true)
                } else {
                    button.setShortcutBadge(nil, animated: false)
                }
            }
            if settings.autoHideTaskbar && !fullscreenHiddenDisplays.contains(displayID) {
                render(only: [displayID])
            }
        } else {
            let previous = slotBadgeDisplayID
            slotBadgeDisplayID = nil
            for panel in panels.values {
                panel.buttons.forEach { $0.setShortcutBadge(nil, animated: true) }
            }
            if let previous, settings.autoHideTaskbar {
                render(only: [previous])
            }
        }
    }
    private func targetDisplay(for mode: ShelfGestureDisplay, retainingPanel: Bool = false) -> DisplayState? {
        if retainingPanel, shelf.occupied, let id = shelf.displayID,
           let display = displays.first(where: { $0.geometry.id == id }) {
            return display
        }
        let id = mode.displayID(pointer: NSEvent.mouseLocation, mainDisplayID: CGMainDisplayID(),
                                frames: displays.map { ($0.geometry.id, $0.screen.frame) })
        return displays.first(where: { $0.geometry.id == id })
    }
    private func shelfOpeningTarget(_ mode: ShelfGestureDisplay, retainingPanel: Bool = false) -> (display: DisplayState, bar: BarPanel)? {
        guard let display = targetDisplay(for: mode, retainingPanel: retainingPanel),
              let bar = panels[display.geometry.id] else { return nil }
        return (display, bar)
    }
    func shelfPreviewAnchor(for preferredScreen: NSScreen?) -> PanelPreviewAnchor? {
        guard settings.taskbarEnabled, settings.appPanelEnabled else { return nil }
        let target: (display: DisplayState, bar: BarPanel)?
        if let preferredScreen,
           let display = displays.first(where: { $0.screen === preferredScreen || $0.screen.frame == preferredScreen.frame }),
           let bar = panels[display.geometry.id] {
            target = (display, bar)
        } else {
            target = shelfOpeningTarget(.main) ?? displays.compactMap { display in
                panels[display.geometry.id].map { (display, $0) }
            }.first
        }
        guard let (display, bar) = target else { return nil }
        let button = screenRect(bar.shelfButton)
        guard !button.isEmpty else { return nil }
        return PanelPreviewAnchor(button: button, visible: display.screen.visibleFrame)
    }
    private func shelfPresentationTarget(_ mode: ShelfGestureDisplay, retainingPanel: Bool = false) -> (display: DisplayState, anchor: NSRect)? {
        guard settings.appPanelEnabled else { return nil }
        if !settings.taskbarEnabled {
            guard let display = targetDisplay(for: mode, retainingPanel: retainingPanel) else { return nil }
            let anchor = ShelfPortal.centeredFrame(visible: display.screen.visibleFrame, configuration: settings.shelfConfiguration)
            return (display, anchor)
        }
        guard let (display, bar) = shelfOpeningTarget(mode, retainingPanel: retainingPanel) else { return nil }
        return (display, screenRect(bar.shelfButton))
    }
    private func toggleShelfFromOpeningInput(displayMode: ShelfGestureDisplay, retainingPanel: Bool = false) {
        guard settings.appPanelEnabled, !openingInputSuspended, !shortcutRecording else { return }
        if shelf.intent.wantsVisible { shelf.dismiss(.escape); return }
        guard let target = shelfPresentationTarget(displayMode, retainingPanel: retainingPanel) else { return }
        shelf.toggleFromShortcut(at: target.anchor, on: target.display.screen, style: settings.style)
    }
    func toggleShelfOnPointerDisplay() {
        guard settings.appPanelEnabled else { return }
        if shelf.intent.wantsVisible {
            shelf.dismiss(.escape)
            return
        }
        guard let target = shelfPresentationTarget(.pointer) else { return }
        shelf.toggleFromShortcut(at: target.anchor, on: target.display.screen, style: settings.style)
    }
    func openShelfForManualLaunch() {
        guard !settings.taskbarEnabled && settings.appPanelEnabled, !shelf.intent.wantsVisible,
              let target = shelfPresentationTarget(.pointer) else { return }
        shelf.toggleFromShortcut(at: target.anchor, on: target.display.screen, style: settings.style)
    }
    func handleAppIconReopen() {
        if let onboarding { onboarding.show(); return }
        if !settings.taskbarEnabled && settings.appPanelEnabled {
            if !shelf.intent.wantsVisible,
               let last = shelf.lastOutsideDismissUptime,
               ProcessInfo.processInfo.systemUptime - last < 0.25 {
                return
            }
            toggleShelfOnPointerDisplay()
        } else {
            showSettings()
        }
    }
    func handleShelfGestureProgress(_ sample:ShelfPinchSnapshot, latestSample:(() -> ShelfPinchSnapshot?)? = nil,
                                    firstDisplayInput:(() -> ShelfPinchFirstDisplayInput?)? = nil) {
        if sample.phase == .cancelled { shelf.cancelGesture(sample.token); return }
        if settings.appPanelEnabled, !openingInputsStopped, !openingInputSuspended, !shortcutRecording,
           let target = shelfPresentationTarget(settings.shelfGestureDisplay, retainingPanel: true),
           shelf.trackGesture(sample,at:target.anchor,on:target.display.screen,style:settings.style,
                              latestSample:latestSample,firstDisplayInput:firstDisplayInput) { return }
        if sample.phase == .ended { globalGesture.completePresentation(sample.token) }
    }
    func activeSpaceDidChange() {
        globalShortcut.cancelSlotOverlay()
        globalGesture.invalidateSession()
        windowGesture.invalidateSession()
        if !settings.taskbarEnabled {
            handlingSpaceChange = true
            defer { handlingSpaceChange = false }
            spaceRevision &+= 1
            let latest = readActiveSpaces()
            let next = activeSpaces.merging(latest.mapValues(\.id), uniquingKeysWith: { _, new in new })
            let changed = next != activeSpaces
            activeSpaces = next
            if changed && settings.appPanelEnabled {
                shelf.dismiss(.spaceChanged)
            }
            if sharedWindowInventoryActive {
                scheduleRefresh()
                triggerValidityBurst()
            }
            writeStatus()
            return
        }
        preview.fullSize.cancel(animated:false)
        handlingSpaceChange = true
        defer { handlingSpaceChange = false }
        desktopPanelCache.cancelPreparation()
        let start = ProcessInfo.processInfo.systemUptime
        spaceRevision &+= 1
        workArea.cancel()
        cancelPreviewHover(); preview.hide(); clipboard.hide(animated: false); stickies.hide(animated: false); runningApps.hide(animated: false)
        let latest = readActiveSpaces()
        let queried = ProcessInfo.processInfo.systemUptime
        // An unavailable display query must not turn a retained inventory into
        // an all-desktops grid. Keep the last known mapping for missing keys.
        let next = activeSpaces.merging(latest.mapValues(\.id),uniquingKeysWith: { _,new in new })
        let changed = next != activeSpaces
        let previousDecisions = pendingSpaceTransitions
        let previousSpaces = Dictionary(uniqueKeysWithValues: displays.compactMap { display in
            activeSpace(for: display).map { (display.geometry.id,$0) }
        })
        let previousHidden = Dictionary(uniqueKeysWithValues: displays.map { ($0.geometry.id,shouldHideBar(on: $0.geometry.id)) })
        let launcherDisplay = shelf.occupied ? shelf.displayID : nil
        updateSpaceDestinations(next,states: latest)
        if changed || previousDecisions != pendingSpaceTransitions {
            shelf.dismiss(.spaceChanged)
            updateFullscreenReveal(renderChanges: false)
            // One display's arrival must not queue behind unchanged monitors.
            // Include classification, reveal and launcher changes as well as IDs.
            let affected = Set(displays.compactMap { display -> UInt32? in
                let id = display.geometry.id
                return previousSpaces[id] != activeSpace(for: display) ||
                    previousDecisions[id] != pendingSpaceTransitions[id] ||
                    previousHidden[id] != shouldHideBar(on: id) || launcherDisplay == id ? id : nil
            })
            render(only: affected)
        }
        let rendered = ProcessInfo.processInfo.systemUptime
        lastSpaceTransition = ["revision": spaceRevision,"changed": changed,
            "queryMilliseconds": (queried-start)*1000,
            "cachedRenderMilliseconds": (rendered-queried)*1000,
            "notificationToRenderMilliseconds": (rendered-start)*1000,
            "scanWasInFlight": scanInFlight]
        // Cached arrivals do not wait for reconciliation. An unconfirmed empty
        // destination requests discovery immediately instead of adding a debounce.
        scheduleRefresh()
        triggerValidityBurst()
        writeStatus()
    }
    private func updateSpaceDestinations(_ next: [String:UInt64], states: [String:ActiveSpace]) {
        for display in displays {
            guard let id = display.spaceValue(in: next,separateSpaces: separateSpaces) else { continue }
            let state = display.spaceValue(in: states,separateSpaces: separateSpaces).flatMap { $0.id == id ? $0 : nil }
            if state?.kind == .desktop { desktopPanelCache.desktops[display.geometry.id,default: []].insert(id) }
            if activeSpace(for: display) != id {
                desktopDiscoveryPending.insert(display.geometry.id)
                deferredDesktopDiscovery[display.geometry.id] = nil
                pendingSpaceTransitions[display.geometry.id] = state?.kind ?? .unknown
                nativeFullscreenSpaces[display.geometry.id] = state?.kind == .fullscreen ? id : nil
            } else if let state, state.kind != .unknown {
                nativeFullscreenSpaces[display.geometry.id] = state.kind == .fullscreen ? id : nil
                if pendingSpaceTransitions[display.geometry.id] != nil { pendingSpaceTransitions[display.geometry.id] = state.kind }
            }
        }
        activeSpaces = next
    }
    var fullscreenHiddenDisplays: Set<UInt32> {
        var hidden = fullscreenDetector.hiddenDisplays
        // Do not carry the previous desktop's classification across a switch.
        for (id,kind) in pendingSpaceTransitions where kind == .desktop { hidden.remove(id) }
        for display in displays where nativeFullscreenSpaces[display.geometry.id] == activeSpace(for: display) && nativeFullscreenSpaces[display.geometry.id] != nil {
            hidden.insert(display.geometry.id)
        }
        return hidden
    }
    var inventoryRefreshDelay: TimeInterval {
        displays.contains { display in
            panels[display.geometry.id]?.desktopArrivalPending == true &&
                pendingSpaceTransitions[display.geometry.id] == .desktop && windows(on: display).isEmpty
        } ? 0 : 0.12
    }
    func workspaceInventoryEvent(_ note: Notification) {
        guard !inventoryStopped else { return }
        recordActivity()
        triggerValidityBurst()
        if note.name == NSWorkspace.didLaunchApplicationNotification || note.name == NSWorkspace.didTerminateApplicationNotification {
            badgeReader.invalidateDockCache()
        }
        if note.name == NSWorkspace.didActivateApplicationNotification {
            retryWakeOpeningInputsIfNeeded()
        }
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if app?.bundleIdentifier == RectanglePreferences.domain,
           note.name == NSWorkspace.didLaunchApplicationNotification || note.name == NSWorkspace.didTerminateApplicationNotification {
            if settings.windowGesturesEnabled { windowGesture.refreshEngineState() }
        }
        if app?.bundleIdentifier == "com.apple.systempreferences",
           note.name == NSWorkspace.didActivateApplicationNotification {
            if settings.windowGesturesEnabled { windowGesture.refreshSystemSettings() }
        }
        guard sharedWindowInventoryActive else { return }
        if let filter = service.onlyPID, app?.processIdentifier != filter { return }
        let pid = app?.processIdentifier
        if note.name == NSWorkspace.didActivateApplicationNotification, let app { windowSwitcher.activated(app) }
        if settings.taskbarEnabled, let target = preview.fullSize.identity {
            if (note.name == NSWorkspace.didActivateApplicationNotification && pid != nil && pid != target.pid) ||
                (note.name == NSWorkspace.didHideApplicationNotification && pid == target.pid) {
                preview.fullSize.cancel(animated:false)
            }
        }
        let kind: InventoryEvent.Kind
        switch note.name {
        case NSWorkspace.didLaunchApplicationNotification:
            kind = .launch
            if let pid { service.observeApplicationEarly(pid) }
        case NSWorkspace.didTerminateApplicationNotification:
            kind = .termination
            // An old exit notification must never delete a reused live PID.
            if let app, app.isTerminated,
               NSRunningApplication(processIdentifier: app.processIdentifier)?.isTerminated != false {
                verifiedWindowLaunches.removeValue(forKey: app.processIdentifier)
                service.forgetObserver(app.processIdentifier)
                pendingAXRetries.removeValue(forKey: app.processIdentifier)?.work?.cancel()
                if retireApplication(app.processIdentifier) {
                    scheduleBadgeTimerIfNeeded()
                    return
                }
            }
        case NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification:
            kind = .state
            let hiding = note.name == NSWorkspace.didHideApplicationNotification
            if let app, let pid, !app.isTerminated, app.isHidden == hiding,
               NSRunningApplication(processIdentifier: pid)?.isHidden == hiding {
                var changed = false
                for i in windows.indices where ProcessLaunch.matches(windows[i].identity, app: app) {
                    if windows[i].appHidden != hiding {
                        windows[i].appHidden = hiding
                        changed = true
                    }
                    if hiding && windows[i].focused {
                        windows[i].focused = false
                        changed = true
                    }
                }
                if hiding, case .focused(let id) = focusFeedback, ProcessLaunch.matches(id, app: app) {
                    presentFocusFeedback(nil)
                }
                if changed {
                    inventoryRevision &+= 1
                    if settings.taskbarEnabled { preview.syncWindows(windows) }
                    snapshots.updateWindowStates(windows)
                    if settings.taskbarEnabled { render() }
                }
            }
        default: kind = .state
        }
        scheduleRefresh(.init(kind,pid: pid))
        scheduleBadgeTimerIfNeeded()
    }
    var accessibilityRequired: Bool {
        settings.taskbarEnabled
            || settings.windowSwitcherEnabled
            || (settings.appPanelEnabled && (
                settings.shortcutSettings.appPanelMode == .doubleTapRightCommand
                || settings.shelfGestureEnabled
                || settings.shelfNotificationBadges
            ))
            || settings.windowGesturesEnabled
    }
    private var needsPermissionOrRecoveryRetry: Bool {
        (accessibilityRequired && !WindowControlPermission.granted) || (
            !openingInputsStopped && !openingInputSuspended && !shortcutRecording && (
                globalShortcut.needsPermissionRetry ||
                (appPanelPinchActive && !globalGesture.registered && globalGesture.awaitingPermission) ||
                (appPanelPinchActive && globalGesture.registered && globalGesture.desktopMode != .normal) ||
                (settings.windowGesturesEnabled && !windowGesture.registered && windowGesture.awaitingPermission) ||
                (settings.windowGesturesEnabled && windowGesture.awaitingDesktopRecovery)
            )
        )
    }
    private func scheduleCalibrationTimer() {
        guard !inventoryStopped, !systemAsleep, sharedWindowInventoryActive else { return }
        if timer?.isValid == true { return }
        let calibration = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.shelf.presentationAnimating else { return }
                self.refresh()
            }
        }
        calibration.tolerance = 5
        timer = calibration
    }
    func triggerValidityBurst(duration: TimeInterval = 1.5) {
        guard !inventoryStopped, !systemAsleep, sharedWindowInventoryActive else { return }
        validityBurstUntil = max(validityBurstUntil, ProcessInfo.processInfo.systemUptime + duration)
        ensureValidityTimer(interval: 0.2)
    }
    private func ensureValidityTimer(interval: TimeInterval) {
        guard !inventoryStopped, !systemAsleep else { return }
        if validityTimer?.isValid == true && validityTimerInterval == interval { return }
        validityTimer?.invalidate()
        validityTimerInterval = interval
        let next = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.runValidityCheck() }
        }
        next.tolerance = interval <= 0.25 ? 0.03 : 0.2
        validityTimer = next
    }
    func startValidityChecks() {
        guard !inventoryStopped, !systemAsleep else {
            validityTimer?.invalidate(); validityTimer = nil; validityTimerInterval = 0
            return
        }
        if sharedWindowInventoryActive && validityBurstUntil > ProcessInfo.processInfo.systemUptime {
            ensureValidityTimer(interval: 0.2)
        } else if needsPermissionOrRecoveryRetry {
            ensureValidityTimer(interval: 1.0)
        } else {
            validityTimer?.invalidate(); validityTimer = nil; validityTimerInterval = 0
        }
    }
    private func runValidityCheck() {
        if appPanelPinchActive { globalGesture.checkPermission() }
        if settings.windowGesturesEnabled { windowGesture.checkPermission() }
        let axTrusted = WindowControlPermission.granted
        let axChanged = axTrusted != lastAccessibilityGranted
        if axChanged { lastAccessibilityGranted = axTrusted; configureSwitcher() }
        if axTrusted, !openingInputsStopped, !openingInputSuspended, !shortcutRecording,
           globalShortcut.needsPermissionRetry ||
           (appPanelPinchActive && !globalGesture.registered && globalGesture.awaitingPermission) ||
           (settings.windowGesturesEnabled && !windowGesture.registered && windowGesture.awaitingPermission) {
            configureOpeningShortcut()
        }
        if axChanged { refreshSetupAlerts() }
        let now = ProcessInfo.processInfo.systemUptime
        let inBurst = sharedWindowInventoryActive && now < validityBurstUntil
        if inBurst, !shelf.presentationAnimating, axTrusted {
            let visible = (!settings.taskbarEnabled || (displays.isEmpty && service.onlyPID != nil))
                ? windows
                : displays.flatMap { windows(on: $0) }
            service.checkValidity(Array(Set(visible.map(\.identity))))
        }
        if !inBurst {
            if needsPermissionOrRecoveryRetry {
                ensureValidityTimer(interval: 1.0)
            } else {
                validityTimer?.invalidate(); validityTimer = nil; validityTimerInterval = 0
            }
        }
    }
    func stopInventoryRefresh() {
        if let activity = latencyActivity {
            ProcessInfo.processInfo.endActivity(activity)
            latencyActivity = nil
        }
        removeMouseMonitors()
        desktopPanelCache.cancelPreparation()
        preview.hide(animated:false)
        clipboard.stop()
        stickies.hide(animated:false)
        runningApps.hide(animated:false)
        runningAppsMonitor.stop()
        fileDragProbe.reset(); fileDragProbe.changed = nil
        if let inputSourceObserver {
            DistributedNotificationCenter.default().removeObserver(inputSourceObserver)
            self.inputSourceObserver = nil
        }
        if let lockObserver { DistributedNotificationCenter.default().removeObserver(lockObserver); self.lockObserver = nil }
        if let unlockObserver {
            DistributedNotificationCenter.default().removeObserver(unlockObserver)
            self.unlockObserver = nil
        }
        inventoryStopped = true; inventoryRevision &+= 1
        capsuleActionPermit.cancel(); capsuleActionRevision &+= 1
        service.scanPublication.stop(); motionWork.stop(); scanInFlight = false
        timer?.invalidate(); timer = nil
        validityTimer?.invalidate(); validityTimer = nil; validityTimerInterval = 0
        badgeTimer?.invalidate(); badgeTimer = nil; badgeTimerInterval = 0
        fullscreenPointerTimer?.invalidate(); fullscreenPointerTimer = nil
        wakeInputRetryWork?.cancel(); wakeInputRetryWork = nil; pendingWakeInputRetries = []
        debounce?.cancel(); fullscreenFollowup?.cancel(); admissionFollowup?.cancel()
        admissionFollowup = nil; admissionFollowupPIDs = nil
        for state in pendingAXRetries.values { state.work?.cancel() }
        pendingAXRetries.removeAll()
        runningAppsObserver?.invalidate(); runningAppsObserver = nil
        appearanceObserver?.invalidate(); appearanceObserver = nil
        service.onInventoryEvent = nil; service.resetObservers(); service.stopContentChecks()
        workArea.reset()
    }
    deinit {
        if let activity = latencyActivity {
            ProcessInfo.processInfo.endActivity(activity)
        }
    }
    @discardableResult
    func retireApplication(_ pid: Int32) -> Bool {
        inventoryRevision &+= 1
        verifiedWindowLaunches.removeValue(forKey: pid)
        pendingAXRetries.removeValue(forKey: pid)?.work?.cancel()
        if var pendingAdmission = admissionFollowupPIDs, pendingAdmission.remove(pid) != nil {
            if pendingAdmission.isEmpty {
                admissionFollowup?.cancel(); admissionFollowup = nil; admissionFollowupPIDs = nil
            } else {
                admissionFollowupPIDs = pendingAdmission
            }
        }
        let removed = Set(windows.filter { $0.identity.pid == pid }.map(\.identity))
        guard !removed.isEmpty else { return false }
        let started = ProcessInfo.processInfo.systemUptime
        var result = WindowScan(windows: windows.filter { $0.identity.pid != pid },successfulPIDs: [],
            runningPIDs: Set(windows.map(\.identity.pid)).subtracting([pid]),activeSpaces: activeSpaces,
            confirmedClosed: removed,serverWindowIDs: nil,fullscreenSurfaces: nil,frontPID: nil,presentingPID: nil)
        result.appIcons = appIcons.filter { $0.key.pid != pid }
        result.lifecycleOnly = true
        _ = acceptScan(result,spaceRevision: spaceRevision)
        RefreshDiagnostics.shared.record("exit.published",fields: ["pid":pid,"removed":removed.count],
                                         elapsed: ProcessInfo.processInfo.systemUptime-started)
        return true
    }
    func scheduleRefresh(_ event: InventoryEvent = .init(.manual)) {
        guard !inventoryStopped, sharedWindowInventoryActive else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let immediate = inventoryRefreshDelay == 0 ||
            (!scanInFlight && refreshSchedule.isEmpty && [.launch, .created, .destroyed].contains(event.kind))
        refreshSchedule.enqueue(event,now: now,immediate: immediate)
        RefreshDiagnostics.shared.record("event.\(event.kind.rawValue)",fields: ["pid":event.pid ?? 0])
        armRefresh()
    }
    private func armRefresh() {
        debounce?.cancel()
        debounce = nil
        guard !inventoryStopped, sharedWindowInventoryActive, !scanInFlight, let deadline = refreshSchedule.deadline else { return }
        let item = DispatchWorkItem { [weak self] in self?.executeScheduledRefresh() }
        let delay = max(0,deadline-ProcessInfo.processInfo.systemUptime)
        debounce = item
        if delay == 0 {
            DispatchQueue.main.async(execute: item)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now()+delay,execute: item)
        }
    }
    func refresh() {
        guard !inventoryStopped, sharedWindowInventoryActive else { return }
        refreshSchedule.enqueue(.init(.calibration),now: ProcessInfo.processInfo.systemUptime)
        executeScheduledRefresh()
    }
    private func executeScheduledRefresh() {
        guard !inventoryStopped, sharedWindowInventoryActive, !scanInFlight else { return }
        if motionWork.deferIfNeeded(.refresh,{ [weak self] in self?.executeScheduledRefresh() }) {
            return
        }
        guard WindowControlPermission.granted else {
            debounce?.cancel(); debounce = nil
            _ = refreshSchedule.begin()
            loginLaunch.refresh()
            rectangle.refresh(self)
            if settings.windowGesturesEnabled { windowGesture.refreshEngineStateIfChanged() }
            settingsWindow?.updateStatus()
            service.resetObservers()
            verifiedWindowLaunches.removeAll()
            if settings.taskbarEnabled {
                if settings.runningAppsEnabled || runningApps.isVisible {
                    let updatedSnapshot = currentRunningAppsSnapshot()
                    if runningApps.isVisible { runningApps.updateSnapshot(updatedSnapshot) }
                }
                fullscreenDetector.reset(); fullscreenFollowup?.cancel(); updateFullscreenReveal(renderChanges: false); render()
            }
            writeStatus(); return
        }
        debounce?.cancel(); debounce = nil
        guard let batch = refreshSchedule.begin() else { return }
        let started = ProcessInfo.processInfo.systemUptime
        let events = batch.events
        let scoped = !events.isEmpty && events.allSatisfy { $0.pid != nil &&
            ![InventoryEvent.Kind.manual,.calibration,.space].contains($0.kind) }
        if !scoped {
            loginLaunch.refresh()
            rectangle.refresh(self)
            if settings.windowGesturesEnabled { windowGesture.refreshEngineStateIfChanged() }
            settingsWindow?.updateStatus()
        }
        let requestedPIDs: Set<Int32>? = scoped ? Set(events.compactMap(\.pid)) : nil
        RefreshDiagnostics.shared.record("scan.started",fields: ["eventCount":batch.eventCount,
            "deadline":batch.deadline],elapsed: started-batch.firstPendingAt)
        scanInFlight = true
        let revision = spaceRevision
        let inventory = inventoryRevision
        let feedback = focusFeedbackRevision
        service.scan(pids: requestedPIDs) { [weak self] result in
            guard let self else { return }
            self.scanInFlight = false; self.scanCount += 1
            let commit = ProcessInfo.processInfo.systemUptime
            let accepted = self.acceptScan(result,spaceRevision: revision,inventoryRevision: inventory,feedbackRevision: feedback)
            RefreshDiagnostics.shared.record(accepted ? "scan.published" : "scan.discarded",
                elapsed: ProcessInfo.processInfo.systemUptime-commit)
            RefreshDiagnostics.shared.record("scan.completed",elapsed: ProcessInfo.processInfo.systemUptime-started)
            if !accepted {
                self.refreshSchedule.enqueue(.init(.space),now: ProcessInfo.processInfo.systemUptime)
            }
            self.armRefresh()
        }
    }
    @discardableResult
    func acceptScan(_ result: WindowScan, spaceRevision revision: UInt64,
                    inventoryRevision: UInt64? = nil, feedbackRevision: Int? = nil) -> Bool {
        guard sharedWindowInventoryActive else { return false }
        // The scan may contain focus, geometry and fullscreen evidence from the
        // previous Space. Reject it as a whole before any state or window actions.
        guard revision == spaceRevision else { return false }
        if let inventoryRevision, inventoryRevision != self.inventoryRevision { return false }
        let result = result.normalized()
        let previousByIdentity = Dictionary(uniqueKeysWithValues: windows.map { ($0.identity,$0) })
        let previousAppIcons = appIcons
        let previousDesktops = desktopPanelCache.desktops
        let previousReveal = fullscreenReveal.mapValues(\.revealed)
        if settings.taskbarEnabled, let catalog = result.desktopSpaces {
            for display in displays {
                if let ids = display.spaceValue(in: catalog,separateSpaces: separateSpaces) {
                    desktopPanelCache.desktops[display.geometry.id] = ids
                }
            }
        }
        appIcons.merge(result.appIcons,uniquingKeysWith: { _,new in new })
        let appsByPID = Dictionary(grouping: result.appIcons.keys,by: \.pid)
        appIcons = appIcons.filter { key,_ in
            result.runningPIDs.contains(key.pid) &&
                (result.processLaunches[key.pid].map { $0 == key.launched } ?? true) &&
                (appsByPID[key.pid]?.contains(key) ?? true)
        }
        let pinnedSet = Set(settings.pinnedTaskbarApps)
        pinnedIcons = pinnedIcons.filter { pinnedSet.contains($0.key) }
        let incoming = Dictionary(uniqueKeysWithValues: result.windows.map { ($0.identity,$0) })
        let incomingNative = Set(result.windows.map { NativeWindowKey($0.identity) })
        var next: [TrackedWindow] = []
        for old in windows {
            if let generation = result.processLaunches[old.identity.pid], generation != old.identity.launched {
                missing[old.identity] = nil
                continue
            }
            if result.confirmedClosed.contains(old.identity) { continue }
            if result.excludedCandidates[old.identity] != nil {
                missing[old.identity] = nil
                continue
            }
            if let scannedPIDs = result.scannedPIDs, !scannedPIDs.contains(old.identity.pid), result.runningPIDs.contains(old.identity.pid) {
                next.append(old); continue
            }
            if var new = incoming[old.identity] {
                if new.spaces.isEmpty { new.spaces = old.spaces }
                if new.customFullscreenStructure == nil { new.customFullscreenStructure = old.customFullscreenStructure }
                missing[old.identity] = nil
                next.append(new)
            } else if incomingNative.contains(NativeWindowKey(old.identity)) {
                // A verified new generation replaced this native ID. Never keep
                // two actionable entries for the same native ID.
                missing[old.identity] = nil
            } else if result.runningPIDs.contains(old.identity.pid) {
                if result.serverWindowIDs?.contains(old.identity.windowID) != false {
                    var retained = old; retained.focused = false
                    next.append(retained); continue
                }
                if result.successfulPIDs.contains(old.identity.pid) { missing[old.identity,default: 0] += 1 }
                if missing[old.identity,default: 0] < 2 {
                    var retained = old; retained.focused = false
                    next.append(retained)
                }
            }
        }
        let seen = Set(next.map(\.identity))
        next += result.windows.filter { !seen.contains($0.identity) }
        // A scoped AX scan leaves other applications' windows untouched. Their
        // previous focused bits are no longer valid once the front app changes.
        if let frontPID = result.frontPID {
            for i in next.indices where next[i].identity.pid != frontPID { next[i].focused = false }
        }
        let nextSpaces = activeSpaces.merging(result.activeSpaces,uniquingKeysWith: { _,new in new })
        let inventoryChanged = next != windows || nextSpaces != activeSpaces
        let oldHiddenDisplays = fullscreenHiddenDisplays
        let oldSpaceTransitions = pendingSpaceTransitions
        windows = next
        var switcherFrontPID = feedbackRevision == focusFeedbackRevision ? result.frontPID : nil
        // AX can briefly focus a sibling while macOS is moving to the requested Space.
        if case .focused(let target) = focusFeedback, target.pid == switcherFrontPID, focusFeedbackMatches == 0,
           !next.contains(where: { $0.identity == target && $0.focused }) {
            switcherFrontPID = nil
        }
        windowSwitcher.updateInventory(next,frontPID:switcherFrontPID,surfaces:result.fullscreenSurfaces)
        let unverifiedPIDs = result.pendingAXPIDs.union(result.withheldWindowPIDs)
        let confirmedScannedPIDs = result.successfulPIDs
            .intersection(result.runningPIDs)
            .subtracting(unverifiedPIDs)
        if result.lifecycleOnly {
            for (pid, generation) in result.processLaunches where verifiedWindowLaunches[pid] != nil && verifiedWindowLaunches[pid] != generation {
                verifiedWindowLaunches.removeValue(forKey: pid)
            }
        } else if let scannedPIDs = result.scannedPIDs {
            verifiedWindowLaunches = verifiedWindowLaunches.filter { pid, storedLaunch in
                guard result.runningPIDs.contains(pid) else { return false }
                if let current = result.processLaunches[pid], current != storedLaunch { return false }
                return true
            }
            for pid in scannedPIDs.union(unverifiedPIDs) {
                verifiedWindowLaunches.removeValue(forKey: pid)
            }
            for pid in confirmedScannedPIDs {
                if let launch = result.processLaunches[pid] ?? ProcessLaunch.kernelTime(pid) {
                    verifiedWindowLaunches[pid] = launch
                }
            }
        } else {
            var nextVerified: [Int32: TimeInterval] = [:]
            for pid in confirmedScannedPIDs {
                if let launch = result.processLaunches[pid] ?? ProcessLaunch.kernelTime(pid) {
                    nextVerified[pid] = launch
                }
            }
            verifiedWindowLaunches = nextVerified
        }
        var runningAppsBadgeChanged = false
        if settings.taskbarEnabled && (settings.runningAppsEnabled || runningApps.isVisible) {
            let previousRunningBadge = cachedRunningAppsSnapshot.badgeCount
            let nextRunningSnapshot = currentRunningAppsSnapshot()
            if runningApps.isVisible {
                runningApps.updateSnapshot(nextRunningSnapshot)
            }
            runningAppsBadgeChanged = settings.runningAppsEnabled && previousRunningBadge != nextRunningSnapshot.badgeCount
        }
        if let focusFeedback {
            let id: WindowIdentity
            switch focusFeedback { case .focused(let target), .minimized(let target): id = target }
            let retired = result.confirmedClosed.contains(id) || result.excludedCandidates[id] != nil || !result.runningPIDs.contains(id.pid)
            // A retained window or a scan begun before the click cannot acknowledge it.
            let fresh = feedbackRevision == focusFeedbackRevision && result.successfulPIDs.contains(id.pid)
            let observed = fresh ? result.windows.first { $0.identity == id } : nil
            let confirmed: Bool
            switch focusFeedback {
            case .focused: confirmed = observed.map { $0.focused && !$0.minimized && !$0.appHidden && (result.frontPID == nil || result.frontPID == id.pid) } ?? false
            case .minimized: confirmed = observed?.minimized == true
            }
            if retired {
                presentFocusFeedback(nil)
            } else if observed != nil {
                let now = ProcessInfo.processInfo.systemUptime
                if confirmed {
                    if focusFeedbackMatchingSince == nil { focusFeedbackMatchingSince = now }
                    focusFeedbackMatches += 1
                    if focusFeedbackMatches >= 2, now-focusFeedbackStarted >= 0.65,
                       now-(focusFeedbackMatchingSince ?? now) >= 0.18 {
                        RefreshDiagnostics.shared.record("feedback.settled")
                        presentFocusFeedback(nil)
                    }
                } else {
                    focusFeedbackMatchingSince = nil
                    focusFeedbackMatches = 0
                    RefreshDiagnostics.shared.record("feedback.awaiting-stable-state")
                }
            }
            if self.focusFeedback != nil { scheduleFocusFeedbackProbe(revision: focusFeedbackRevision) }
        }
        if !settings.taskbarEnabled {
            activeSpaces = nextSpaces
            snapshots.updateWindowStates(next)
            snapshots.retain(Set(next.map(\.identity)))
            if inventoryChanged || focusFeedback != nil {
                triggerValidityBurst()
            }
            writeStatus()
            updateAdmissionFollowup(for: result)
            updatePendingAXRetries(for: result, now: ProcessInfo.processInfo.systemUptime)
            return true
        }
        let previousOrder = windowOrder
        windowOrder.reconcile(next.map { LayoutItem(app: $0.bundleID,windows: [$0.token]) })
        if windowOrder != previousOrder { persistWindowOrder() }
        updateSpaceDestinations(nextSpaces,states: result.spaceStates)
        let nextByIdentity = Dictionary(uniqueKeysWithValues: next.map { ($0.identity,$0) })
        let changedWindows = (Array(previousByIdentity.values)+next).filter {
            previousByIdentity[$0.identity] != nextByIdentity[$0.identity]
        }
        // An AX failure may defer one app's discovery beyond the first Space
        // scan. Scope its later changes to the affected display and app, so an
        // unrelated local insertion still keeps the normal relocation animation.
        deferredDiscoveryUpdates = Set(displays.compactMap { display in
            let pids = deferredDesktopDiscovery[display.geometry.id] ?? []
            return changedWindows.contains { window in
                let owner = Geometry.owner(of: window.frame,displays: displays.map(\.geometry))?.id
                let membershipDiscovered = previousByIdentity[window.identity]?.spaces.isEmpty == true &&
                    nextByIdentity[window.identity]?.spaces.isEmpty == false
                return (pids.contains(window.identity.pid) || membershipDiscovered) && owner == display.geometry.id &&
                    SpaceFilter.includes(windowSpaces: window.spaces,activeSpace: activeSpace(for: display),allSpaces: settings.allSpaces)
            } ? display.geometry.id : nil
        })
        defer { deferredDiscoveryUpdates.removeAll() }
        updateFullscreen(result)
        // Classifying the Space as ordinary does not classify a custom fullscreen
        // presentation inside it. Keep a known custom bar withheld through failed
        // server/AX reads and the detector's confirmation interval.
        pendingSpaceTransitions = pendingSpaceTransitions.filter { id,kind in
            guard let surfaces = result.fullscreenSurfaces else { return true }
            guard kind == .desktop, let display = displays.first(where: { $0.geometry.id == id }),
                  let space = activeSpace(for: display) else { return false }
            // A scan may discover the switch before its notification selects the
            // active panel. Consult the destination cache, not the outgoing bar.
            let destination = desktopPanelCache.panels[.init(display: id,space: space)]
            guard destination?.fullscreenActive == true else { return false }
            if fullscreenDetector.unconfirmedDisplays.contains(id) { return true }
            return windows(on: display).contains { window in
                window.customFullscreenStructure == true &&
                    surfaces.contains(where: { $0.id == window.identity.windowID && $0.pid == window.identity.pid }) &&
                    (incoming[window.identity]?.nativeFullscreen == nil || incoming[window.identity]?.customFullscreenStructure == nil ||
                     incoming[window.identity]?.spaces.isEmpty != false ||
                     !result.successfulPIDs.contains(window.identity.pid))
            }
        }
        updateFullscreenReveal(renderChanges: false)
        fullscreenFollowup?.cancel(); fullscreenFollowup = nil
        if fullscreenDetector.needsFollowup || !pendingSpaceTransitions.isEmpty {
            // A retained custom bar must get another classification attempt even
            // when an inconclusive scan could not recreate the detector's state.
            let delay = pendingSpaceTransitions.isEmpty ? fullscreenDetector.followupInterval :
                min(0.5,fullscreenDetector.followupInterval)
            // Only settled checks can narrow AX discovery. A partial scan may
            // have missed a new presenter on another display entirely.
            let settled = pendingSpaceTransitions.isEmpty && delay == FullscreenDetector.confirmedCheckInterval
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                guard settled else {
                    self.refresh()
                    return
                }
                // The scoped scan still reads the entire server stack for occlusion.
                let now = ProcessInfo.processInfo.systemUptime
                for pid in Set(self.fullscreenDetector.fullscreenWindows.map(\.pid)) {
                    self.refreshSchedule.enqueue(.init(.validation, pid: pid), now: now, immediate: true)
                }
                self.executeScheduledRefresh()
            }
            fullscreenFollowup = work
            DispatchQueue.main.asyncAfter(deadline: .now()+delay,execute: work)
        }
        if !result.lifecycleOnly { workArea.schedule(self,freshWindows: result.windows) }
        if let id = preview.fullSize.identity, !next.contains(where:{ $0.identity == id }) { preview.fullSize.cancel() }
        preview.syncWindows(next)
        snapshots.updateWindowStates(next)
        snapshots.retain(Set(next.map(\.identity)))
        let iconsChanged = previousAppIcons.count != appIcons.count ||
            previousAppIcons.contains { appIcons[$0.key] !== $0.value }
        let revealChanged = previousReveal != fullscreenReveal.mapValues(\.revealed)
        let desktopsChanged = previousDesktops != desktopPanelCache.desktops
        let presentationNeedsRender = panels.values.contains { $0.desktopArrivalPending } || displays.contains { display in
            let id = display.geometry.id
            if let space = activeSpace(for: display),
               nativeFullscreenSpaces[id] != space,
               desktopPanelCache.desktops[id]?.contains(space) != true {
                return false
            }
            guard pendingSpaceTransitions[id] == nil, let panel = panels[id] else { return true }
            if panel.desktopArrivalPending { return true }
            if let space = activeSpace(for: display) {
                if panel.renderedSpace != space { return true }
                if nativeFullscreenSpaces[id] == space {
                    if let cached = desktopPanelCache.fullscreen[id], cached !== panel { return true }
                } else if let cached = desktopPanelCache.panels[.init(display: id, space: space)], cached !== panel {
                    return true
                }
            }
            if shouldHideBar(on: id) { return panel.targetPresented }
            return !panel.targetPresented || !panel.isVisible || !panel.isOnActiveSpace
        }
        if !hasRenderedInitialScan || inventoryChanged || oldHiddenDisplays != fullscreenHiddenDisplays ||
            oldSpaceTransitions != pendingSpaceTransitions || iconsChanged || revealChanged || desktopsChanged ||
            runningAppsBadgeChanged || presentationNeedsRender {
            hasRenderedInitialScan = true
            render()
        }
        if inventoryChanged || focusFeedback != nil {
            triggerValidityBurst()
        }
        if pendingSpaceTransitions.isEmpty {
            resumeDesktopPreparationIfNeeded()
        }
        // Keep the switch's discovery context through its first fresh render.
        // Clearing fullscreen classification above must not turn these arrivals
        // into an ordinary current-desktop insertion animation.
        if result.fullscreenSurfaces != nil {
            for display in displays {
                let state = display.spaceValue(in: result.spaceStates,separateSpaces: separateSpaces)
                if state?.id == activeSpace(for: display), state?.kind != .unknown {
                    let id = display.geometry.id
                    let waiting = desktopDiscoveryPending.remove(id) != nil ? result.runningPIDs :
                        (deferredDesktopDiscovery[id] ?? [])
                    let unresolved = waiting.intersection(result.runningPIDs).subtracting(result.successfulPIDs)
                    deferredDesktopDiscovery[id] = unresolved.isEmpty ? nil : unresolved
                }
            }
        }
        writeStatus()
        updateAdmissionFollowup(for: result)
        updatePendingAXRetries(for: result, now: ProcessInfo.processInfo.systemUptime)
        return true
    }
    private func updateAdmissionFollowup(for result: WindowScan) {
        guard !result.lifecycleOnly else { return }
        if admissionFollowup != nil {
            if result.scannedPIDs == nil {
                admissionFollowup?.cancel(); admissionFollowup = nil; admissionFollowupPIDs = nil
            } else if let scanned = result.scannedPIDs, var pending = admissionFollowupPIDs {
                pending.subtract(scanned)
                if pending.isEmpty {
                    admissionFollowup?.cancel(); admissionFollowup = nil; admissionFollowupPIDs = nil
                } else {
                    admissionFollowupPIDs = pending
                }
            }
        }
        guard result.needsAdmissionFollowup, !inventoryStopped else { return }
        let nextPIDs: Set<Int32>?
        if admissionFollowup != nil {
            if let existing = admissionFollowupPIDs, let scanned = result.scannedPIDs {
                nextPIDs = existing.union(scanned)
            } else {
                nextPIDs = nil
            }
        } else {
            nextPIDs = result.scannedPIDs
        }
        admissionFollowup?.cancel()
        admissionFollowupPIDs = nextPIDs
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let pids = self.admissionFollowupPIDs
            self.admissionFollowup = nil
            self.admissionFollowupPIDs = nil
            if let pids, !pids.isEmpty {
                for pid in pids { self.scheduleRefresh(.init(.launch, pid: pid)) }
            } else {
                self.refresh()
            }
        }
        admissionFollowup = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }
    private func updatePendingAXRetries(for result: WindowScan, now: TimeInterval) {
        guard !result.lifecycleOnly else { return }
        for pid in Array(pendingAXRetries.keys) {
            let exited = !result.runningPIDs.contains(pid)
            let relaunched: Bool = {
                guard let current = result.processLaunches[pid],
                      let stored = pendingAXRetries[pid]?.launched else { return false }
                return current != stored
            }()
            if exited || relaunched {
                pendingAXRetries.removeValue(forKey: pid)?.work?.cancel()
            }
        }
        guard result.fullscreenSurfaces != nil else { return }
        for pid in Array(pendingAXRetries.keys) where !result.pendingAXPIDs.contains(pid) {
            if result.scannedPIDs == nil || result.scannedPIDs?.contains(pid) == true {
                pendingAXRetries.removeValue(forKey: pid)?.work?.cancel()
            }
        }
        guard !inventoryStopped else { return }
        for pid in result.pendingAXPIDs where result.runningPIDs.contains(pid) {
            let evaluated = result.scannedPIDs == nil || result.scannedPIDs?.contains(pid) == true
            if !evaluated, pendingAXRetries[pid] != nil { continue }
            var state = pendingAXRetries[pid] ?? PendingAXRetryState(
                attempts: 0,
                startedAt: now,
                launched: result.processLaunches[pid],
                work: nil
            )
            if state.launched == nil { state.launched = result.processLaunches[pid] }
            state.work?.cancel()
            state.work = nil
            if state.attempts >= Self.pendingAXMaxAttempts || now - state.startedAt >= Self.pendingAXMaxDuration {
                pendingAXRetries[pid] = state
                continue
            }
            let delay = Self.pendingAXBackoff[min(state.attempts, Self.pendingAXBackoff.count - 1)]
            state.attempts += 1
            service.wakeApplicationObservers(pid)
            let work = DispatchWorkItem { [weak self] in
                guard let self, var current = self.pendingAXRetries[pid] else { return }
                current.work = nil
                self.pendingAXRetries[pid] = current
                self.scheduleRefresh(.init(.launch, pid: pid))
            }
            state.work = work
            pendingAXRetries[pid] = state
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }
    private func recordActivity() {
        lastActivityAt = ProcessInfo.processInfo.systemUptime
    }
    private func clearNotificationBadges() {
        lastBadgeRefreshAt = 0
        badgeReader.clear()
    }
    private func refreshNotificationBadges() {
        guard !inventoryStopped, !systemAsleep else { return }
        let taskbarActive = settings.taskbarEnabled && settings.taskbarNotificationBadges
        let shelfActive = settings.appPanelEnabled && settings.shelfNotificationBadges && shelf.intent.wantsVisible
        guard taskbarActive || shelfActive else { return }
        lastBadgeRefreshAt = ProcessInfo.processInfo.systemUptime
        if shelfActive {
            badgeReader.refresh()
        } else {
            var ids = Set(settings.pinnedTaskbarApps)
            for window in windows { ids.insert(window.bundleID) }
            badgeReader.refresh(for: ids)
        }
    }
    private func scheduleBadgeTimerIfNeeded() {
        guard !inventoryStopped, !systemAsleep else {
            badgeTimer?.invalidate(); badgeTimer = nil; badgeTimerInterval = 0
            return
        }
        let shelfActive = settings.appPanelEnabled && settings.shelfNotificationBadges && shelf.intent.wantsVisible
        let taskbarActive = settings.taskbarEnabled && settings.taskbarNotificationBadges && (
            displays.isEmpty || displays.contains { !shouldHideBar(on: $0.geometry.id) }
        )
        guard shelfActive || taskbarActive else {
            badgeTimer?.invalidate(); badgeTimer = nil; badgeTimerInterval = 0
            if !(settings.appPanelEnabled && settings.shelfNotificationBadges) && !(settings.taskbarEnabled && settings.taskbarNotificationBadges) {
                clearNotificationBadges()
            }
            return
        }
        let wasStopped = badgeTimer == nil
        let interval: TimeInterval = (shelfActive || ProcessInfo.processInfo.systemUptime - lastActivityAt < 15) ? 3 : 15
        if badgeTimer?.isValid == true && badgeTimerInterval == interval { return }
        badgeTimer?.invalidate()
        badgeTimerInterval = interval
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshNotificationBadges()
                self.scheduleBadgeTimerIfNeeded()
            }
        }
        timer.tolerance = interval <= 3 ? 0.5 : 3.0
        badgeTimer = timer
        if wasStopped && (taskbarActive || shelf.occupied) && ProcessInfo.processInfo.systemUptime - lastBadgeRefreshAt >= 3.0 {
            refreshNotificationBadges()
        }
    }
    func updateFullscreen(_ result: WindowScan) {
        let retainedSpaces = Dictionary(uniqueKeysWithValues: windows.map { ($0.identity,$0.spaces) })
        let evidence = result.windows.map { w in
            let display = Geometry.owner(of: w.frame, displays: displays.map(\.geometry))
                .flatMap { owner in displays.first { $0.geometry.id == owner.id } }
            // Reconciliation preserves known membership during a failed query.
            // Use that same projection here instead of treating a failure as
            // proof that an established fullscreen window left this desktop.
            let spaces = w.spaces.isEmpty ? (retainedSpaces[w.identity] ?? []) : w.spaces
            let onActiveSpace = display.map { SpaceFilter.includes(windowSpaces: spaces,
                activeSpace: activeSpace(for: $0), allSpaces: false) } ?? false
            return FullscreenWindow(identity: w.identity, frame: w.frame, native: w.nativeFullscreen,
                customStructure: w.customFullscreenStructure,
                eligible: !w.appHidden && !w.minimized && onActiveSpace)
        }
        fullscreenDetector.observe(windows: evidence, surfaces: result.fullscreenSurfaces,
            displays: displays.map(\.geometry), runningPIDs: result.runningPIDs,
            successfulPIDs: result.successfulPIDs, closed: result.confirmedClosed,
            scannedPIDs: result.scannedPIDs, processLaunches: result.processLaunches,
            presentingPID: result.presentingPID, frontPID: result.frontPID,
            now: ProcessInfo.processInfo.systemUptime)
    }
    func activeSpace(for display: DisplayState) -> UInt64? {
        display.spaceValue(in: activeSpaces,separateSpaces: separateSpaces)
    }
    func windows(on display: DisplayState) -> [TrackedWindow] {
        windows(on: display,space: activeSpace(for: display))
    }
    func windows(on display: DisplayState, space: UInt64?) -> [TrackedWindow] {
        let visible = windows.filter { window in
            let owner = Geometry.owner(of: window.frame,displays: displays.map(\.geometry))?.id
            return owner == display.geometry.id && SpaceFilter.includes(windowSpaces: window.spaces,
                activeSpace: space, allSpaces: settings.allSpaces)
        }
        let byToken = Dictionary(uniqueKeysWithValues: visible.map { ($0.token,$0) })
        return windowOrder.arranged(visible.map { LayoutItem(app: $0.bundleID,windows: [$0.token]) },groupByApp: settings.groupItemsByApp)
            .flatMap(\.windows).compactMap { byToken[$0] }
    }
    func persistWindowOrder() {
        orderWriter.submit(windowOrder)
    }
    func taskbarWindows(on display: DisplayState, space: UInt64?) -> [TrackedWindow] {
        let excluded = Set(settings.excludedTaskbarApps)
        return windows(on:display,space:space).filter { !excluded.contains($0.bundleID) }
    }
    func setGroupItemsByApp(_ enabled: Bool) {
        guard enabled != settings.groupItemsByApp else { return }
        windowOrder.setGrouping(enabled,items: windows.map { LayoutItem(app: $0.bundleID,windows: [$0.token]) })
        persistWindowOrder()
        settings.groupItemsByApp = enabled
        writeStatus()
    }
    private func reorderSlots(on panel: BarPanel, pinned: Bool) -> [TaskbarOrderSlot]? {
        guard reorderDisplayID == panel.displayID, panel.targetPresented, !panel.isSliding else { return nil }
        return panel.buttons.compactMap { button in
            guard (button.pinnedBundleID != nil) == pinned, let item = button.reorderItem else { return nil }
            return TaskbarOrderSlot(item:item,minX:button.frame.minX,maxX:button.frame.maxX)
        }
    }

    private func commitReorder(on panel: BarPanel, apply: () -> Void) {
        var origins = Dictionary(uniqueKeysWithValues: panels.map { ($0.key,$0.value.reorderOrigins()) })
        origins[panel.displayID]?.merge(panel.background.endReorderPreview()) { _, visible in visible }
        apply()
        // Finish AppKit's drop before replacing or repositioning its views.
        DispatchQueue.main.async { [weak self] in self?.render(reorderFrom: origins); self?.writeStatus() }
    }

    func reorder(_ source: TaskButton, on panel: BarPanel, at x: CGFloat, commit: Bool) -> Bool {
        let pinned = source.pinnedBundleID != nil
        let grouped = pinned || settings.groupItemsByApp
        guard let item = source.draggedItem, let slots = reorderSlots(on:panel,pinned:pinned),
              let destination = TaskbarReorder.destination(source:item,x:source.reorderProbe(at:x),slots:slots,groupByApp:grouped) else { return false }
        source.previewReorder(at:x,boundary:destination.boundaryX,group:grouped && destination.target.app != item.app)
        guard commit else { return true }
        if let pinnedID = source.pinnedBundleID {
            let targetApp = destination.target.app
            if targetApp != pinnedID {
                guard let fromIndex = settings.pinnedTaskbarApps.firstIndex(of: pinnedID) else { return false }
                var updated = settings.pinnedTaskbarApps
                updated.remove(at: fromIndex)
                let insertAt: Int
                if let targetIndex = updated.firstIndex(of: targetApp) {
                    insertAt = destination.target.after ? targetIndex + 1 : targetIndex
                } else {
                    insertAt = updated.count
                }
                updated.insert(pinnedID,at: min(max(0,insertAt),updated.count))
                guard updated != settings.pinnedTaskbarApps else { return false }
                commitReorder(on:panel) { settings.pinnedTaskbarApps = updated }
                return true
            }
            guard !item.windows.isEmpty else { return false }
        }
        var updated = windowOrder
        guard updated.move(item,to:destination.target,groupByApp:settings.groupItemsByApp) else { return false }
        if pinned {
            let appItems = slots.filter { $0.item.app == item.app }.map(\.item)
            let after = updated.arranged(appItems,groupByApp:settings.groupItemsByApp)
            guard after.flatMap(\.windows) != appItems.flatMap(\.windows) else { return false }
        }
        commitReorder(on:panel) {
            windowOrder = updated; persistWindowOrder()
        }
        return true
    }
    func makePanel(display: DisplayState) -> BarPanel {
        let p = BarPanel(display: display,separateSpaces: separateSpaces)
        p.pointerCrossed = { [weak self] in self?.pointerDidMove() }
        p.background.contextMenuProvider = { [weak self] in self?.taskbarContextMenu() }
        p.background.reorderDestination = { [weak self,weak p] source,x,commit in
            guard let self, let p else { return false }
            return self.reorder(source,on: p,at: x,commit: commit)
        }
        p.presentationSettled = { [weak self] in
            self?.updateMousePassthrough(); self?.writeStatus(); self?.scheduleDesktopPreparation()
            self?.updateTaskbarPointerLight(at: NSEvent.mouseLocation)
            if let self, self.settings.autoHideTaskbar || !self.fullscreenHiddenDisplays.isEmpty {
                self.reconcilePreviewHover()
            }
        }
        p.shelfButton.enter = { [weak self] in self?.reconcilePreviewHover() }
        p.shelfButton.context = { [weak self] in self?.appsContextMenu() ?? AppMenu() }
        p.shelfButton.clicked = { [weak self,weak p] in
            guard let self, let p, self.settings.appPanelEnabled,
                  let current = self.displays.first(where: { $0.geometry.id == p.displayID && $0.uuid == p.displayUUID }) else { return }
            self.stickies.hide(animated: false)
            self.runningApps.hide(animated: false)
            self.shelf.toggle(at: self.screenRect(p.shelfButton),on: current.screen,style: self.settings.style)
        }
        p.runningAppsButton.enter = { [weak self, weak p] in
            guard let self, let p, self.settings.runningAppsEnabled, !self.shelf.occupied, !self.windowSwitcher.active,
                  !self.clipboard.locked, !self.stickies.isLockedOpen, !self.runningApps.isLockedOpen,
                  !self.trackingMenu, self.reorderDisplayID == nil,
                  NSEvent.pressedMouseButtons == 0,
                  let current = self.displays.first(where: { $0.geometry.id == p.displayID && $0.uuid == p.displayUUID }) else { return }
            guard self.settings.runningAppsOpenTrigger == .hover else {
                self.dismissAllHoverPopovers()
                return
            }
            guard !self.isUtilityHoverSuppressed(.runningApps, displayID: current.geometry.id, at: NSEvent.mouseLocation) else { return }
            let anchor = self.screenRect(p.runningAppsButton)
            if let handoff = self.activeHoverPopoverPose(on: current.geometry.id, excluding: .runningApps) {
                self.cancelPreviewHover()
                handoff.dismiss()
                self.runningApps.scheduleHover(
                    anchor: anchor,
                    screen: current.screen,
                    style: self.settings.style,
                    showDelay: 0,
                    handoffFrom: handoff.pose
                )
            } else {
                self.cancelPreviewHover()
                self.preview.hide()
                if self.stickies.mode == .hover { self.stickies.hide() }
                self.runningApps.scheduleHover(
                    anchor: anchor,
                    screen: current.screen,
                    style: self.settings.style,
                    showDelay: self.settings.previewShowDelay / 1000
                )
            }
        }
        p.runningAppsButton.leave = { [weak self] in
            let point = NSEvent.mouseLocation
            self?.updateUtilityHoverSuppression(at: point)
            self?.runningApps.cancelHoverSchedule()
            self?.runningApps.pointerEvent(
                nil,
                at: point,
                overButton: false,
                trackingMenu: self?.trackingMenu ?? false,
                hideDelay: (self?.settings.previewHideDelay ?? 100) / 1000
            )
        }
        p.runningAppsButton.context = { [weak self, weak p] in
            guard let self, let p,
                  let current = self.displays.first(where: { $0.geometry.id == p.displayID && $0.uuid == p.displayUUID }) else { return AppMenu() }
            self.cancelPreviewHover()
            self.preview.hide(animated: false)
            return self.runningAppsButtonContextMenu(anchor: self.screenRect(p.runningAppsButton), on: current.screen)
        }
        p.runningAppsButton.clicked = { [weak self, weak p] in
            guard let self, let p, self.settings.runningAppsEnabled,
                  let current = self.displays.first(where: { $0.geometry.id == p.displayID && $0.uuid == p.displayUUID }) else { return }
            self.cancelPreviewHover()
            self.preview.hide(animated: false)
            self.stickies.hide(animated: false)
            if self.shelf.occupied { self.shelf.dismiss(.escape) }
            if self.runningApps.isLockedOpen && self.runningApps.displayID == current.geometry.id {
                self.suppressUtilityHoverUntilPointerLeaves(.runningApps, displayID: current.geometry.id)
            }
            self.runningApps.toggle(at: self.screenRect(p.runningAppsButton), on: current.screen, style: self.settings.style)
        }
        p.clipboardButton.clicked = { [weak self,weak p] in
            guard let self, let p else { return }
            if self.clipboard.locked { self.clipboard.hide() }
            else if self.clipboard.visible { self.clipboard.lock() }
            else { self.showClipboard(p,hover:false) }
        }
        p.clipboardButton.enter = { [weak self,weak p] in
            guard let self, let p, self.clipboard.options.hover, !self.clipboard.visible else { return }
            self.clipboard.hoverWork?.cancel()
            let item = DispatchWorkItem { [weak self,weak p] in
                guard let self, let p, !self.trackingMenu, !self.shelf.occupied, !self.windowSwitcher.active,
                      !self.clipboard.visible, !self.clipboard.locked, !self.stickies.isLockedOpen, !self.runningApps.isLockedOpen,
                      self.screenRect(p.clipboardButton).contains(NSEvent.mouseLocation) else { return }
                self.showClipboard(p,hover:true)
            }
            self.clipboard.hoverWork = item
            if self.activeHoverPopoverPose(on: p.displayID, excluding: .clipboard) != nil {
                item.perform()
            } else {
                DispatchQueue.main.asyncAfter(deadline:.now()+self.settings.previewShowDelay/1000,execute:item)
            }
        }
        p.clipboardButton.leave = { [weak self] in
            self?.clipboard.hoverWork?.cancel()
            self?.clipboard.pointer(NSEvent.mouseLocation,event:nil)
        }
        p.clipboardButton.context = { [weak self,weak p] in
            guard let self, let p else { return AppMenu() }
            self.clipboard.hide()
            var menu = self.clipboard.menu()
            menu.command(L10n.tr("Open Clipboard")) { [weak self,weak p] in
                if let p { self?.showClipboard(p,hover:false) }
            }
            return menu
        }
        p.stickiesButton.enter = { [weak self, weak p] in
            guard let self, let p, self.settings.stickiesEnabled, !self.shelf.occupied, !self.windowSwitcher.active,
                  !self.clipboard.locked, !self.stickies.isLockedOpen, !self.runningApps.isLockedOpen,
                  !self.trackingMenu, self.reorderDisplayID == nil,
                  NSEvent.pressedMouseButtons == 0,
                  let current = self.displays.first(where: { $0.geometry.id == p.displayID && $0.uuid == p.displayUUID }) else { return }
            guard self.settings.stickiesOpenTrigger == .hover else {
                self.dismissAllHoverPopovers()
                return
            }
            guard !self.isUtilityHoverSuppressed(.stickies, displayID: current.geometry.id, at: NSEvent.mouseLocation) else { return }
            let anchor = self.screenRect(p.stickiesButton)
            if let handoff = self.activeHoverPopoverPose(on: current.geometry.id, excluding: .stickies) {
                self.cancelPreviewHover()
                handoff.dismiss()
                self.stickies.scheduleHover(
                    anchor: anchor,
                    screen: current.screen,
                    style: self.settings.style,
                    cardSize: self.settings.stickiesCardSize,
                    customCardHeight: self.settings.stickiesCardHeight.map { CGFloat($0) },
                    showDelay: 0,
                    handoffFrom: handoff.pose
                )
            } else {
                self.cancelPreviewHover()
                self.preview.hide()
                if self.runningApps.mode == .hover { self.runningApps.hide() }
                self.stickies.scheduleHover(
                    anchor: anchor,
                    screen: current.screen,
                    style: self.settings.style,
                    cardSize: self.settings.stickiesCardSize,
                    customCardHeight: self.settings.stickiesCardHeight.map { CGFloat($0) },
                    showDelay: self.settings.previewShowDelay / 1000
                )
            }
        }
        p.stickiesButton.leave = { [weak self] in
            let point = NSEvent.mouseLocation
            self?.updateUtilityHoverSuppression(at: point)
            self?.stickies.cancelHoverSchedule()
            self?.stickies.pointerEvent(nil, at: point, overButton: false,
                                        trackingMenu: self?.trackingMenu ?? false,
                                        hideDelay: (self?.settings.previewHideDelay ?? 100) / 1000)
        }
        p.stickiesButton.context = { [weak self, weak p] in
            guard let self, let p,
                  let current = self.displays.first(where: { $0.geometry.id == p.displayID && $0.uuid == p.displayUUID }) else { return AppMenu() }
            self.cancelPreviewHover()
            self.preview.hide(animated: false)
            self.runningApps.hide(animated: false)
            return self.stickiesContextMenu(anchor: self.screenRect(p.stickiesButton), on: current.screen)
        }
        p.stickiesButton.clicked = { [weak self, weak p] in
            guard let self, let p, self.settings.stickiesEnabled,
                  let current = self.displays.first(where: { $0.geometry.id == p.displayID && $0.uuid == p.displayUUID }) else { return }
            self.cancelPreviewHover()
            self.preview.hide(animated: false)
            self.runningApps.hide(animated: false)
            if self.stickies.isLockedOpen && self.stickies.displayID == current.geometry.id {
                self.suppressUtilityHoverUntilPointerLeaves(.stickies, displayID: current.geometry.id)
            }
            self.stickies.toggle(at: self.screenRect(p.stickiesButton), on: current.screen,
                                 style: self.settings.style, cardSize: self.settings.stickiesCardSize,
                                 customCardHeight: self.settings.stickiesCardHeight.map { CGFloat($0) })
        }
        return p
    }
    /// Dock/menu-bar work-area changes do not invalidate desktop surfaces.
    @discardableResult func screenParametersDidChange(_ latest: [DisplayState]) -> Bool {
        let geometryChanged = displays.count != latest.count || displays.contains { old in
            !latest.contains { $0.uuid == old.uuid && $0.geometry == old.geometry }
        }
        displays = latest // Refresh NSScreen references even when only visibleFrame changed.
        if settings.taskbarEnabled {
            stickies.reclampFloatingWindows()
        }
        if geometryChanged {
            if settings.taskbarEnabled {
                preview.hide()
                clipboard.hide(animated: false)
                stickies.hide()
                runningApps.hide()
            }
            rebuildPanels()
        }
        if settings.appPanelEnabled, let id = shelf.displayID, let display = latest.first(where: { $0.geometry.id == id }) {
            shelf.updateVisibleFrame(on: display.screen)
        }
        scheduleRefresh() // Coalesces work-area updates without hiding any panel.
        return geometryChanged
    }

    func rebuildPanels() {
        if !settings.taskbarEnabled {
            tearDownTaskbarPanels()
            if settings.appPanelEnabled, let id = shelf.displayID, !displays.contains(where: { $0.geometry.id == id }) {
                shelf.dismiss(.displayRemoved)
            }
            return
        }
        // Reconcile in place. Resolution/scale changes do not require a new
        // NSPanel, and adding a monitor must not blank the surviving monitors.
        let valid = Dictionary(uniqueKeysWithValues: displays.map { ($0.geometry.id,$0.uuid) })
        func survives(_ panel: BarPanel) -> Bool { valid[panel.displayID] == panel.displayUUID }
        let cache = desktopPanelCache
        cache.cancelPreparation()
        for (key,panel) in cache.panels where !survives(panel) {
            panel.stopPresentation(); cache.panels[key] = nil
            cache.contents[key] = nil; cache.publicationAttempts[key] = nil
        }
        for (id,panel) in cache.fullscreen where !survives(panel) {
            panel.stopPresentation(); cache.fullscreen[id] = nil
        }
        for panel in cache.retiring where !survives(panel) { panel.stopPresentation() }
        cache.retiring.removeAll { !survives($0) }
        for (id,panel) in panels where !survives(panel) {
            panel.stopPresentation(); panels[id] = nil
            cache.desktops[id] = nil; fullscreenReveal[id] = nil
            desktopDiscoveryPending.remove(id); deferredDesktopDiscovery[id] = nil
            deferredDiscoveryUpdates.remove(id); pendingSpaceTransitions[id] = nil; nativeFullscreenSpaces[id] = nil
        }
        cache.desktops = cache.desktops.filter { valid[$0.key] != nil }
        if let id = shelf.displayID, panels[id] == nil { shelf.dismiss(.taskbarRebuild) }
        for display in displays where panels[display.geometry.id] == nil {
            panels[display.geometry.id] = makePanel(display: display)
        }
        // Invalidate layout snapshots, not their published surfaces. Inactive
        // desktops are laid out against the new geometry before their next visit.
        cache.contents.removeAll(); cache.publicationAttempts.removeAll()
        for (key,panel) in cache.panels {
            guard let display = displays.first(where: { $0.geometry.id == key.display }) else { continue }
            panel.configureFrame(display: display,height: settings.barStyle.panelHeight)
        }
        updateFullscreenReveal(renderChanges: false)
        render()
    }
    func canPrepareDesktopPanels() -> Bool {
        guard settings.taskbarEnabled, !shelf.occupied, reorderDisplayID == nil, !trackingMenu,
              !panels.values.contains(where: { $0.desktopArrivalPending || $0.isSliding }) else { return false }
        let latest = readActiveSpaces()
        return displays.allSatisfy { display in
            guard let state = display.spaceValue(in: latest,separateSpaces: separateSpaces) else { return false }
            return state.id == activeSpace(for: display) && state.kind != .unknown
        }
    }
    func render(reorderFrom: [UInt32:[String:NSRect]] = [:], only displayIDs: Set<UInt32>? = nil) {
        if !settings.taskbarEnabled || onboarding?.hidesTaskbar == true {
            if !panels.isEmpty || !desktopPanelCache.panels.isEmpty || !desktopPanelCache.fullscreen.isEmpty || !desktopPanelCache.retiring.isEmpty {
                tearDownTaskbarPanels()
            }
            scheduleBadgeTimerIfNeeded()
            settingsWindow?.updateStatus()
            return
        }
        // A single full reconciliation supersedes partial maintenance updates.
        // Pointer/Space routing is outside this gate and remains immediate.
        if !handlingSpaceChange && motionWork.deferIfNeeded(.render,{ [weak self] in self?.render() }) { return }
        if settings.autoHideTaskbar {
            // Applying auto-hide also hides the inactive desktops immediately.
            for panel in desktopPanelCache.panels.values where panel.keepsDesktopSurfaceVisible {
                panel.keepsDesktopSurfaceVisible = false
                if panels.values.contains(where: { $0 === panel }) {
                    // Published active panels keep the normal reversible hide
                    // animation. Invalidate only an unfinished inactive draw.
                    if panel.desktopArrivalPending { panel.prepareDesktopChange() }
                } else {
                    panel.setPresented(false,animated: false)
                    panel.resetDesktopInteraction()
                }
            }
        }
        for display in displays {
            if let displayIDs, !displayIDs.contains(display.geometry.id) { continue }
            if let space = activeSpace(for: display),
               nativeFullscreenSpaces[display.geometry.id] != space,
               desktopPanelCache.desktops[display.geometry.id]?.contains(space) != true {
                panels[display.geometry.id]?.ignoresMouseEvents = true
                continue
            }
            let leavingFullscreen = selectDesktopPanel(on: display)
            guard let panel = panels[display.geometry.id] else { continue }
            renderPanel(panel,on: display,space: activeSpace(for: display),
                        leavingFullscreen: leavingFullscreen,reorderFrom: reorderFrom[display.geometry.id])
        }
        updateMousePassthrough()
        if preview.panel != nil || preview.isPreparing {
            reconcilePreviewHover()
            schedulePreviewDismiss()
        }
        scheduleBadgeTimerIfNeeded()
        settingsWindow?.updateStatus()
        scheduleDesktopPreparation()
    }
    private func computeTaskbarLayout(
        display: DisplayState,
        panel: BarPanel,
        allCurrent: [TrackedWindow]
    ) -> (
        layout: BarLayout,
        windowByToken: [String: TrackedWindow],
        pinnedIDs: [String],
        pinnedSet: Set<String>,
        dividerMetrics: TaskbarPinnedDivider.Metrics,
        leadingSpace: CGFloat,
        barRight: CGFloat,
        overflowWidth: CGFloat
    ) {
        let style = settings.barStyle
        let metrics = style.metrics
        let scale = style.size.scale
        let buttonHeight = metrics.controlHeight
        let gap = metrics.spacing
        let appPanelEnabled = settings.appPanelEnabled
        let shelfWidth = appPanelEnabled ? style.launcherWidth(showLabel: !style.isVista && settings.showAppsLabel) : 0
        let runningAppsEnabled = settings.runningAppsEnabled
        let runningAppsWidth = runningAppsEnabled
            ? TaskButton.utilityCapsuleWidth(
                count: cachedRunningAppsSnapshot.badgeCount,
                showsCount: settings.runningAppsShowCountBadge,
                style: style
            )
            : 0
        let stickiesEnabled = settings.stickiesEnabled
        let leadingSpace = (appPanelEnabled ? shelfWidth + gap : 0)
            + (runningAppsEnabled ? runningAppsWidth + gap : 0)
            + (stickiesEnabled ? buttonHeight + gap : 0)
            + (clipboard.options.button ? buttonHeight + gap : 0)
        let x = metrics.leadingInset + leadingSpace
        let pinnedIDs = settings.pinnedTaskbarApps
        let pinnedSet = Set(pinnedIDs)
        let currentByApp = Dictionary(grouping: allCurrent, by: \.bundleID)
        let windowByToken = Dictionary(allCurrent.map { ($0.token, $0) }, uniquingKeysWith: { first, _ in first })
        var pinnedInputs: [LayoutItem] = []
        for bundleID in pinnedIDs {
            if let members = currentByApp[bundleID], !members.isEmpty {
                pinnedInputs.append(contentsOf: members.map { LayoutItem(app: bundleID, windows: [$0.token]) })
            } else {
                pinnedInputs.append(LayoutItem(app: bundleID, windows: []))
            }
        }
        let unpinnedInputs = allCurrent.filter { !pinnedSet.contains($0.bundleID) }.map { LayoutItem(app: $0.bundleID, windows: [$0.token]) }
        let barWidth = panel.frame.width > 0 ? panel.frame.width : display.screen.frame.width
        let barRight = barWidth - metrics.trailingInset
        let overflowWidth = 36 * scale
        let defaultCompactWidth = buttonHeight / scale
        let activeBadges = settings.taskbarNotificationBadges ? badgeReader.badges : [:]
        var compactWidths: [String: CGFloat] = [:]
        for bundleID in pinnedIDs where currentByApp[bundleID]?.isEmpty ?? true {
            compactWidths[bundleID] = TaskButton.compactCapsuleWidth(
                count: 1,
                notificationBadge: activeBadges[bundleID],
                style: style
            )
        }
        for (bundleID, members) in currentByApp {
            compactWidths[bundleID] = TaskButton.compactCapsuleWidth(
                count: members.count,
                notificationBadge: activeBadges[bundleID],
                style: style
            )
        }
        let forcedMergedApps = Set(settings.taskbarAppDisplayOverrides.keys)
        let iconOnlyApps = Set(settings.taskbarAppDisplayOverrides.filter { $0.value == .iconOnly }.keys)
        let dividerMetrics = TaskbarPinnedDivider.metrics(for: style)
        let layout = LayoutEngine.layout(
            pinnedInputs + unpinnedInputs,
            available: max(0, barRight - x) / scale,
            previousGroups: panel.groups,
            spacing: gap / scale,
            buttonWidth: settings.buttonWidth,
            groupByApp: settings.groupItemsByApp,
            mergeMode: settings.mergeMode,
            showMergedAppName: settings.showMergedAppName,
            compactWidths: compactWidths,
            defaultCompactWidth: defaultCompactWidth,
            forcedMergedApps: forcedMergedApps,
            iconOnlyApps: iconOnlyApps,
            pinnedApps: pinnedSet,
            dividerReserve: dividerMetrics.reserve / scale
        )
        return (layout, windowByToken, pinnedIDs, pinnedSet, dividerMetrics, leadingSpace, barRight, overflowWidth)
    }
    func renderPanel(_ panel: BarPanel, on display: DisplayState, space: UInt64?,
                     preparing: Bool = false, leavingFullscreen: Bool = false,
                     reorderFrom: [String:NSRect]? = nil) {
        let style = settings.barStyle
        let metrics = style.metrics
        let scale = style.size.scale
        if !preparing, let space {
            desktopPanelCache.contents[DesktopPanelKey(display: display.geometry.id,space: space)] = nil
        }
        // Keep the outgoing control tree untouched until the destination is
        // classified. Fullscreen hiding below also runs before any slot changes.
        if !preparing && pendingSpaceTransitions[display.geometry.id] == .unknown {
            panel.ignoresMouseEvents = true; return
        }
        if !preparing && panel.fullscreenActive &&
            pendingSpaceTransitions[display.geometry.id] == .desktop {
            // A retained custom-fullscreen desktop needs fresh classification.
            panel.ignoresMouseEvents = true
            panel.setPresented(false,animated: false)
            return
        }
        let fullscreen = !preparing && fullscreenHiddenDisplays.contains(display.geometry.id)
        let nativeFullscreen = nativeFullscreenSpaces[display.geometry.id] == space && space != nil
        let enteringFullscreen = fullscreen && !panel.fullscreenActive
        defer { panel.fullscreenActive = fullscreen }
        var previousPositions = panel.layoutPositions()
        let previousAppearance = panel.contentAppearance()
        let nextSpace = space
        let spaceChanged = panel.renderedSpace != nil && nextSpace != nil && panel.renderedSpace != nextSpace
        defer { if let nextSpace { panel.renderedSpace = nextSpace } }
        let canAnimate = panel.isVisible && panel.alphaValue == 1 &&
            panel.targetPresented && !panel.isSliding && !panel.desktopArrivalPending && reorderDisplayID == nil
        let discoveryUpdate = preparing || spaceChanged || desktopDiscoveryPending.contains(display.geometry.id) ||
            deferredDiscoveryUpdates.contains(display.geometry.id)
        if spaceChanged && !fullscreen && !panel.fullscreenActive { panel.prepareDesktopChange() }
        panel.configureFrame(display: display,height: style.panelHeight)
        let allCurrent = taskbarWindows(on: display,space: space)
        if !preparing && shouldHideBar(on: display.geometry.id) {
            if hoverDisplayID == display.geometry.id { cancelPreviewHover(); hoverDisplayID = nil }
            preview.hide(on: display.geometry.id)
            if clipboard.displayID == display.geometry.id { clipboard.hide() }
            stickies.hide(on: display.geometry.id)
            runningApps.hide(on: display.geometry.id)
            panel.setPresented(false,fadeOut: enteringFullscreen); return
        }
        panel.background.configure(style)
        // Keep controls alive across inventory refreshes so a scan cannot discard
        // the button between mouse-down and mouse-up (or cancel its hover).
        let previous = panel.buttons
        var reusable = Dictionary(uniqueKeysWithValues: previous.compactMap { b -> (String,TaskButton)? in
            let key = b.accessibilityIdentifier(); return key.isEmpty ? nil : (key,b)
        })
        panel.buttons.removeAll()
        let buttonY = metrics.controlY, buttonHeight = metrics.controlHeight, gap = metrics.spacing
        let appPanelEnabled = settings.appPanelEnabled
        let showsAppsLabel = !style.isVista && settings.showAppsLabel
        let shelfWidth = appPanelEnabled ? style.launcherWidth(showLabel:showsAppsLabel) : 0
        panel.shelfButton.isHidden = !appPanelEnabled
        panel.shelfButton.text = showsAppsLabel ? L10n.tr("Apps") : ""
        panel.shelfButton.frame = NSRect(x:metrics.leadingInset,y:style.isVista ? 0 : buttonY,
                                         width:shelfWidth,height:style.launcherHeight)
        panel.shelfButton.selected = appPanelEnabled && !preparing && shelf.occupied && shelf.displayID == display.geometry.id
        let shelfSpace = appPanelEnabled ? shelfWidth + gap : 0
        let runningAppsEnabled = settings.runningAppsEnabled
        let runningAppsCount = cachedRunningAppsSnapshot.badgeCount
        let runningAppsWidth = runningAppsEnabled
            ? TaskButton.utilityCapsuleWidth(
                count: runningAppsCount,
                showsCount: settings.runningAppsShowCountBadge,
                style: style
            )
            : 0
        let runningAppsSpace = runningAppsEnabled ? runningAppsWidth + gap : 0
        panel.runningAppsButton.isHidden = !runningAppsEnabled
        panel.runningAppsButton.text = ""
        panel.runningAppsButton.showsSingleCount = settings.runningAppsShowCountBadge
        panel.runningAppsButton.count = settings.runningAppsShowCountBadge ? runningAppsCount : 0
        panel.runningAppsButton.toolTip = runningAppsCount > 0 ? L10n.fmt("Running Apps (%lld)", runningAppsCount) : L10n.tr("Running Apps")
        panel.runningAppsButton.setAccessibilityLabel(runningAppsCount > 0 ? L10n.fmt("Running Apps, %lld running", runningAppsCount) : L10n.tr("Running Apps"))
        panel.runningAppsButton.frame = NSRect(x: metrics.leadingInset + shelfSpace, y: buttonY, width: runningAppsWidth, height: buttonHeight)
        panel.runningAppsButton.selected = runningAppsEnabled && !preparing && runningApps.isLockedOpen && runningApps.displayID == display.geometry.id

        let stickiesEnabled = settings.stickiesEnabled
        panel.clipboardButton.isHidden = !clipboard.options.button
        panel.clipboardButton.frame = NSRect(x: metrics.leadingInset + shelfSpace + runningAppsSpace + (stickiesEnabled ? buttonHeight + gap : 0), y: buttonY, width:buttonHeight,height:buttonHeight)
        panel.clipboardButton.selected = !preparing && clipboard.locked && clipboard.displayID == display.geometry.id
        panel.clipboardButton.icon = clipboard.options.pausedUntil == nil ? BarPanel.clipboardIcon : BarPanel.pausedIcon
        panel.stickiesButton.isHidden = !stickiesEnabled
        panel.stickiesButton.text = ""
        panel.stickiesButton.frame = NSRect(x: metrics.leadingInset + shelfSpace + runningAppsSpace, y: buttonY, width: buttonHeight, height: buttonHeight)
        panel.stickiesButton.selected = stickiesEnabled && !preparing && stickies.isLockedOpen && stickies.displayID == display.geometry.id
        let computed = computeTaskbarLayout(display: display, panel: panel, allCurrent: allCurrent)
        let leadingSpace = computed.leadingSpace
        var x = metrics.leadingInset + leadingSpace
        let pinnedIDs = computed.pinnedIDs
        let pinnedSet = computed.pinnedSet
        let windowByToken = computed.windowByToken
        let barRight = computed.barRight
        let overflowWidth = computed.overflowWidth
        let dividerMetrics = computed.dividerMetrics
        let layout = computed.layout
        panel.groups = layout.collapsedApps
        panel.pinnedDivider.isHidden = true
        func configureReorderCallbacks(for button: TaskButton) {
            button.reorderStarted = { [weak self] in
                guard let self else { return }
                self.reorderDisplayID = display.geometry.id
                self.cancelPreviewHover(); self.preview.hide()
                self.updateMousePassthrough()
            }
            button.reorderEnded = { [weak self] in
                guard let self else { return }
                self.reorderDisplayID = nil
                for bar in self.panels.values {
                    let origins = bar.background.endReorderPreview()
                    if !origins.isEmpty { bar.animateReorder(from:origins) }
                }
                self.updateMousePassthrough()
                if self.settings.autoHideTaskbar || !self.fullscreenHiddenDisplays.isEmpty {
                    self.updateFullscreenReveal()
                }
                self.resumeDesktopPreparationIfNeeded()
            }
        }
        var sawPinned = false
        var placedDivider = false
        var badgedApps: Set<String> = []
        for (i,item) in layout.items.enumerated() {
            let isPinned = pinnedSet.contains(item.app)
            if !isPinned && sawPinned && !placedDivider {
                let spanStart = x-gap
                let divX = ((spanStart+(dividerMetrics.totalSpan-dividerMetrics.width)/2)*2).rounded()/2
                let divY = ((buttonY+(buttonHeight-dividerMetrics.height)/2)*2).rounded()/2
                panel.pinnedDivider.frame = NSRect(x: divX,y: divY,width: dividerMetrics.width,height: dividerMetrics.height)
                panel.pinnedDivider.configure(style,size: panel.pinnedDivider.bounds.size)
                panel.pinnedDivider.isHidden = false
                x += dividerMetrics.reserve
                placedDivider = true
            }
            if isPinned { sawPinned = true }
            if item.windows.isEmpty {
                let bundleID = item.app
                let otherDesktopMembers = windows.filter { $0.bundleID == bundleID }
                let rawBadge = settings.taskbarNotificationBadges ? badgeReader.badges[bundleID] : nil
                let badge = (rawBadge?.isEmpty == false && badgedApps.insert(bundleID).inserted) ? rawBadge : nil
                let key = "pinned-\(bundleID)"
                let b = reusable.removeValue(forKey: key) ?? TaskButton()
                b.frame = NSRect(x: x,y: buttonY,width: layout.widths[i]*scale,height: buttonHeight)
                b.icon = otherDesktopMembers.first.flatMap { appIcons[TaskbarAppIdentity($0.identity)] } ?? pinnedIcon(for: bundleID) ?? TaskbarIconCache.fallbackApplicationIcon
                b.text = ""; b.count = 1; b.notificationBadge = badge
                b.isMergedApp = false; b.compactContent = true
                b.pinnedBundleID = bundleID
                b.reorderItem = item
                b.targetTokens = otherDesktopMembers.map(\.token)
                configureReorderCallbacks(for: b)
                b.selected = false
                let (appName, running) = pinnedAppStatus(for: bundleID)
                b.showsRunningIndicator = running
                b.setAccessibilityLabel(running ? L10n.fmt("%@, running", appName) : appName)
                b.setAccessibilityIdentifier(key)
                b.toolTip = appName
                b.clicked = { [weak self,weak b] in
                    guard let self, let b else { return }
                    let otherDesktopMembers = self.windows.filter { $0.bundleID == bundleID }
                    if otherDesktopMembers.count > 1 { self.showPreview(otherDesktopMembers,button: b,display: display) }
                    else if let window = otherDesktopMembers.first {
                        self.suppressPreviewUntilPointerLeaves(button: b,displayID: display.geometry.id)
                        self.activateFromCapsule(window)
                    } else {
                        self.openPinnedApp(bundleID)
                    }
                }
                b.middleClicked = otherDesktopMembers.count == 1 ? { [weak self] in
                    guard let self, self.settings.middleClickClosesWindow, let window = otherDesktopMembers.first else { return }
                    Task { await self.performPreviewAction(.closeWindow,on: window) }
                } : nil
                b.enter = !otherDesktopMembers.isEmpty ? { [weak self,weak b] in
                    guard let self, let b else { return }
                    self.scheduleHoverPreview(otherDesktopMembers,button: b,display: display)
                } : nil
                b.leave = { [weak self,weak b] in
                    guard let self, let b else { return }
                    self.leaveHoverPreview(button: b)
                }
                b.fileDragEntered = { [weak self] in
                    self?.cancelPreviewHover(); self?.preview.hide()
                }
                b.fileDragActivate = { [weak self] in
                    guard let self, !self.shouldHideBar(on: display.geometry.id) else { return }
                    self.preview.hide()
                    if let target = self.windows.first(where: { $0.bundleID == bundleID }) { self.activate(target) }
                    else { self.openPinnedApp(bundleID) }
                }
                b.context = { [weak self,weak b] in
                    guard let self, let b else { return AppMenu() }
                    self.suppressPreviewUntilPointerLeaves(button: b,displayID: display.geometry.id,animated: false)
                    return self.pinnedContextMenu(bundleID)
                }
                if b.superview == nil { panel.background.controls.addSubview(b) }
                panel.buttons.append(b); x += layout.widths[i]*scale+gap
                continue
            }
            let members = item.windows.compactMap { windowByToken[$0] }
            guard let window = members.first else { continue }
            let override = settings.taskbarAppDisplayOverrides[window.bundleID]
            let merged = layout.collapsedApps.contains(window.bundleID) || override != nil
            let iconOnly = layout.collapsedToIcons || override == .iconOnly || (merged && !settings.showMergedAppName)
            let key = !merged ? "window-\(window.identity.windowID)" : "group-\(window.bundleID)"
            let b: TaskButton
            if let existing = reusable.removeValue(forKey: key) {
                b = existing
            } else if isPinned, let stub = reusable.removeValue(forKey: "pinned-\(window.bundleID)") {
                if previewHoverButton === stub || previewAnchorButton === stub {
                    cancelPreviewHover()
                    previewAnchorButton = nil
                    preview.hide()
                }
                b = stub
                if let oldPosition = previousPositions.removeValue(forKey: "pinned-\(window.bundleID)") {
                    previousPositions[key] = oldPosition
                }
            } else {
                b = TaskButton()
            }
            b.frame = NSRect(x: x,y: buttonY,width: layout.widths[i]*scale,height: buttonHeight)
            b.icon = appIcons[TaskbarAppIdentity(window.identity)] ?? (isPinned ? pinnedIcon(for: window.bundleID) : nil) ?? TaskbarIconCache.fallbackApplicationIcon
            b.text = iconOnly ? "" : (merged ? window.appName : (window.title.isEmpty ? window.appName : window.title)); b.count = members.count
            let rawBadge = settings.taskbarNotificationBadges ? badgeReader.badges[window.bundleID] : nil
            b.notificationBadge = (rawBadge?.isEmpty == false && badgedApps.insert(window.bundleID).inserted) ? rawBadge : nil
            b.isMergedApp = merged
            b.compactContent = iconOnly
            b.pinnedBundleID = isPinned ? window.bundleID : nil
            b.showsRunningIndicator = isPinned && iconOnly
            b.reorderItem = item
            b.targetTokens = members.map(\.token)
            configureReorderCallbacks(for: b)
            b.selected = selectedForFeedback(members)
            let accessibilityLabel = members.count > 1 ? L10n.fmt("%1$@, %2$lld windows", window.appName, members.count) :
                (b.text.isEmpty ? window.appName : L10n.fmt("%1$@: %2$@", window.appName, b.text))
            b.setAccessibilityLabel(b.showsRunningIndicator && members.count == 1 ? L10n.fmt("%@, running", accessibilityLabel) : accessibilityLabel)
            b.setAccessibilityIdentifier(key)
            b.toolTip = members.count > 1 ? L10n.fmt("%1$lld %2$@ windows", members.count, window.appName) : (b.text.isEmpty ? window.appName : b.text)
            b.clicked = { [weak self,weak b] in
                guard let self, let b else { return }
                if members.count > 1 { self.showPreview(members,button: b,display: display) }
                else { self.suppressPreviewUntilPointerLeaves(button: b,displayID: display.geometry.id); self.activateFromCapsule(window) }
            }
            b.middleClicked = members.count == 1 ? { [weak self] in
                guard let self, self.settings.middleClickClosesWindow else { return }
                Task { await self.performPreviewAction(.closeWindow,on: window) }
            } : nil
            b.enter = { [weak self,weak b] in
                guard let self, let b else { return }
                self.scheduleHoverPreview(members,button: b,display: display)
            }
            b.leave = { [weak self,weak b] in
                guard let self, let b else { return }
                self.leaveHoverPreview(button:b)
            }
            b.fileDragEntered = { [weak self] in
                self?.cancelPreviewHover(); self?.preview.hide()
            }
            b.fileDragActivate = (isPinned || members.count == 1) ? { [weak self] in
                guard let self, !self.shouldHideBar(on: display.geometry.id),
                      let target = self.windows.first(where: { $0.identity == window.identity }) else { return }
                self.preview.hide(); self.activate(target)
            } : nil
            b.context = { [weak self,weak b] in
                guard let self, let b else { return AppMenu() }
                self.suppressPreviewUntilPointerLeaves(button:b,displayID:display.geometry.id,animated:false)
                return members.count > 1 ? self.mergedContextMenu(members,pinned: isPinned) : self.contextMenu(window,pinned: isPinned)
            }
            if b.superview == nil { panel.background.controls.addSubview(b) }
            panel.buttons.append(b); x += layout.widths[i]*scale+gap
        }
        if !layout.overflow.isEmpty {
            let b = reusable.removeValue(forKey: "overflow") ?? TaskButton(); b.setAccessibilityIdentifier("overflow")
            let overflowX = min(x, max(metrics.leadingInset + leadingSpace, barRight - overflowWidth))
            b.frame = NSRect(x: overflowX,y: buttonY,width: overflowWidth,height: buttonHeight)
            b.icon = b.icon ?? NSImage(systemSymbolName: "ellipsis",accessibilityDescription: L10n.tr("More windows"))
            b.text = ""; b.count = 1; b.notificationBadge = nil; b.isMergedApp = false; b.compactContent = true
            b.pinnedBundleID = nil; b.reorderItem = nil; b.targetTokens = []; b.selected = false
            b.setAccessibilityLabel(L10n.tr("More items"))
            let hasOverflowStubs = layout.overflow.contains { $0.windows.isEmpty }
            let overflowPinnedItems = layout.overflow.filter { pinnedSet.contains($0.app) }
            let overflowUnpinnedWindows = layout.overflow.filter { !pinnedSet.contains($0.app) }.flatMap(\.windows).compactMap { windowByToken[$0] }
            let overflowWindows = layout.overflow.flatMap(\.windows).compactMap { windowByToken[$0] }
            if !hasOverflowStubs {
                b.clicked = { [weak self,weak b] in guard let self, let b else { return }; self.showPreview(overflowWindows,button: b,display: display) }
            } else {
                b.clicked = { [weak self,weak b] in
                    guard let self, let b else { return }
                    self.presentOverflowMenu(pinnedItems: overflowPinnedItems,unpinnedWindows: overflowUnpinnedWindows,windowByToken: windowByToken,button: b)
                }
            }
            if b.superview == nil { panel.background.controls.addSubview(b) }; panel.buttons.append(b)
        }
        if allCurrent.isEmpty && pinnedIDs.isEmpty && !WindowControlPermission.granted {
            let b = reusable.removeValue(forKey: "empty") ?? TaskButton(); b.setAccessibilityIdentifier("empty")
            b.icon = b.icon ?? NSImage(systemSymbolName: "hand.raised",accessibilityDescription: nil)
            b.text = L10n.fmt("Allow %@ to show your windows", WindowControlPermission.name)
            b.frame = NSRect(x: metrics.leadingInset+leadingSpace,y: buttonY,
                width: min(TaskButton.titleWidth(b.text)*scale,settings.buttonWidth*scale,max(0,panel.frame.width-metrics.horizontalInsets-leadingSpace)),height: buttonHeight)
            b.clicked = { [weak self] in self?.showSettings() }
            if b.superview == nil { panel.background.controls.addSubview(b) }; panel.buttons.append(b)
        }
        let aligned = (appPanelEnabled ? [panel.shelfButton] : [])
            + (runningAppsEnabled ? [panel.runningAppsButton] : [])
            + (stickiesEnabled ? [panel.stickiesButton] : [])
            + (clipboard.options.button ? [panel.clipboardButton] : [])
            + panel.buttons
        if let first = aligned.first, let last = aligned.last {
            let contentWidth = last.frame.maxX-first.frame.minX
            let trailing = metrics.trailingInset
            let origin = settings.barAlignment.origin(contentWidth: contentWidth,panelWidth: panel.frame.width,
                                                  leading: metrics.leadingInset,trailing: trailing)
            let offset = origin-first.frame.minX
            for button in aligned { button.frame.origin.x += offset }
            if !panel.pinnedDivider.isHidden { panel.pinnedDivider.frame.origin.x += offset }
        }
        if !preparing {
            if appPanelEnabled {
                shelf.updateAnchor(screenRect(panel.shelfButton),on: display.geometry.id)
            }
            if runningAppsEnabled {
                runningApps.updateAnchor(screenRect(panel.runningAppsButton), on: display.geometry.id)
            }
            if stickiesEnabled {
                stickies.updateAnchor(screenRect(panel.stickiesButton), on: display.geometry.id)
            }
            if preview.panel != nil, preview.displayID == display.geometry.id {
                let anchorButton: TaskButton?
                if let existing = previewAnchorButton, panel.buttons.contains(where: { $0 === existing }) {
                    anchorButton = existing
                } else {
                    let previewTokens = Set(preview.cards.map(\.windowState.token))
                    let matched = panel.buttons.first { !previewTokens.isDisjoint(with: $0.targetTokens) }
                    previewAnchorButton = matched
                    anchorButton = matched
                }
                if let anchorButton {
                    preview.updateAnchor(screenRect(anchorButton), on: display.geometry.id)
                }
            }
        }
        let animateWidth = canAnimate && !discoveryUpdate && !spaceChanged
        let registeredSlots = globalShortcut.registeredSlotNumbers
        var slotCounter = 0
        for button in panel.buttons {
            if !preparing, slotBadgeDisplayID == display.geometry.id, button.reorderItem != nil, slotCounter < 9 {
                slotCounter += 1
                button.setShortcutBadge(registeredSlots.contains(slotCounter) ? slotCounter : nil, animated: false)
            } else {
                button.setShortcutBadge(nil, animated: false)
            }
        }
        // Artwork replacements fade even if they arrive in a later scan. A new
        // local item is not an artwork replacement and retains its normal motion.
        let fadeContent = canAnimate && !spaceChanged && !panel.desktopArrivalPending && !fullscreen && !leavingFullscreen &&
            (discoveryUpdate || panel.hasArtworkReplacement(since: previousAppearance))
        (panel.buttons + [panel.shelfButton]
            + (runningAppsEnabled ? [panel.runningAppsButton] : [])
            + (stickiesEnabled ? [panel.stickiesButton] : [])
            + (clipboard.options.button ? [panel.clipboardButton] : [])).forEach {
            $0.applyStyle(style, animatedWidth: animateWidth && !fadeContent)
        }
        previous.filter { old in !panel.buttons.contains { $0 === old } }.forEach { $0.removeFromSuperview() }
        if !preparing, reorderDisplayID == panel.displayID {
            if let source = panel.buttons.first(where: { $0.validDraggedItem != nil }) {
                if previous.count != panel.buttons.count || panel.buttons.contains(where: {
                    previousPositions[$0.accessibilityIdentifier()]?.target != $0.frame
                }) {
                    let point = panel.background.convert(panel.mouseLocationOutsideOfEventStream,from:nil)
                    _ = reorder(source,on:panel,at:point.x,commit:false)
                }
            } else {
                _ = panel.background.endReorderPreview()
            }
        }
        if !nativeFullscreen { panel.desktopPresentationSpace = nextSpace }
        // Custom fullscreen lives in an ordinary desktop. Its own panel can be
        // revealed there without borrowing the native overlay's all-Spaces flags.
        panel.configureFullscreenAccess(fullscreen && nativeFullscreen)
        if fadeContent { panel.animateContentUpdate(from: previousAppearance) }
        if !preparing && !fullscreen && !leavingFullscreen &&
            panel.renderedSpace != nil && !panel.isVisible && !panel.desktopArrivalPending && panel.targetPresented {
            // A rejected membership/destination check may have ordered out a
            // retained bar. Its next attempt still needs the drawing barrier.
            panel.prepareDesktopChange()
        }
        // The ordered drawing transaction owns destination preparation.
        // Keep the window transparent through that barrier; a second hidden
        // drawing pass here adds a WindowServer wait without releasing it.
        if preparing {
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.contentView?.displayIfNeeded()
            CATransaction.flush()
            return
        }
        if leavingFullscreen { panel.setPresented(false,animated: false) }
        panel.setPresented(true,animated: !panel.desktopArrivalPending)
        if let frames = reorderFrom { panel.animateReorder(from: frames) }
        else if animateWidth && !fadeContent { panel.animateLayoutTransition(from: previousPositions) }
        panel.background.reconcilePointerLight()
    }
    func shouldHideBar(on display: UInt32) -> Bool {
        if !settings.taskbarEnabled { return true }
        if shelf.occupied && shelf.displayID == display { return false }
        if clipboard.displayID == display { return false }
        if stickies.isVisible && stickies.displayID == display { return false }
        if runningApps.isVisible && runningApps.displayID == display { return false }
        if slotBadgeDisplayID == display && !fullscreenHiddenDisplays.contains(display) { return false }
        return (settings.autoHideTaskbar || fullscreenHiddenDisplays.contains(display)) && fullscreenReveal[display]?.revealed != true
    }
    func pointerDidMove(event: NSEvent.EventType? = nil) {
        if windowSwitcher.active { windowSwitcher.pointer(event); return }
        if !settings.taskbarEnabled {
            if settings.appPanelEnabled && shelf.occupied {
                if trackingMenu {
                    shelf.suspendPointerLight()
                } else {
                    shelf.updatePointerLight(at: NSEvent.mouseLocation)
                }
            }
            return
        }
        if let event, [.leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp].contains(event) {
            recordActivity()
            scheduleBadgeTimerIfNeeded()
        }
        let point = NSEvent.mouseLocation
        // A background close can miss AX destruction without changing focus.
        // Probe only windows under the release, once the app has handled it.
        if event == .leftMouseUp {
            let location = CGPoint(x: point.x, y: DisplayState.primaryHeight - point.y)
            let space = displays.first { $0.geometry.frame.contains(location) }.flatMap { activeSpace(for: $0) }
            let hits = windows.filter { window in
                guard !window.minimized, !window.appHidden, window.frame.contains(location) else { return false }
                guard let space, !window.spaces.isEmpty else { return true }
                return window.spaces.contains(space)
            }.map(\.identity)
            if !hits.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                    guard let self, !self.inventoryStopped, !self.systemAsleep, self.settings.taskbarEnabled else { return }
                    self.service.checkValidity(hits)
                }
            }
        }
        if runningApps.isVisible {
            let overRunningAppsButton = settings.runningAppsEnabled && panels.values.contains { panel in
                panel.isVisible && panel.targetPresented && !panel.isSliding && !panel.desktopArrivalPending &&
                    !panel.runningAppsButton.isHidden && screenRect(panel.runningAppsButton).contains(point)
            }
            runningApps.pointerEvent(event, at: point, overButton: overRunningAppsButton,
                                     trackingMenu: trackingMenu, hideDelay: settings.previewHideDelay / 1000)
        }
        if clipboard.visible && !trackingMenu { clipboard.pointer(point,event:event) }
        if stickies.isVisible {
            let overStickiesButton = settings.stickiesEnabled && panels.values.contains { panel in
                panel.isVisible && panel.targetPresented && !panel.isSliding && !panel.desktopArrivalPending &&
                    !panel.stickiesButton.isHidden && screenRect(panel.stickiesButton).contains(point)
            }
            stickies.pointerEvent(event, at: point, overButton: overStickiesButton,
                                  trackingMenu: trackingMenu, hideDelay: settings.previewHideDelay / 1000)
        }
        preview.pointerEvent(event,at:point)
        fileDragProbe.observe(event:event,pressed:NSEvent.pressedMouseButtons != 0,internalDrag:reorderDisplayID != nil)
        updatePreviewHoverSuppression(at: point)
        updateUtilityHoverSuppression(at: point)
        if workArea.pointerChanged(down: NSEvent.pressedMouseButtons != 0,
                                   dragged: event == .leftMouseDragged || event == .rightMouseDragged) {
            scheduleRefresh()
        }
        if !fullscreenHiddenDisplays.isEmpty || settings.autoHideTaskbar { updateFullscreenReveal() }
        preview.updateMousePassthrough(at: point)
        stickies.updateMousePassthrough(at: point)
        runningApps.updateMousePassthrough(at: point)
        preview.reconcileFullSizeHover()
        updateMousePassthrough()
        reconcilePreviewHover()
        schedulePreviewDismiss()
        updateTaskbarPointerLight(at: point)
        if shelf.occupied {
            if trackingMenu { shelf.suspendPointerLight() }
            else { shelf.updatePointerLight(at: point) }
        }
    }
    private func updateStickiesButtonSelection() {
        for (displayID, bar) in panels where !bar.stickiesButton.isHidden {
            let selected = settings.stickiesEnabled && stickies.isLockedOpen && stickies.displayID == displayID
            if bar.stickiesButton.selected != selected {
                bar.stickiesButton.selected = selected
                bar.stickiesButton.applyStyle(settings.barStyle)
            }
        }
    }
    private func updateRunningAppsButtonSelection() {
        for (displayID, bar) in panels where !bar.runningAppsButton.isHidden {
            let selected = settings.runningAppsEnabled && runningApps.isLockedOpen && runningApps.displayID == displayID
            if bar.runningAppsButton.selected != selected {
                bar.runningAppsButton.selected = selected
                bar.runningAppsButton.applyStyle(settings.barStyle)
            }
        }
    }
    private func updateTaskbarPointerLight(at screenPoint: NSPoint) {
        for panel in panels.values {
            if panel.isVisible && panel.frame.contains(screenPoint) {
                panel.background.updatePointerLight(at: panel.convertPoint(fromScreen: screenPoint))
            } else {
                panel.background.suspendPointerLight()
            }
        }
    }
    func updateFullscreenReveal(renderChanges: Bool = true) {
        if !settings.taskbarEnabled {
            fullscreenReveal.removeAll()
            fullscreenPointerTimer?.invalidate(); fullscreenPointerTimer = nil
            return
        }
        let hidden = settings.autoHideTaskbar ? Set(displays.map { $0.geometry.id }) : fullscreenHiddenDisplays
        let point = NSEvent.mouseLocation, now = ProcessInfo.processInfo.systemUptime
        var changed = false
        var nextDeadline = preview.isWithinPostActionGrace && preview.panel?.isVisible == true && !hidden.isEmpty
            ? preview.postActionGraceUntil : TimeInterval.infinity
        for display in displays {
            let id = display.geometry.id, frame = display.screen.frame
            let atEdge = point.x >= frame.minX && point.x < frame.maxX && point.y >= frame.minY && point.y <= frame.minY+2
            let barFrame = NSRect(x: frame.minX,y: frame.minY,width: frame.width,height: settings.barStyle.metrics.barHeight)
            let overOrb = settings.vistaAero && panels[id].map { $0.targetPresented && $0.containsLauncher(at:point) } == true
            var state = fullscreenReveal[id] ?? FullscreenReveal()
            let previous = state.revealed
            let interacting = (shelf.occupied && shelf.displayID == id) ||
                clipboard.displayID == id ||
                (stickies.isVisible && stickies.displayID == id) ||
                (runningApps.isVisible && runningApps.displayID == id) ||
                barFrame.contains(point) || overOrb || preview.containsInteraction(at: point,on: id) ||
                stickies.containsInteraction(at: point, on: id) ||
                runningApps.containsInteraction(at: point, on: id) ||
                (state.revealed && (trackingMenu || NSEvent.pressedMouseButtons != 0))
            state.update(autoHide: hidden.contains(id),atEdge: atEdge,interacting: interacting,
                         keepVisibleOnActivation: settings.autoHideTaskbar && !fullscreenHiddenDisplays.contains(id),
                         now: now,delay: settings.fullscreenRevealDelay)
            fullscreenReveal[id] = state
            changed = changed || previous != state.revealed
            if let deadline = state.nextDeadline { nextDeadline = min(nextDeadline, deadline) }
        }
        if !nextDeadline.isFinite || systemAsleep {
            fullscreenPointerTimer?.invalidate(); fullscreenPointerTimer = nil
        } else if let timer = fullscreenPointerTimer {
            timer.fireDate = Date(timeIntervalSinceNow: nextDeadline - now)
        } else {
            let timer = Timer(timeInterval: nextDeadline - now, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.fullscreenPointerTimer = nil
                    self?.updateFullscreenReveal()
                }
            }
            fullscreenPointerTimer = timer; RunLoop.main.add(timer,forMode: .common)
        }
        if changed && renderChanges {
            render(); writeStatus()
            scheduleBadgeTimerIfNeeded()
        }
    }
    func updateMousePassthrough() {
        // Transparent gaps and shadow margins must not block the desktop underneath.
        // Keep an in-progress press intact until mouse-up.
        if let reorderDisplayID {
            // Internal drags need the gaps and empty trailing bar area as drop
            // targets too. Window ownership never changes by reordering.
            for panel in panels.values {
                panel.ignoresMouseEvents = pendingSpaceTransitions[panel.displayID] == .unknown || panel.desktopArrivalPending || panel.displayID != reorderDisplayID || !panel.targetPresented || panel.isSliding
            }
            return
        }
        let pressed = NSEvent.pressedMouseButtons != 0
        var hasHighlighted = false
        for panel in panels.values {
            for button in panel.buttons {
                if !pressed { if button.fileDragActive { button.endFileDrag() } }
                else if button.isHighlighted { hasHighlighted = true }
            }
            if !pressed {
                if panel.shelfButton.fileDragActive { panel.shelfButton.endFileDrag() }
                if panel.runningAppsButton.fileDragActive { panel.runningAppsButton.endFileDrag() }
                if panel.stickiesButton.fileDragActive { panel.stickiesButton.endFileDrag() }
            } else if panel.shelfButton.isHighlighted || panel.runningAppsButton.isHighlighted || panel.stickiesButton.isHighlighted {
                hasHighlighted = true
            }
        }
        if pressed {
            guard !hasHighlighted, fileDragProbe.containsFiles else { return }
        }
        let point = NSEvent.mouseLocation
        syncGlobalMotion(at: point)
        for panel in panels.values {
            let ignores = pendingSpaceTransitions[panel.displayID] == .unknown || panel.desktopArrivalPending || !panel.targetPresented || panel.isSliding ||
                panel.passesThrough(at:point)
            if panel.ignoresMouseEvents != ignores { panel.ignoresMouseEvents = ignores }
        }
    }
    func screenRect(_ view: NSView) -> NSRect { view.window?.convertToScreen(view.convert(view.bounds,to: nil)) ?? .zero }
    func syncPreviewCacheActivity() {
        syncMouseMonitors()
        if !preview.isPreparing && preview.panel == nil {
            previewAnchorButton = nil
        }
        snapshots.setPreviewActive(
            windowSwitcher.active || previewHoverButton != nil || preview.isPreparing || preview.panel != nil ||
            preview.fullSize.isPreparing || preview.fullSize.panel != nil
        )
    }
    func cancelPreviewHover() {
        previewHoverButton = nil; previewHoverWindows = []
        hover?.cancel(); hover = nil
        previewWarmup?.cancel(); previewWarmup = nil
        preview.cancelPreparation()
        previewHoverRevision &+= 1
        syncPreviewCacheActivity()
    }
    func suppressPreviewUntilPointerLeaves(button: TaskButton,displayID: UInt32,animated: Bool = true) {
        cancelPreviewHover()
        suppressedPreviewCapsule = (displayID,button.accessibilityIdentifier())
        preview.hide(animated:animated)
    }
    func updatePreviewHoverSuppression(at point: NSPoint) {
        guard let suppressed = suppressedPreviewCapsule else { return }
        guard let button = panels[suppressed.displayID]?.buttons.first(where: {
            $0.accessibilityIdentifier() == suppressed.key
        }), button.window != nil, screenRect(button).contains(point) else {
            suppressedPreviewCapsule = nil
            return
        }
    }
    func isPreviewHoverSuppressed(button: TaskButton,displayID: UInt32,at point: NSPoint) -> Bool {
        updatePreviewHoverSuppression(at: point)
        updateUtilityHoverSuppression(at: point)
        return suppressedPreviewCapsule?.displayID == displayID &&
            suppressedPreviewCapsule?.key == button.accessibilityIdentifier()
    }
    func leaveHoverPreview(button: TaskButton) {
        let point = NSEvent.mouseLocation
        // AppKit can deliver A's exit after B's enter, or rebuild tracking areas
        // under a stationary pointer. Neither should cancel B's first frame.
        if previewHoverButton === button &&
            !screenRect(button).contains(point) &&
            !preview.containsPreparingBridgePoint(point) {
            cancelPreviewHover()
        }
        updatePreviewHoverSuppression(at:point)
        schedulePreviewDismiss()
    }
    private func suppressUtilityHoverUntilPointerLeaves(_ kind: HoverPopoverKind, displayID: UInt32) {
        suppressedUtilityHover = (displayID, kind)
    }
    private func updateUtilityHoverSuppression(at point: NSPoint) {
        guard let suppressed = suppressedUtilityHover else { return }
        guard let panel = panels[suppressed.displayID] else {
            suppressedUtilityHover = nil
            return
        }
        let button = (suppressed.kind == .runningApps) ? panel.runningAppsButton : panel.stickiesButton
        if button.isHidden || button.window == nil || !screenRect(button).contains(point) {
            suppressedUtilityHover = nil
        }
    }
    private func isUtilityHoverSuppressed(_ kind: HoverPopoverKind, displayID: UInt32, at point: NSPoint) -> Bool {
        updateUtilityHoverSuppression(at: point)
        return suppressedUtilityHover?.displayID == displayID && suppressedUtilityHover?.kind == kind
    }

    private enum HoverPopoverKind {
        case clipboard
        case runningApps
        case stickies
        case preview
    }

    private func activeHoverPopoverPose(
        on displayID: UInt32,
        excluding: HoverPopoverKind
    ) -> (pose: HoverPopoverPose, dismiss: () -> Void)? {
        if excluding != .clipboard, !clipboard.locked, clipboard.displayID == displayID,
           let pose = clipboard.visiblePlatePose {
            return (pose, { [weak self] in self?.clipboard.hide(animated: false) })
        }
        if excluding != .runningApps,
           runningApps.mode == .hover,
           let pose = runningApps.visiblePlatePose(on: displayID) {
            return (pose, { [weak self] in self?.runningApps.dismissForHandoff() })
        }
        if excluding != .stickies,
           stickies.mode == .hover,
           let pose = stickies.visiblePlatePose(on: displayID) {
            return (pose, { [weak self] in self?.stickies.dismissForHandoff() })
        }
        if excluding != .preview,
           preview.panel?.isVisible == true,
           let pose = preview.visiblePlatePose(on: displayID) {
            return (pose, { [weak self] in
                self?.cancelPreviewHover()
                self?.preview.dismissForHandoff()
            })
        }
        return nil
    }

    private func dismissAllHoverPopovers() {
        if previewHoverButton != nil || hover != nil || previewWarmup != nil || preview.isPreparing || preview.panel != nil {
            cancelPreviewHover()
            preview.hide()
        }
        previewDismissTimer?.invalidate(); previewDismissTimer = nil; previewOutsideSince = nil
        if !clipboard.locked { clipboard.hide() }
        if stickies.mode == .hover { stickies.hide() }
        if runningApps.mode == .hover { runningApps.hide() }
    }

    @discardableResult func dismissPreviewOverAppPanel(at point: NSPoint) -> Bool {
        // The launcher and click-only utility buttons are explicit destinations, not
        // part of the corridor that lets the pointer travel from a capsule into its preview.
        let overNonHoverDestination = panels.values.contains { panel in
            panel.isVisible && panel.targetPresented && !panel.isSliding && !panel.desktopArrivalPending &&
                (panel.containsLauncher(at: point) ||
                 (!panel.runningAppsButton.isHidden && settings.runningAppsOpenTrigger == .click && screenRect(panel.runningAppsButton).contains(point)) ||
                 (!panel.stickiesButton.isHidden && settings.stickiesOpenTrigger == .click && screenRect(panel.stickiesButton).contains(point)))
        }
        guard overNonHoverDestination else { return false }
        dismissAllHoverPopovers()
        return true
    }
    func reconcilePreviewHover() {
        let point = NSEvent.mouseLocation
        guard !shelf.occupied, !clipboard.locked, !stickies.isLockedOpen, !runningApps.isLockedOpen,
              !trackingMenu, reorderDisplayID == nil,
              NSEvent.pressedMouseButtons == 0 else { return }
        guard let panel = panels.values.first(where: {
            $0.isVisible && $0.targetPresented && !$0.isSliding && !$0.desktopArrivalPending &&
                $0.frame.insetBy(dx: -4, dy: -4).contains(point)
        }) else {
            if previewHoverButton != nil && !preview.containsPreparingBridgePoint(point) { cancelPreviewHover() }
            return
        }
        if settings.runningAppsEnabled, !panel.runningAppsButton.isHidden,
           screenRect(panel.runningAppsButton).contains(point) {
            if settings.runningAppsOpenTrigger == .hover {
                if !runningApps.isVisible,
                   !isUtilityHoverSuppressed(.runningApps, displayID: panel.displayID, at: point) {
                    panel.runningAppsButton.enter?()
                }
            } else {
                dismissAllHoverPopovers()
            }
            return
        }
        if settings.stickiesEnabled, !panel.stickiesButton.isHidden,
           screenRect(panel.stickiesButton).contains(point) {
            if settings.stickiesOpenTrigger == .hover {
                if !stickies.isVisible,
                   !isUtilityHoverSuppressed(.stickies, displayID: panel.displayID, at: point) {
                    panel.stickiesButton.enter?()
                }
            } else {
                dismissAllHoverPopovers()
            }
            return
        }
        if dismissPreviewOverAppPanel(at: point) { return }
        guard settings.previews else { return }
        // When transparent preview padding changes mouse passthrough, an enter
        // may be missed. The existing mouse monitor can recover the actual target.
        let button = panel.buttons.first { !$0.isHidden && screenRect($0).contains(point) }
        if let button {
            if previewHoverButton !== button { button.enter?() }
        } else if previewHoverButton != nil && !preview.containsPreparingBridgePoint(point) { cancelPreviewHover() }
    }
    func scheduleHoverPreview(_ windows: [TrackedWindow],button: TaskButton,display: DisplayState) {
        let point = NSEvent.mouseLocation
        guard !windowSwitcher.active, !shelf.occupied, !clipboard.locked, !stickies.isLockedOpen, !runningApps.isLockedOpen,
              !trackingMenu, settings.previews, NSEvent.pressedMouseButtons == 0,
              screenRect(button).contains(point),
              !isPreviewHoverSuppressed(button: button,displayID: display.geometry.id,at: point) else { return }
        let identities = windows.map(\.identity)
        guard previewHoverButton !== button || hoverDisplayID != display.geometry.id || previewHoverWindows != identities else { return }
        let permitted = snapshots.permitted
        let hasHandoffSource = activeHoverPopoverPose(on: display.geometry.id, excluding: .preview) != nil
        if !hasHandoffSource || (!permitted && windows.count == 1) {
            if !clipboard.locked { clipboard.hide() }
            if stickies.mode == .hover { stickies.hide() }
            if runningApps.mode == .hover { runningApps.hide() }
        }
        cancelPreviewHover()
        previewHoverButton = button; previewHoverWindows = identities; hoverDisplayID = display.geometry.id
        if !permitted && windows.count == 1 { preview.hide(); return }
        snapshots.beginPreviewSession()
        syncPreviewCacheActivity()
        let revision = previewHoverRevision
        let snapshotService = snapshots, height = settings.previewHeight
        if permitted {
            previewWarmup = Task {
                await PreviewController.prefetch(windows,screen:display.screen,snapshots:snapshotService,height:height)
            }
        }
        let work = DispatchWorkItem { [weak self,weak button] in
            guard let self else { return }
            let point = NSEvent.mouseLocation
            guard let button, self.previewHoverRevision == revision, !self.trackingMenu,
                  !self.shelf.occupied, !self.clipboard.locked, !self.stickies.isLockedOpen, !self.runningApps.isLockedOpen,
                  NSEvent.pressedMouseButtons == 0, button.window?.isVisible == true,
                  self.settings.previews, self.screenRect(button).contains(point),
                  !self.isPreviewHoverSuppressed(button: button,displayID: display.geometry.id,at: point) else {
                if self.previewHoverRevision == revision { self.cancelPreviewHover() }
                return
            }
            self.showPreview(windows,button: button,display: display,fromHover: true)
        }
        hover = work
        let delay = (preview.panel != nil || hasHandoffSource) ? 0 : settings.previewShowDelay / 1000
        if delay == 0 {
            DispatchQueue.main.async(execute: work)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now()+delay,execute: work)
        }
    }
    func showPreview(_ windows: [TrackedWindow], button: TaskButton, display: DisplayState,fromHover: Bool = false) {
        if !fromHover {
            // An explicit group/overflow click always opens its preview.
            cancelPreviewHover()
            suppressedPreviewCapsule = nil
        }

        guard !shelf.occupied, !clipboard.locked, !stickies.isLockedOpen, !runningApps.isLockedOpen,
              !shouldHideBar(on: display.geometry.id) else { return }
        if !fromHover {
            if stickies.isVisible { stickies.hide(animated: false) }
            if runningApps.isVisible { runningApps.hide(animated: false) }
        }
        let displayID = display.geometry.id
        let consumeHandoff: (() -> HoverPopoverPose?)? = fromHover ? { [weak self] in
            guard let self else { return nil }
            if let handoff = self.activeHoverPopoverPose(on: displayID, excluding: .preview) {
                handoff.dismiss()
                return handoff.pose
            }
            if self.stickies.mode == .hover { self.stickies.hide(animated: false) }
            if self.runningApps.mode == .hover { self.runningApps.hide(animated: false) }
            return nil
        } : nil
        let hoverRevision = previewHoverRevision
        preview.fullSizeHover = { [weak self] card,target,entered in
            guard let self else { return }
            if !entered { self.preview.fullSize.leave(target.identity); return }
            let current = self.windows.first(where:{ $0.identity == target.identity }) ?? target
            if current.focused && !current.minimized && !current.appHidden {
                if !self.preview.fullSize.selectionHeld { self.preview.fullSize.cancel() }
                return
            }
            if self.preview.fullSize.identity == target.identity { return }
            self.preview.fullSize.schedule(target,snapshots:self.snapshots,quality:self.settings.previewFullQuality,
                                           delay:self.settings.previewFullDelay/1000,
                                           backdrop:self.settings.previewFullBackdrop,
                                           hovered:{ [weak self,weak card] in
                guard let self, let card else { return false }
                guard !self.shelf.occupied && !self.trackingMenu && self.preview.cards.contains(where:{ $0 === card }) &&
                    NSEvent.pressedMouseButtons == 0, card.pointerInside,
                    let current = self.windows.first(where:{ $0.identity == target.identity }),
                    !(current.focused && !current.minimized && !current.appHidden) else { return false }
                return true
            },resolve:{ [weak self] in
                guard let self, var current = self.windows.first(where:{ $0.identity == target.identity }),
                      !(current.focused && !current.minimized && !current.appHidden) else { return nil }
                guard let frame = await withCheckedContinuation({ continuation in
                    self.service.frame(target.identity) { continuation.resume(returning:$0) }
                }) else { return nil }
                current.frame = frame
                return current
            })
        }
        preview.middleClick = { [weak self] w in
            guard let self, self.settings.middleClickClosesWindow else { return false }
            self.cancelPreviewHover()
            Task { await self.performPreviewAction(.closeWindow,on: w) }
            return true
        }
        preview.contextMenu = { [weak self] w in
            guard let self else { return AppMenu() }
            return self.contextMenu(w, pinned: self.settings.pinnedTaskbarApps.contains(w.bundleID)) { [weak self] action in
                guard let self else { return }
                if !self.preview.triggerAction(action, for: w.identity) {
                    Task { await self.performPreviewAction(action, on: w) }
                }
            }
        }
        preview.show(windows: windows,anchor: screenRect(button),screen: display.screen,snapshots: snapshots,style: settings.style,previewHeight: settings.previewHeight,
                     sessionAlreadyStarted:fromHover, appIcons:appIcons,
                     consumeHandoff: consumeHandoff,
                     isStillValid: { [weak self,weak button] in
                         guard let self, let button, button.window?.isVisible == true,
                               !self.shelf.occupied, !self.clipboard.locked, !self.stickies.isLockedOpen, !self.runningApps.isLockedOpen,
                               !self.shouldHideBar(on:display.geometry.id),
                               windows.allSatisfy({ candidate in self.windows.contains { $0.identity == candidate.identity } }) else { return false }
                         let point=NSEvent.mouseLocation
                         let overCurrentPreview=self.preview.panel?.isVisible == true &&
                             self.preview.cards.map(\.identity) == windows.map(\.identity) &&
                             self.preview.containsHoverPoint(point)
                         let overButtonOrBridge = self.previewHoverRevision == hoverRevision &&
                             (self.screenRect(button).contains(point) || self.preview.containsPreparingBridgePoint(point))
                         return !fromHover || (!self.trackingMenu && self.settings.previews && NSEvent.pressedMouseButtons == 0 &&
                             (overButtonOrBridge || overCurrentPreview))
                     },
                     canCreateWindow: { [weak self] w in
                         guard let self else { return false }
                         return await self.service.canCreateWindow(w.identity)
                     },
                     choose: { [weak self] w in self?.activateFromPreview(w) },
                     perform: { [weak self] w,action in
                         self?.cancelPreviewHover()
                         Task { await self?.performPreviewAction(action,on: w) }
                     })
        if preview.isPreparing || preview.cards.map(\.identity) == windows.map(\.identity) {
            previewAnchorButton = button
        }
        syncPreviewCacheActivity()
        schedulePreviewDismiss()
    }
    func performPreviewAction(_ action: PreviewAction, on window: TrackedWindow) async {
        if action == .quitApp {
            preview.handleExternalQuit(for: window)
        }
        let revision = beginCapsuleAction().revision
        let feedback = action == .minimizeWindow ? presentFocusFeedback(.minimized(window.identity)) : nil
        let ok: Bool
        switch action {
        case .quitApp:
            if RunningAppsGrouping.isFinderBundleID(window.bundleID) {
                ok = await service.closeAllFinderWindows(window.identity)
                break
            }
            let valid = await withCheckedContinuation { c in service.validateProcess(window.identity) { c.resume(returning: $0) } }
            guard valid, capsuleActionRevision == revision,
                  let app = NSRunningApplication(processIdentifier: window.identity.pid), !app.isTerminated else {
                return
            }
            app.unhide(); app.activate(options: [])
            ok = runningAppsMonitor.quitRunningApplication(
                app,
                force: false,
                stopBackgroundAfterExit: settings.taskbarEnabled && settings.stopBackgroundOnQuit
            ) // Cooperative quit preserves the app's save/cancel dialogs.
        case .closeWindow: ok = await self.action(window.identity,"close")
        case .minimizeWindow: ok = await self.action(window.identity,"minimize",feedbackRevision: feedback)
        case .newWindow:
            ok = await withCheckedContinuation { c in service.createWindow(window.identity) { c.resume(returning: $0) } }
        }
        if !ok {
            switch action {
            case .closeWindow: preview.clearPendingClose(for: window.identity)
            case .minimizeWindow: preview.revertOptimisticMinimize(for: window.identity)
            case .quitApp: preview.clearPendingQuit(for: window.identity.pid)
            case .newWindow: break
            }
            notice = L10n.tr("The app could not perform this preview action.")
        }
        let eventKind: InventoryEvent.Kind
        switch action {
        case .closeWindow: eventKind = .destroyed
        case .newWindow: eventKind = .created
        case .minimizeWindow, .quitApp: eventKind = .state
        }
        scheduleRefresh(.init(eventKind, pid: window.identity.pid))
    }
    func forceQuitWindowApp(_ window: TrackedWindow) {
        _ = beginCapsuleAction()
        guard let app = NSRunningApplication(processIdentifier: window.identity.pid),
              ProcessLaunch.matches(window.identity, app: app) else {
            return
        }
        preview.handleExternalQuit(for: window)
        if !runningAppsMonitor.quitRunningApplication(
            app,
            force: true,
            stopBackgroundAfterExit: settings.stopBackgroundOnQuit
        ) {
            preview.clearPendingQuit(for: window.identity.pid)
            notice = L10n.tr("The app could not quit.")
        }
        scheduleRefresh(.init(.state, pid: window.identity.pid))
    }
    private func previewInteractionChanged() {
        schedulePreviewDismiss()
        if settings.autoHideTaskbar || !fullscreenHiddenDisplays.isEmpty { updateFullscreenReveal() }
    }
    func schedulePreviewDismiss() {
        guard preview.panel != nil || preview.isPreparing || previewOutsideSince != nil else { return }
        let point = NSEvent.mouseLocation
        guard !trackingMenu, preview.panel != nil || preview.isPreparing,
              !preview.containsHoverPoint(point),
              !panels.values.contains(where: { $0.isVisible && $0.containsBar(at: point) }) else {
            previewDismissTimer?.invalidate(); previewDismissTimer = nil; previewOutsideSince = nil
            return
        }
        guard previewDismissTimer == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let left = previewOutsideSince ?? now
        let deadline = max(left + settings.previewHideDelay / 1000, preview.postActionGraceUntil)
        // Recheck the live plate and action grace at the deadline, including after reflow.
        if previewOutsideSince != nil && now >= deadline {
            previewOutsideSince = nil
            preview.hide()
            return
        }
        previewOutsideSince = left
        let timer = Timer(timeInterval: max(0, deadline - now), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.previewDismissTimer = nil
                self?.schedulePreviewDismiss()
            }
        }
        previewDismissTimer = timer
        RunLoop.main.add(timer,forMode: .common)
    }
    func selectedForFeedback(_ members: [TrackedWindow]) -> Bool {
        switch focusFeedback {
        case .focused(let id): return members.contains { $0.identity == id }
        case .minimized(let id): return members.contains { $0.identity != id && $0.focused && !$0.minimized && !$0.appHidden }
        case nil: return members.contains { $0.focused && !$0.minimized && !$0.appHidden }
        }
    }
    @discardableResult
    func presentFocusFeedback(_ feedback: FocusFeedback?) -> Int {
        focusFeedbackProbe?.cancel(); focusFeedbackProbe = nil
        focusFeedback = feedback
        focusFeedbackStarted = ProcessInfo.processInfo.systemUptime
        focusFeedbackMatchingSince = nil
        focusFeedbackMatches = 0
        focusFeedbackRevision &+= 1
        let revision = focusFeedbackRevision
        for panel in panels.values {
            for button in panel.buttons {
                guard let item = button.reorderItem else { continue }
                let members = item.windows.compactMap { token in windows.first { $0.token == token } }
                button.setWindowStateFeedback(selected: selectedForFeedback(members))
            }
        }
        if feedback != nil {
            RefreshDiagnostics.shared.record("feedback.requested")
            scheduleFocusFeedbackProbe(revision: revision)
            DispatchQueue.main.asyncAfter(deadline: .now()+1.5) { [weak self] in
                self?.expireFocusFeedback(revision: revision)
            }
        }
        return revision
    }
    private func scheduleFocusFeedbackProbe(revision: Int) {
        guard focusFeedbackProbe == nil else { return }
        let probe = DispatchWorkItem { [weak self] in
            guard let self, self.focusFeedbackRevision == revision, let feedback = self.focusFeedback else { return }
            self.focusFeedbackProbe = nil
            let pid: Int32
            switch feedback {
            case .focused(let id), .minimized(let id): pid = id.pid
            }
            self.scheduleRefresh(.init(.state, pid: pid))
        }
        focusFeedbackProbe = probe
        DispatchQueue.main.asyncAfter(deadline: .now()+0.12,execute: probe)
    }
    func expireFocusFeedback(revision: Int) {
        guard focusFeedbackRevision == revision else { return }
        let pid: Int32?
        switch focusFeedback {
        case .focused(let id), .minimized(let id): pid = id.pid
        case nil: pid = nil
        }
        RefreshDiagnostics.shared.record("feedback.expired")
        presentFocusFeedback(nil)
        if let pid {
            scheduleRefresh(.init(.state, pid: pid))
        } else {
            scheduleRefresh()
        }
    }
    func completeFocusFeedback(revision: Int, succeeded: Bool) {
        guard !succeeded, focusFeedbackRevision == revision else { return }
        // AXRaise can fail while deminiaturization is still completing. A command
        // result is not an observed window state; recheck before rolling back.
        focusFeedbackMatchingSince = nil
        focusFeedbackMatches = 0
        RefreshDiagnostics.shared.record("feedback.command-needs-recheck")
        scheduleFocusFeedbackProbe(revision: revision)
    }
    func activateFromCapsule(_ window: TrackedWindow) {
        guard let current = windows.first(where: { $0.identity == window.identity }) else { return }
        let (revision, permit) = beginCapsuleAction()
        let id = current.identity
        // Rapid toggles follow the latest requested state while AX is catching up.
        if focusFeedback == .minimized(id) { activate(current); return }
        if focusFeedback == .focused(id) { minimizeFromCapsule(id,revision:revision); return }
        guard !current.minimized, !current.appHidden,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == id.pid else {
            activate(current); return
        }
        let feedback = presentFocusFeedback(current.focused ? .minimized(id) : .focused(id))
        service.minimizeIfFocused(id, permit: permit) { [weak self] outcome in
            guard let self, self.capsuleActionRevision == revision else { return }
            switch outcome {
            case .cancelled:
                return
            case .notFocused:
                self.activate(current)
            case .minimized:
                if self.focusFeedback != .minimized(id) {
                    self.presentFocusFeedback(.minimized(id))
                }
                self.scheduleRefresh(.init(.state, pid: id.pid))
            case .failed:
                self.completeFocusFeedback(revision: feedback, succeeded: false)
                self.scheduleRefresh(.init(.state, pid: id.pid))
            }
        }
    }
    private func minimizeFromCapsule(_ id: WindowIdentity, revision: Int) {
        let feedback = presentFocusFeedback(.minimized(id))
        Task {
            guard capsuleActionRevision == revision else { return }
            _ = await action(id,"minimize",feedbackRevision:feedback)
            scheduleRefresh(.init(.state, pid: id.pid))
        }
    }
    func activateFromPreview(_ window: TrackedWindow) {
        guard let current = windows.first(where:{ $0.identity == window.identity }) else {
            preview.fullSize.cancel(animated:false); return
        }
        let id = current.identity
        if current.minimized {
            // Yield the stage immediately so macOS's native unminimize animation does not clash with a static full-size preview.
            preview.fullSize.cancel(animated:settings.previewSmoothTransition,fadeDuration:0.08,backdropFadeDuration:0.08)
            activate(current)
            return
        }
        let token = preview.fullSize.beginActivation(id,smoothTransition:settings.previewSmoothTransition) { [weak self] in
            guard let self, !self.inventoryStopped,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == id.pid else { return false }
            let focused = await withCheckedContinuation { c in self.service.isFocused(id) { c.resume(returning:$0) } }
            guard focused, NSWorkspace.shared.frontmostApplication?.processIdentifier == id.pid else { return false }
            let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow,id.windowID) as? [[String:Any]] ?? []
            return rows.contains {
                ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id.windowID &&
                ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == id.pid &&
                ($0[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue == true
            }
        }
        activate(current,previewHandoff:token)
    }
    func activate(_ window: TrackedWindow, previewHandoff: UUID? = nil) {
        let revision = beginCapsuleAction().revision
        let feedback = presentFocusFeedback(.focused(window.identity))
        Task {
            guard capsuleActionRevision == revision else { return }
            let ok = await action(window.identity,"focus",feedbackRevision:feedback)
            if !ok, let previewHandoff { preview.fullSize.activationFailed(previewHandoff) }
            scheduleRefresh(.init(.state, pid: window.identity.pid))
        }
    }
    func action(_ id: WindowIdentity, _ name: String, feedbackRevision: Int? = nil) async -> Bool {
        let ok = await withCheckedContinuation { c in service.action(id,name) { c.resume(returning: $0) } }
        if let feedbackRevision { completeFocusFeedback(revision: feedbackRevision,succeeded: ok) }
        return ok
    }
    func flushStickiesForTermination() async -> String? {
        await stickies.flushForTermination()
    }
    func flushPendingStateWrites() async {
        // Persist the latest order after any older queued snapshots before exiting.
        orderWriter.submit(windowOrder)
        await orderWriter.flush()
        await clipboard.pendingWrite?.value
        await stickies.flush()
        await rectangle.stopAndDrain(self)
        RefreshDiagnostics.shared.flush(wait: true)
    }
    func writeStatus() {
        let shouldFlushTrace = RefreshDiagnostics.shared.hasTraceOutput
        guard writeStatusFile || shouldFlushTrace else { return }
        if motionWork.deferIfNeeded(.status,{ [weak self] in self?.writeStatus() }) { return }
        if shouldFlushTrace { RefreshDiagnostics.shared.flush() }
        guard writeStatusFile else { return }
        let json: [String: Any] = ["accessibility": WindowControlPermission.granted,"screenRecording": snapshots.permitted,"previewStageManagerProtection":settings.previewStageManagerProtection,"previewStageManagerProtectionActive":snapshots.protectionActive,
            "protectedPreviewCount":snapshots.protectedPreviewCount,"protectedPreviewBytes":snapshots.protectedPreviewBytes,"pid": getpid(),
            "loginStartupEnabled":loginLaunch.enabled,"loginStartupState":loginLaunch.state.rawValue,
            "loginStartupStatus":loginLaunch.status,"launchedAtLogin":launchedAtLogin,
            "appPanelShortcutEnabled":settings.appPanelEnabled && settings.shortcutSettings.appPanelMode != .off,"appPanelShortcutRegistered":globalShortcut.appPanelRegistered,
            "appPanelShortcutStatus":globalShortcut.appPanelSummaryStatus,"appPanelShortcutRestorationRequired":globalShortcut.restorationRequired,
            "shortcutSummaryStatus":globalShortcut.summaryStatus,"shortcutActiveCount":globalShortcut.activeRegisteredCount,
            "appPanelGestureEnabled":appPanelPinchActive,"appPanelGestureRegistered":globalGesture.registered,
            "appPanelGestureDisplay":settings.shelfGestureDisplay.rawValue,
            "appPanelGestureDesktopMode":globalGesture.desktopMode.rawValue,
            "appPanelGestureDevices":globalGesture.deviceCount,"appPanelGestureStatus":globalGesture.status,
            "displays": displays.map { ["id":$0.geometry.id,"frame":NSStringFromRect($0.geometry.frame),"scale":$0.geometry.scale,
                "activeSpace":activeSpace(for: $0) ?? 0,"barVisible":panels[$0.geometry.id]?.isVisible ?? false,
                "displayName":$0.screen.localizedName,
                "barWindowID":panels[$0.geometry.id]?.windowNumber ?? 0,
                "barOnActiveSpace":panels[$0.geometry.id]?.isOnActiveSpace ?? false,
                "barAlpha":panels[$0.geometry.id]?.alphaValue ?? 0,
                "barDesktopArrivalPending":panels[$0.geometry.id]?.desktopArrivalPending ?? false,
                "barPreparedDesktop":panels[$0.geometry.id]?.desktopPresentationSpace ?? 0,
                "fullscreenDetected":fullscreenHiddenDisplays.contains($0.geometry.id),
                "autoHideActive":settings.autoHideTaskbar || fullscreenHiddenDisplays.contains($0.geometry.id),
                "edgeRevealed":fullscreenReveal[$0.geometry.id]?.revealed ?? false,
                "barHiddenProgress":panels[$0.geometry.id]?.hiddenProgress ?? 0,
                "barSliding":panels[$0.geometry.id]?.isSliding ?? false,
                "windowIDs":windows(on: $0).map { $0.identity.windowID }] as [String:Any] },
            "windows": windows.map { ["id":$0.identity.windowID,"pid":$0.identity.pid,"launched":$0.identity.launched,
                "token":$0.token,"bundleID":$0.bundleID,"title":$0.title,"frame":NSStringFromRect($0.frame),
                "focused":$0.focused,"minimized":$0.minimized,"spaces":$0.spaces] as [String:Any] },
            "refreshDiagnostics":RefreshDiagnostics.shared.snapshot(),
            "preparedDesktopPanelCount":desktopPanelCache.panels.count,
            "preparedDesktopPanels":desktopPanelCache.status(),
            "taskbarEnabled":settings.taskbarEnabled,
            "appPanelEnabled":settings.appPanelEnabled,
            "windowSwitcherEnabled":settings.windowSwitcherEnabled,
            "windowGesturesEnabled":settings.windowGesturesEnabled,
            "autoHideTaskbar":settings.autoHideTaskbar,
            "keepTaskbarSpaceClear":settings.keepTaskbarSpaceClear,
            "rectangleCompatibility":rectangle.enabled,"rectangleRestartRequired":rectangle.needsRestart,
            "rectangleStatus":rectangle.summary(self),
            "workAreaAdjustments":workArea.adjustmentCount,"workAreaPausedWindows":workArea.pausedCount,
            "lastWorkAreaAdjustment":workArea.lastAdjustment,
            "groupItemsByApp":settings.groupItemsByApp,
            "mergeMode":settings.mergeMode.rawValue,"showMergedAppName":settings.showMergedAppName,
            "fullscreenRevealDelay":settings.fullscreenRevealDelay,
            "fullscreenReasons":Dictionary(uniqueKeysWithValues: fullscreenDetector.reasons.map { (String($0.key),$0.value) }),
            "scans":scanCount,"notice":notice,"allSpaces":settings.allSpaces,
            "backgroundOpacity":NSNumber(value: settings.backgroundOpacity),
            "layout":settings.vistaAero ? "vista" : (settings.floatingCapsules ? "floating" : "continuous"),"alignment":settings.barAlignment.rawValue,
            "outerMargin":settings.barStyle.metrics.gap,"capsuleGap":settings.barStyle.metrics.spacing,"previewHeight":settings.previewHeight,"barHeight":settings.barStyle.metrics.barHeight,
            "spaceTransition":lastSpaceTransition,
            "launcherArtwork":shelf.artworkDiagnostics,
            "launcherAnimation":shelf.animationDiagnostics,
            "inventoryDeferredPublications":service.scanPublication.deferredCount,
            "motionMaintenance":["deferred":motionWork.deferredCount,"pending":motionWork.pendingCount],
            "renderingMode":settings.style.renderingMode.rawValue]
        statusWriter.submit(json,to: stateDirectory.appendingPathComponent("status.json"))
    }
    private func pinnedIcon(for bundleID: String) -> NSImage? {
        if let cached = pinnedIcons[bundleID] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let prepared = TaskbarIconCache.prepare(NSWorkspace.shared.icon(forFile: url.path))
        if let prepared { pinnedIcons[bundleID] = prepared }
        return prepared
    }
    private func pinnedAppStatus(for bundleID: String) -> (name: String, running: Bool) {
        if let window = windows.first(where: { $0.bundleID == bundleID }) { return (window.appName,true) }
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        if let name = app?.localizedName, !name.isEmpty { return (name,true) }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return ((FileManager.default.displayName(atPath: url.path) as NSString).deletingPathExtension,app != nil)
        }
        return (bundleID,app != nil)
    }
    func isValidPersistentBundleID(_ id: String) -> Bool {
        !id.isEmpty && !id.hasPrefix("path:") && !id.hasPrefix("pid:")
    }
    func togglePinApp(_ bundleID: String) {
        if settings.pinnedTaskbarApps.contains(bundleID) { unpinApp(bundleID) }
        else { pinApp(bundleID) }
    }
    func pinApp(_ bundleID: String) { pinApps([bundleID]) }
    func pinApps(_ bundleIDs: [String]) {
        let ids = bundleIDs.filter(isValidPersistentBundleID)
        guard !ids.isEmpty else { return }
        var pinned = settings.pinnedTaskbarApps
        for id in ids where !pinned.contains(id) { pinned.append(id) }
        if pinned != settings.pinnedTaskbarApps { settings.pinnedTaskbarApps = pinned }
        let idSet = Set(ids)
        if settings.excludedTaskbarApps.contains(where: { idSet.contains($0) }) {
            settings.excludedTaskbarApps = settings.excludedTaskbarApps.filter { !idSet.contains($0) }
        }
        if settings.unifyExclusions {
            let toUnhide = Array(Set(ids)).filter { shelf.hiddenApplications.contains($0) }
            if !toUnhide.isEmpty {
                Task { await shelf.changeCategories(.visibility(toUnhide,hidden: false)) }
            }
        }
    }
    func unpinApp(_ bundleID: String) {
        settings.pinnedTaskbarApps.removeAll { $0 == bundleID }
    }
    func excludeAppFromTaskbar(_ bundleID: String) { excludeAppsFromTaskbar([bundleID]) }
    func excludeAppsFromTaskbar(_ bundleIDs: [String]) {
        let ids = bundleIDs.filter(isValidPersistentBundleID)
        guard !ids.isEmpty else { return }
        let previousExcluded = settings.excludedTaskbarApps
        var excluded = previousExcluded
        for id in ids where !excluded.contains(id) { excluded.append(id) }
        if excluded != previousExcluded { settings.excludedTaskbarApps = excluded }
        let idSet = Set(ids)
        if settings.pinnedTaskbarApps.contains(where: { idSet.contains($0) }) {
            settings.pinnedTaskbarApps = settings.pinnedTaskbarApps.filter { !idSet.contains($0) }
        }
        if settings.unifyExclusions && shelf.categoryControlsReady {
            let catalogIDs = Set(shelf.categoryApplications.map(\.id))
            let toHide = Array(Set(ids)).filter { catalogIDs.contains($0) && !shelf.hiddenApplications.contains($0) }
            if !toHide.isEmpty {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let ok = await self.shelf.changeCategories(.visibility(toHide,hidden: true))
                    if !ok, self.settings.unifyExclusions {
                        let revert = Set(toHide).subtracting(previousExcluded)
                        self.settings.excludedTaskbarApps = self.settings.excludedTaskbarApps.filter { !revert.contains($0) }
                    }
                    self.settingsWindow?.updateStatus()
                }
            }
        }
    }
    func syncUnifiedExclusionsFromShelf(_ ids: [String], hidden: Bool) {
        guard settings.unifyExclusions else { return }
        let validIDs = ids.filter(isValidPersistentBundleID)
        guard !validIDs.isEmpty else { return }
        if hidden {
            var excluded = settings.excludedTaskbarApps
            for id in validIDs where !excluded.contains(id) { excluded.append(id) }
            settings.excludedTaskbarApps = excluded
            if settings.taskbarEnabled {
                settings.pinnedTaskbarApps.removeAll { validIDs.contains($0) }
            }
        } else {
            settings.excludedTaskbarApps.removeAll { validIDs.contains($0) }
        }
    }
    func reconcileUnifiedExclusions() {
        guard settings.taskbarEnabled, settings.appPanelEnabled, settings.unifyExclusions, !isReconcilingUnifiedExclusions else { return }
        let hidden = Set(shelf.hiddenApplications.filter(isValidPersistentBundleID))
        let currentExcluded = Set(settings.excludedTaskbarApps)
        let addedFromShelf = hidden.subtracting(currentExcluded)
        if !addedFromShelf.isEmpty {
            settings.excludedTaskbarApps = Array(currentExcluded.union(addedFromShelf)).sorted()
        }
        let effectiveExcluded = currentExcluded.union(addedFromShelf)
        if settings.pinnedTaskbarApps.contains(where: { effectiveExcluded.contains($0) }) {
            settings.pinnedTaskbarApps.removeAll { effectiveExcluded.contains($0) }
        }
        guard shelf.categoryControlsReady else { return }
        let catalogIDs = Set(shelf.categoryApplications.map(\.id))
        let toHide = settings.excludedTaskbarApps.filter { catalogIDs.contains($0) && !shelf.hiddenApplications.contains($0) }
        guard !toHide.isEmpty else { return }
        isReconcilingUnifiedExclusions = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.shelf.changeCategories(.visibility(toHide,hidden: true))
            self.isReconcilingUnifiedExclusions = false
            self.settingsWindow?.updateStatus()
        }
    }
    func setAppDisplayOverride(_ override: TaskbarAppDisplayOverride?, for bundleID: String) {
        var map = settings.taskbarAppDisplayOverrides
        map[bundleID] = override
        settings.taskbarAppDisplayOverrides = map
    }
    private func presentOverflowMenu(pinnedItems: [LayoutItem], unpinnedWindows: [TrackedWindow], windowByToken: [String:TrackedWindow], button: TaskButton) {
        var menu = AppMenu()
        for item in pinnedItems {
            if item.windows.isEmpty {
                let bundleID = item.app
                menu.command(pinnedAppStatus(for: bundleID).name) { [weak self] in
                    guard let self else { return }
                    if let active = self.windows.first(where: { $0.bundleID == bundleID }) {
                        self.activate(active)
                    } else {
                        self.openPinnedApp(bundleID)
                    }
                }
            } else {
                for token in item.windows {
                    guard let window = windowByToken[token] else { continue }
                    let title = window.title.isEmpty ? window.appName : L10n.fmt("%1$@: %2$@", window.appName, window.title)
                    menu.command(title,checked: window.focused) { [weak self] in self?.activate(window) }
                }
            }
        }
        if !menu.items.isEmpty && !unpinnedWindows.isEmpty { menu.divider() }
        for window in unpinnedWindows {
            let title = window.title.isEmpty ? window.appName : L10n.fmt("%1$@: %2$@", window.appName, window.title)
            menu.command(title,checked: window.focused) { [weak self] in self?.activate(window) }
        }
        overflowMenuPresenter.popUp(menu,at: NSPoint(x: button.bounds.midX,y: button.bounds.midY),for: button)
    }
    private func openPinnedApp(_ bundleID: String) {
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        // Opening a running app lets it handle reopen, including creating a window.
        guard let url = app?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url,configuration: .init())
    }
    private func taskbarStyleSubmenu() -> AppMenu {
        var styles = AppMenu()
        styles.command(L10n.tr("Continuous Bar"),symbol:"dock.rectangle",checked: !settings.vistaAero && !settings.floatingCapsules) { [weak self] in
            self?.settings.chooseStandardLayout(.continuous)
        }
        styles.command(L10n.tr("Floating Capsules"),symbol:"rectangle.split.3x1",checked: !settings.vistaAero && settings.floatingCapsules) { [weak self] in
            self?.settings.chooseStandardLayout(.floating)
        }
        guard SurfaceRenderingMode.supportsLiquidGlass else { return styles }
        styles.divider()
        for edition in VistaEdition.allCases {
            let selected = settings.vistaAero && settings.vistaEdition == edition
            styles.command(edition.title,symbol:"circle.hexagongrid",checked:selected) { [weak self] in
                if selected { self?.settings.vistaAero = false }
                else { self?.settings.chooseVistaEdition(edition) }
            }
        }
        return styles
    }
    private func windowsScopeSubmenu() -> AppMenu {
        var scopes = AppMenu()
        scopes.command(L10n.tr("Current Desktop"),checked: !settings.allSpaces) { [weak self] in
            self?.settings.allSpaces = false
        }
        scopes.command(L10n.tr("All Desktops"),checked: settings.allSpaces) { [weak self] in
            self?.settings.allSpaces = true
        }
        return scopes
    }
    private func displayStyleSubmenu(for bundleID: String) -> AppMenu {
        let current = settings.taskbarAppDisplayOverrides[bundleID]
        var styles = AppMenu()
        styles.command(L10n.tr("Follow Global"),checked: current == nil) { [weak self] in
            self?.setAppDisplayOverride(nil,for: bundleID)
        }
        for mode in TaskbarAppDisplayOverride.allCases {
            styles.command(mode.title,checked: current == mode) { [weak self] in
                self?.setAppDisplayOverride(mode,for: bundleID)
            }
        }
        return styles
    }
    private func appendTaskbarControls(to menu: inout AppMenu) {
        menu.submenu(L10n.tr("Taskbar Style"),symbol:"dock.rectangle",taskbarStyleSubmenu())
        menu.submenu(L10n.tr("Show Windows From"),symbol:"macwindow.on.rectangle",windowsScopeSubmenu())
        menu.command(L10n.tr("Auto-hide Taskbar"),checked: settings.autoHideTaskbar) { [weak self] in
            self?.settings.autoHideTaskbar.toggle()
        }
        let alerts = setupHealthSummary.visible
        if !alerts.isEmpty {
            menu.command(L10n.fmt("Setup & Permissions (%lld)…", alerts.count),symbol:"exclamationmark.triangle") { [weak self] in
                self?.showSettings(page: .general)
            }
        }
        menu.divider()
    }
    func statusMenu() -> AppMenu {
        var menu = AppMenu()
        if settings.taskbarEnabled {
            appendTaskbarControls(to: &menu)
        } else {
            if settings.appPanelEnabled {
                menu.command(L10n.tr("Open App Panel"), symbol: "square.grid.2x2") { [weak self] in
                    self?.toggleShelfOnPointerDisplay()
                }
                menu.command(L10n.tr("Manage Apps & Categories…"), symbol: "square.grid.2x2", enabled: shelf.categoryControlsReady) { [weak self] in
                    guard let self else { return }
                    self.showSettings(page: .launchpad)
                    self.settingsWindow?.showCategoryManager()
                }
            }
            let alerts = setupHealthSummary.visible
            if !alerts.isEmpty {
                menu.command(L10n.fmt("Setup & Permissions (%lld)…", alerts.count), symbol: "exclamationmark.triangle") { [weak self] in
                    self?.showSettings(page: .general)
                }
            }
            if !menu.items.isEmpty { menu.divider() }
        }
        menu.command(L10n.tr("About ProperMultitask"), symbol: "info.circle") { [weak self] in self?.showSettings(page: .about) }
        menu.command(L10n.tr("Settings…"),symbol:"gearshape") { [weak self] in self?.showSettings() }
        menu.divider()
        menu.command(L10n.tr("Quit ProperMultitask")) { NSApp.terminate(nil) }
        return menu
    }
    func taskbarContextMenu() -> AppMenu? {
        guard !settings.barStyle.layout.isFloating else { return nil }
        var menu = AppMenu()
        appendTaskbarControls(to: &menu)
        menu.command(L10n.tr("Taskbar Settings…"),symbol:"gearshape") { [weak self] in self?.showSettings(page: .taskbar) }
        menu.divider()
        menu.command(L10n.tr("Quit ProperMultitask")) { NSApp.terminate(nil) }
        return menu
    }
    private func appsContextMenu() -> AppMenu {
        cancelPreviewHover(); preview.hide(animated:false)
        var menu = AppMenu()
        menu.command(L10n.tr("Manage Apps & Categories…"),symbol:"square.grid.2x2",enabled: shelf.categoryControlsReady) { [weak self] in
            guard let self else { return }
            self.showSettings(page: .launchpad); self.settingsWindow?.showCategoryManager()
        }
        menu.divider()
        appendTaskbarControls(to: &menu)
        menu.command(L10n.tr("Settings…"),symbol:"gearshape") { [weak self] in self?.showSettings(page: .general) }
        menu.divider()
        menu.command(L10n.tr("Quit ProperMultitask")) { NSApp.terminate(nil) }
        return menu
    }
    private func liveVerifiedWindowPIDs() -> Set<Int32> {
        var verified = Set<Int32>()
        for (pid, expectedLaunch) in verifiedWindowLaunches where ProcessLaunch.kernelTime(pid) == expectedLaunch {
            verified.insert(pid)
        }
        return verified
    }
    func currentRunningAppsSnapshot(refreshCache: Bool = true) -> RunningAppsSnapshot {
        guard refreshCache else { return cachedRunningAppsSnapshot }
        let snapshot = runningAppsMonitor.snapshot(
            windows: windows,
            verifiedWindowPIDs: liveVerifiedWindowPIDs(),
            hasWindowAccess: WindowControlPermission.granted,
            excludedQuitAllBundleIDs: Set(settings.excludedQuitAllApps)
        )
        cachedRunningAppsSnapshot = snapshot
        return snapshot
    }
    func currentEligibleQuitAllTargets(restrictedTo presentedTargets: [RunningAppEntry]) -> [RunningAppEntry] {
        let allowedKeys = Set(presentedTargets.compactMap { entry -> String? in
            guard let pid = entry.pid, let startTime = entry.processStartTime else { return nil }
            return "\(pid):\(startTime)"
        })
        guard !allowedKeys.isEmpty else { return [] }
        return currentRunningAppsSnapshot().quitAllTargets.filter { entry in
            guard let pid = entry.pid, let startTime = entry.processStartTime else { return false }
            return allowedKeys.contains("\(pid):\(startTime)")
        }
    }
    func quitAllPresentedWindowless(_ presentedTargets: [RunningAppEntry]) {
        let eligible = currentEligibleQuitAllTargets(restrictedTo: presentedTargets)
        guard !eligible.isEmpty else { return }
        let probeTargets: [(pid: Int32, processStartTime: TimeInterval)] = eligible.compactMap { entry in
            guard let pid = entry.pid, let startTime = entry.processStartTime else { return nil }
            return (pid, startTime)
        }
        guard !probeTargets.isEmpty else { return }
        service.confirmWindowlessPIDs(probeTargets) { [weak self] confirmedPIDs in
            MainActor.assumeIsolated {
                guard let self, !self.inventoryStopped, !confirmedPIDs.isEmpty else { return }
                let finalTargets = self.currentEligibleQuitAllTargets(restrictedTo: eligible)
                    .filter { entry in entry.pid.map(confirmedPIDs.contains) == true }
                self.runningAppsMonitor.quitAllWindowless(
                    finalTargets,
                    stopBackgroundAfterExit: self.settings.stopBackgroundOnQuit
                )
            }
        }
    }
    private func handleRunningAppsChanged() {
        guard !inventoryStopped, settings.taskbarEnabled, settings.runningAppsEnabled else { return }
        let previousBadge = cachedRunningAppsSnapshot.badgeCount
        let snapshot = currentRunningAppsSnapshot()
        if runningApps.isVisible {
            runningApps.updateSnapshot(snapshot)
        }
        guard previousBadge != snapshot.badgeCount else { return }
        if settings.runningAppsShowCountBadge {
            desktopPanelCache.contents.removeAll()
            render()
        } else {
            let count = snapshot.badgeCount
            let tip = count > 0 ? L10n.fmt("Running Apps (%lld)", count) : L10n.tr("Running Apps")
            let label = count > 0 ? L10n.fmt("Running Apps, %lld running", count) : L10n.tr("Running Apps")
            for bar in panels.values where !bar.runningAppsButton.isHidden {
                bar.runningAppsButton.count = 0
                bar.runningAppsButton.toolTip = tip
                bar.runningAppsButton.setAccessibilityLabel(label)
            }
        }
    }
    func toggleSkipQuitAll(_ bundleID: String) {
        guard isValidPersistentBundleID(bundleID) else { return }
        let normalized = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var excluded = settings.excludedQuitAllApps
        if let idx = excluded.firstIndex(where: { $0.lowercased() == normalized }) {
            excluded.remove(at: idx)
        } else {
            excluded.append(bundleID)
        }
        settings.excludedQuitAllApps = excluded
    }
    func runningAppsEntryContextMenu(_ entry: RunningAppEntry) -> AppMenu {
        var menu = AppMenu()
        let url = runningAppsMonitor.bundleURL(for: entry)
        let canPin = isValidPersistentBundleID(entry.bundleID)
        let pinned = canPin && settings.pinnedTaskbarApps.contains(entry.bundleID)

        if entry.section == .background {
            menu.command(L10n.tr("Open"), symbol: "arrow.up.forward.app") { [weak self] in
                guard let self else { return }
                self.runningApps.hide(animated: true)
                self.runningAppsMonitor.openApp(entry)
            }
            menu.divider()
            menu.command(L10n.tr("Stop Running in Background"), symbol: "stop.circle") { [weak self] in
                self?.runningApps.recordInteractiveAction()
                self?.runningAppsMonitor.stopBackgroundApp(entry, force: false)
            }
            menu.command(L10n.tr("Force Stop"), symbol: "exclamationmark.octagon") { [weak self] in
                self?.runningApps.recordInteractiveAction()
                self?.runningAppsMonitor.stopBackgroundApp(entry, force: true)
            }
            menu.command(L10n.tr("Background Activity Settings…"), symbol: "gearshape") { [weak self] in
                self?.runningApps.hide(animated: true)
                self?.runningAppsMonitor.openBackgroundActivitySettings()
            }
            menu.divider()
            if canPin {
                menu.command(pinned ? L10n.tr("Unpin from Taskbar") : L10n.tr("Pin to Taskbar"), symbol: pinned ? "pin.slash" : "pin") { [weak self] in
                    self?.runningApps.recordInteractiveAction()
                    self?.togglePinApp(entry.bundleID)
                }
            }
            menu.command(L10n.tr("Show in Finder"), symbol: "folder", enabled: url != nil) { [weak self] in
                self?.runningApps.hide(animated: true)
                if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            return menu
        }

        if !entry.isFinder && entry.pid != nil {
            menu.command(entry.isHidden ? L10n.tr("Show") : L10n.tr("Hide"), symbol: entry.isHidden ? "eye" : "eye.slash") { [weak self] in
                self?.runningApps.recordInteractiveAction()
                self?.runningAppsMonitor.setAppHidden(entry, hidden: !entry.isHidden)
            }
        }
        if entry.canQuit {
            menu.command(L10n.tr("Quit"), symbol: "xmark.circle") { [weak self] in
                guard let self else { return }
                self.runningApps.recordInteractiveAction()
                self.runningAppsMonitor.quitApp(
                    entry,
                    force: false,
                    stopBackgroundAfterExit: self.settings.stopBackgroundOnQuit
                )
            }
            menu.command(L10n.tr("Force Quit"), symbol: "exclamationmark.octagon") { [weak self] in
                guard let self else { return }
                self.runningApps.recordInteractiveAction()
                self.runningAppsMonitor.quitApp(
                    entry,
                    force: true,
                    stopBackgroundAfterExit: self.settings.stopBackgroundOnQuit
                )
            }
            if canPin {
                menu.command(L10n.tr("Keep on Quit Windowless"), checked: entry.isSkippedOnQuitAll) { [weak self] in
                    self?.runningApps.recordInteractiveAction()
                    self?.toggleSkipQuitAll(entry.bundleID)
                }
            }
        }
        if !menu.items.isEmpty {
            menu.divider()
        }
        if canPin {
            menu.command(pinned ? L10n.tr("Unpin from Taskbar") : L10n.tr("Pin to Taskbar"), symbol: pinned ? "pin.slash" : "pin") { [weak self] in
                self?.runningApps.recordInteractiveAction()
                self?.togglePinApp(entry.bundleID)
            }
        }
        menu.command(L10n.tr("Show in Finder"), symbol: "folder", enabled: url != nil) { [weak self] in
            self?.runningApps.hide(animated: true)
            if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        return menu
    }
    private func runningAppsButtonContextMenu(anchor: NSRect, on screen: NSScreen) -> AppMenu {
        var menu = AppMenu()
        let snapshot = currentRunningAppsSnapshot()
        if runningApps.isLockedOpen {
            menu.command(L10n.tr("Close Running Apps"), symbol: "xmark") { [weak self] in
                self?.runningApps.hide(animated: true)
            }
        } else {
            menu.command(L10n.tr("Open Running Apps"), symbol: "square.stack") { [weak self] in
                guard let self else { return }
                self.runningApps.toggle(at: anchor, on: screen, style: self.settings.style)
            }
        }
        if snapshot.hasWindowAccess && !snapshot.quitAllTargets.isEmpty {
            let presentedTargets = snapshot.quitAllTargets
            menu.command(L10n.fmt("Quit Windowless Apps (%lld)", presentedTargets.count), symbol: "xmark.circle") { [weak self] in
                self?.quitAllPresentedWindowless(presentedTargets)
            }
        }
        menu.divider()
        menu.command(L10n.tr("Running Apps Settings…"), symbol: "gearshape") { [weak self] in
            self?.showSettings(page: .runningApps)
        }
        return menu
    }
    private func stickiesContextMenu(anchor: NSRect, on screen: NSScreen) -> AppMenu {
        var menu = AppMenu()
        menu.command(L10n.tr("New Sticky"), symbol:"square.and.pencil", enabled: stickies.loadError == nil) { [weak self] in
            guard let self else { return }
            self.stickies.openLockedAndCreate(at: anchor, on: screen, style: self.settings.style,
                                              cardSize: self.settings.stickiesCardSize,
                                              customCardHeight: self.settings.stickiesCardHeight.map { CGFloat($0) })
        }
        menu.divider()
        menu.command(L10n.tr("Import…")) { [weak self] in
            self?.stickies.importStickies(from: self?.settingsWindow?.window)
        }
        menu.command(L10n.tr("Export…"), enabled: stickies.loadError == nil) { [weak self] in
            self?.stickies.exportStickies(from: self?.settingsWindow?.window)
        }
        menu.divider()
        menu.command(L10n.tr("Stickies Settings…"), symbol:"gearshape") { [weak self] in
            self?.showSettings(page: .stickies)
        }
        return menu
    }
    func pinnedContextMenu(_ bundleID: String) -> AppMenu {
        let members = windows.filter { $0.bundleID == bundleID }
        if let first = members.first {
            return members.count == 1 ? contextMenu(first,pinned: true) : mergedContextMenu(members,pinned: true)
        }
        var menu = AppMenu()
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        let url = app?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        menu.command(L10n.tr("Open"),enabled: url != nil) { [weak self] in self?.openPinnedApp(bundleID) }
        appendAppCommands(to: &menu,bundleID: bundleID,pinned: true,url: url)
        if let app, !RunningAppsGrouping.isFinderBundleID(bundleID) {
            let expectedLaunch = ProcessLaunch.kernelTime(app.processIdentifier)
            let appName = app.localizedName ?? bundleID
            menu.divider()
            menu.command(
                L10n.fmt("Quit %@", appName),
                alternate: .init(title: L10n.fmt("Force Quit %@", appName)) { [weak self] in
                    self?.quitPinnedApplication(app, expectedLaunch: expectedLaunch, force: true)
                }
            ) { [weak self] in
                self?.quitPinnedApplication(app, expectedLaunch: expectedLaunch, force: false)
            }
        }
        return menu
    }
    private func quitPinnedApplication(_ app: NSRunningApplication, expectedLaunch: TimeInterval?, force: Bool) {
        guard !app.isTerminated,
              expectedLaunch == nil || ProcessLaunch.kernelTime(app.processIdentifier) == expectedLaunch else {
            return
        }
        if !runningAppsMonitor.quitRunningApplication(
            app,
            force: force,
            stopBackgroundAfterExit: settings.stopBackgroundOnQuit
        ) {
            notice = L10n.tr("The app could not quit.")
        }
    }
    private func appendAppCommands(to menu: inout AppMenu,bundleID: String,pinned: Bool,url: URL?) {
        if pinned {
            menu.command(L10n.tr("Show in Finder"),enabled: url != nil) {
                if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
        menu.divider()
        if settings.showDisplayStyleMenu {
            menu.submenu(L10n.tr("Display Style"),symbol:"rectangle.3.group",displayStyleSubmenu(for: bundleID))
        }
        menu.command(pinned ? L10n.tr("Unpin from Taskbar") : L10n.tr("Pin to Taskbar"),symbol: pinned ? "pin.slash" : "pin") { [weak self] in
            self?.togglePinApp(bundleID)
        }
        if !pinned {
            menu.command(L10n.tr("Exclude from Taskbar"),symbol:"eye.slash") { [weak self] in
                self?.excludeAppFromTaskbar(bundleID)
            }
        }
    }
    private func appendWindowAppCommands(to menu: inout AppMenu,window: TrackedWindow,pinned: Bool) {
        var url: URL?
        if pinned {
            let app = NSRunningApplication.runningApplications(withBundleIdentifier: window.bundleID)
                .first { $0.processIdentifier == window.identity.pid }
            url = app?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: window.bundleID)
        }
        appendAppCommands(to: &menu,bundleID: window.bundleID,pinned: pinned,url: url)
        menu.divider()
        if RunningAppsGrouping.isFinderBundleID(window.bundleID) {
            menu.command(L10n.tr("Close All")) { [weak self] in
                Task { await self?.performPreviewAction(.quitApp,on: window) }
            }
            return
        }
        menu.command(
            L10n.fmt("Quit %@", window.appName),
            alternate: .init(title: L10n.fmt("Force Quit %@", window.appName)) { [weak self] in
                self?.forceQuitWindowApp(window)
            }
        ) { [weak self] in
            Task { await self?.performPreviewAction(.quitApp,on: window) }
        }
    }
    func contextMenu(_ window: TrackedWindow, pinned: Bool = false, onPreviewAction: ((PreviewAction) -> Void)? = nil) -> AppMenu {
        var menu = AppMenu()
        menu.command(L10n.tr("Minimize"),enabled: !window.minimized) { [weak self] in
            if let onPreviewAction { onPreviewAction(.minimizeWindow); return }
            Task { await self?.performPreviewAction(.minimizeWindow,on: window) }
        }
        menu.command(L10n.tr("Close Window")) { [weak self] in
            if let onPreviewAction { onPreviewAction(.closeWindow); return }
            Task { await self?.performPreviewAction(.closeWindow,on: window) }
        }
        appendWindowAppCommands(to: &menu,window: window,pinned: pinned)
        return menu
    }
    func mergedContextMenu(_ members: [TrackedWindow], pinned: Bool = false) -> AppMenu {
        var menu = AppMenu()
        guard let first = members.first else { return menu }
        for window in members {
            let title = window.title.isEmpty ? window.appName : window.title
            menu.command(title,checked: window.focused) { [weak self] in self?.activate(window) }
        }
        menu.divider()
        let allMinimized = members.allSatisfy(\.minimized)
        if allMinimized {
            menu.command(L10n.tr("Restore All")) { [weak self] in
                guard let self, !members.isEmpty else { return }
                let revision = self.beginCapsuleAction().revision
                let lastFeedback = self.presentFocusFeedback(members.last.map { .focused($0.identity) })
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    for (index,window) in members.enumerated() {
                        guard self.capsuleActionRevision == revision else { return }
                        let feedback = index == members.count-1 ? lastFeedback : nil
                        _ = await self.action(window.identity,"focus",feedbackRevision: feedback)
                    }
                    for pid in Set(members.map(\.identity.pid)) {
                        self.scheduleRefresh(.init(.state, pid: pid))
                    }
                }
            }
        } else {
            menu.command(L10n.tr("Minimize All")) { [weak self] in
                guard let self else { return }
                Task {
                    for window in members where !window.minimized {
                        await self.performPreviewAction(.minimizeWindow,on: window)
                    }
                }
            }
        }
        if !RunningAppsGrouping.isFinderBundleID(first.bundleID) {
            menu.command(L10n.tr("Close All")) { [weak self] in
                guard let self else { return }
                Task {
                    for window in members {
                        await self.performPreviewAction(.closeWindow,on: window)
                    }
                }
            }
        }
        appendWindowAppCommands(to: &menu,window: first,pinned: pinned)
        return menu
    }
    var shortcutNeedsRecovery: Bool {
        !openingInputsStopped && !openingInputSuspended && !shortcutRecording &&
            (globalShortcut.restorationRequired || globalShortcut.hasRegistrationFailure)
    }
    var gestureNeedsRecovery: Bool {
        appPanelPinchActive && !globalGesture.registered &&
            (globalGesture.captureFailed || globalGesture.deviceCount > 0) && !openingInputsStopped &&
            !openingInputSuspended && !shortcutRecording && !globalGesture.paused
    }
    var windowGestureNeedsRecovery: Bool {
        windowGesture.needsRecovery && !openingInputsStopped && !openingInputSuspended && !shortcutRecording
    }
    var setupHealthSummary: SetupAlertSummary {
        return SetupHealth.evaluate(SetupHealthInput(
            accessibilityGranted: WindowControlPermission.granted,
            screenRecordingRequired: screenRecordingRequired,
            screenRecordingGranted: snapshots.permitted,
            windowGestureEnabled: settings.windowGesturesEnabled,
            windowGestureConflict: windowGesture.systemConflict,
            loginAtLoginEnabled: loginLaunch.enabled,
            loginNeedsApproval: loginLaunch.needsApproval,
            shortcutNeedsRecovery: shortcutNeedsRecovery,
            gestureNeedsRecovery: gestureNeedsRecovery,
            windowGestureNeedsRecovery: windowGestureNeedsRecovery,
            windowGestureNeedsEngine: windowGesture.needsEngineAlert,
            accessibilityRequired: accessibilityRequired,
            dismissed: settings.dismissedSetupAlerts
        ))
    }
    func setupAlertItems() -> [SetupAlertItem] {
        SetupAlertItem.build(
            from: setupHealthSummary.visible,
            windowGestureFingers: settings.windowGestureSettings.fingers,
            canLaunchRectangle: windowGesture.needsRectangleLaunch,
            rectangleOnlyInMacOSMode: settings.windowGestureSettings.snapMode == .macOS && settings.windowGestureSettings.hasRectangleOnlyAction,
            windowGestureNeedsRecovery: windowGestureNeedsRecovery,
            appPanelNeedsRecovery: shortcutNeedsRecovery || gestureNeedsRecovery,
            windowManagementActive: settings.taskbarEnabled || settings.windowSwitcherEnabled || settings.windowGesturesEnabled
        )
    }
    func launchRectangleInBackground() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: RectanglePreferences.domain) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: config) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.windowGesture.refreshEngineState()
                self?.refreshSetupAlerts()
            }
        }
    }
    func refreshSetupAlerts() {
        shelf.setSetupAlerts(setupAlertItems())
        settingsWindow?.updateStatus()
        onStatusMenuChange?()
    }
    func ignoreSetupAlert(_ id: SetupAlertID) {
        var dismissed = settings.dismissedSetupAlerts
        dismissed.insert(id.rawValue)
        settings.dismissedSetupAlerts = dismissed
    }
    func ignoreAllSetupAlerts() {
        var dismissed = settings.dismissedSetupAlerts
        for id in setupHealthSummary.visible { dismissed.insert(id.rawValue) }
        settings.dismissedSetupAlerts = dismissed
    }
    func restoreIgnoredSetupAlerts() {
        settings.dismissedSetupAlerts = []
    }
    func performSetupAlertAction(_ id: SetupAlertID) {
        switch id {
        case .accessibility:
            shelf.dismiss(.settings)
            permissionGuide.begin(.windows)
        case .screenRecording:
            shelf.dismiss(.settings)
            permissionGuide.begin(.previews)
        case .trackpadGestureConflict:
            shelf.dismiss(.settings)
            SettingsWindow.openTrackpadSettings()
        case .windowGestureEngine:
            shelf.dismiss(.settings)
            if windowGesture.needsRectangleLaunch {
                launchRectangleInBackground()
            } else {
                showSettings(page: .gestures)
            }
        case .loginItemsApproval:
            shelf.dismiss(.settings)
            loginLaunch.openSettings()
        case .inputRecovery:
            let retriedShortcut = canRetryShortcuts
            let retriedGesture = appPanelPinchActive && !globalGesture.registered && canRetryOpeningGesture
            let retriedWindowGesture = canRetryWindowGesture && (windowGestureNeedsRecovery || windowGesture.captureFailed)
            if retriedShortcut { retryShortcuts() }
            if retriedGesture { retryOpeningGesture() }
            if retriedWindowGesture { retryWindowGesture() }
            refreshSetupAlerts()
            if !retriedShortcut && !retriedGesture && !retriedWindowGesture {
                if windowGestureNeedsRecovery {
                    showSettings(page: .gestures)
                } else if gestureNeedsRecovery && !shortcutNeedsRecovery {
                    showSettings(page: .launchpad)
                } else {
                    showSettings(page: .shortcuts)
                }
            }
        }
    }
    func showSettings(page: SettingsPage? = nil) {
        cancelPreviewHover(); preview.hide(animated:false)
        clipboard.hide(animated: false)
        stickies.hide(animated:false)
        runningApps.hide(animated:false)
        shelf.dismiss(.settings)
        if settingsWindow == nil { settingsWindow = SettingsWindow(controller: self) }
        settingsWindow?.show(page:page)
    }
}
