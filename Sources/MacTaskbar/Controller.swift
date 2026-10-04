import AppKit
import TaskbarCore

@MainActor final class TaskbarController {
    let service = WindowService()
    let snapshots: SnapshotService
    let settings: Settings
    let rectangle: RectangleCompatibility
    let journalURL: URL
    let stateDirectory: URL
    let preview = PreviewController()
    enum FocusFeedback: Equatable {
        case focused(WindowIdentity)
        case minimized(WindowIdentity)
    }
    private(set) var focusFeedback: FocusFeedback?
    private(set) var focusFeedbackRevision = 0
    // Keep the marker through the restore animation and require sustained AX agreement.
    var focusFeedbackClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private var focusFeedbackStarted: TimeInterval = 0
    private var focusFeedbackMatchingSince: TimeInterval?
    private var focusFeedbackMatches = 0
    private var focusFeedbackProbe: DispatchWorkItem?
    private var capsuleActionRevision = 0
    let shelf: ShelfPortal
    let shelfProof: Bool
    let globalGesture = ShelfGlobalGesture()
    let globalShortcut: ShelfGlobalShortcut
    let loginLaunch: LoginLaunchService
    private(set) var launchedAtLogin = false
    private var openingInputSuspensions = Set<Notification.Name>()
    private var openingInputSuspended: Bool { !openingInputSuspensions.isEmpty }
    private var shortcutRecording = false
    private var openingInputsStopped = false
    private let statusWriter = StatusSnapshotWriter()
    private lazy var orderWriter: StateFileWriter<TaskbarOrder> = {
        let url = orderURL
        let writer = StateFileWriter<TaskbarOrder>(label: "app.mactaskbar.order-writer") { order in
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),withIntermediateDirectories: true)
            try JSONEncoder().encode(order).write(to: url,options: .atomic)
        }
        writer.onFailure = { [weak self] error in self?.notice = "Could not save taskbar order: \(error.localizedDescription)" }
        return writer
    }()
    private lazy var journalWriter: StateFileWriter<RecoveryJournal> = {
        let url = journalURL
        return StateFileWriter(label: "app.mactaskbar.recovery-writer") { try $0.write(url) }
    }()
    private var deferredFullscreenCheck = false
    private(set) lazy var motionWork: MotionWorkGate = {
        let gate = MotionWorkGate()
        gate.shouldDefer = { [weak self] in self?.shelf.presentationAnimating == true }
        return gate
    }()
    let animation = WindowAnimation()
    let workArea = WorkAreaController()
    let fileDragProbe = TaskbarFileDragProbe()
    var displays: [DisplayState] = []
    var windows: [TrackedWindow] = []
    private(set) var appIcons: [TaskbarAppIdentity:NSImage] = [:]
    private var handlingSpaceChange = false
    var windowOrder = TaskbarOrder()
    var itemWidths = TaskbarWidthCache()
    var widthConfiguration: TaskbarWidthConfiguration?
    var widthUpdate: DispatchWorkItem?
    var itemWidthClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var reorderDisplayID: UInt32?
    var orderURL: URL { stateDirectory.appendingPathComponent("window-order.json") }
    var parked: [WindowIdentity: ParkedWindow] = [:]
    var panels: [UInt32: BarPanel] = [:]
    let preparedDesktopBars: Bool
    let persistentDesktopBars: Bool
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
    var busy = false
    var notice = ""
    var statusItem: NSStatusItem!
    var settingsWindow: SettingsWindow?
    var scanInFlight = false
    var refreshSchedule = RefreshSchedule()
    private(set) var inventoryRevision: UInt64 = 0
    private var inventoryStopped = false
    var debounce: DispatchWorkItem?
    var hover: DispatchWorkItem?
    private var previewHoverRevision = 0
    private weak var previewHoverButton: TaskButton?
    private var previewHoverWindows: [WindowIdentity] = []
    private var suppressedPreviewCapsule: (displayID: UInt32,key: String)?
    var previewPointerLocation: () -> NSPoint = { NSEvent.mouseLocation }
    var previewDismissTimer: Timer?
    var previewOutsideSince: TimeInterval?
    private var previewWarmup: Task<Void,Never>?
    var hoverDisplayID: UInt32?
    var fullscreenDetector = FullscreenDetector()
    var fullscreenFollowup: DispatchWorkItem?
    var admissionFollowup: DispatchWorkItem?
    var fullscreenReveal: [UInt32: FullscreenReveal] = [:]
    var fullscreenPointerTimer: Timer?
    var trackingMenu = false
    var timer: Timer?
    var validityTimer: Timer?
    var missing: [WindowIdentity: Int] = [:]
    var scanCount = 0
    var animationCount = 0
    var e2e: E2ERunner?
    var tokens: [NSObjectProtocol] = []
    var globalMouseMonitor: Any?
    var localMouseMonitor: Any?
    private var appliedRenderingMode: SurfaceRenderingMode = .normal
    private var appliedTheme = ""
    private var appliedOverlayOpacity: Double = 0

    init(stateDirectory: URL, e2e: Bool, settingsSuite: String? = nil, shelfProof: Bool = false,
         readActiveSpaces: (() -> [String: ActiveSpace])? = nil, preparedDesktopBars: Bool = false,
         persistentDesktopBars: Bool = false, shelfProofAppRoot: URL? = nil, snapshotService: SnapshotService? = nil,
         separateSpaces: Bool = NSScreen.screensHaveSeparateSpaces, loginLaunchService: LoginLaunchService? = nil, globalShortcutService: ShelfGlobalShortcut? = nil) {
        snapshots = snapshotService ?? SnapshotService()
        self.stateDirectory = stateDirectory
        self.preparedDesktopBars = preparedDesktopBars || persistentDesktopBars
        self.persistentDesktopBars = persistentDesktopBars
        self.separateSpaces = separateSpaces
        // Own the lightweight query on the main thread independently of the AX
        // service, including its lazily resolved private symbols.
        let spaceAPI = PrivateWindowAPI()
        self.readActiveSpaces = readActiveSpaces ?? { spaceAPI.activeSpaceStates() }
        self.shelfProof = shelfProof
        shelf = ShelfPortal(directory: stateDirectory,proof: shelfProof,
                            catalogueProvider: shelfProof ? shelfProofAppRoot.map { ApplicationIndex(directory:stateDirectory,roots:[$0]) } : nil)
        journalURL = stateDirectory.appendingPathComponent("recovery.json")
        settings = Settings(suite: e2e ? "app.mactaskbar.e2e" : settingsSuite)
        snapshots.stageManagerProtection = settings.previewStageManagerProtection
        snapshots.smallQuality = settings.previewSmallQuality
        snapshots.cacheLifespan = settings.previewCacheLifespan
        snapshots.maximumCacheBytes = settings.previewCacheBudget.bytes
        rectangle = RectangleCompatibility(directory: stateDirectory,allowed: !e2e && settingsSuite == nil && !shelfProof)
        globalShortcut = globalShortcutService ?? ShelfGlobalShortcut(directory:stateDirectory,allowSystemOverride:!e2e && settingsSuite == nil && !shelfProof)
        loginLaunch = loginLaunchService ?? LoginLaunchService(allowed:!e2e && settingsSuite == nil && !shelfProof)
        if e2e { settings.defaults.removePersistentDomain(forName: "app.mactaskbar.e2e") }
        if let data = try? Data(contentsOf: orderURL), let saved = try? JSONDecoder().decode(TaskbarOrder.self,from: data) {
            windowOrder = saved
        }
    }
    func start(launchedAtLogin: Bool = false) {
        self.launchedAtLogin = launchedAtLogin
        appliedRenderingMode = settings.style.renderingMode
        appliedTheme = settings.theme
        appliedOverlayOpacity = settings.backgroundOpacity
        fileDragProbe.changed = { [weak self] in self?.updateMousePassthrough() }
        service.scanPublication.shouldDefer = { [weak self] in self?.shelf.presentationAnimating == true }
        shelf.onSettings = { [weak self] in self?.showSettings(page:.launchpad) }
        shelf.onManageCategories = { [weak self] group in
            guard let self else { return }
            self.showSettings(page:.launchpad); self.settingsWindow?.showCategoryManager(selecting:group)
        }
        shelf.onCategoriesChanged = { [weak self] in self?.settingsWindow?.updateStatus() }
        shelf.onVisibilityChange = { [weak self] in self?.globalGesture.updateVisible($0) }
        shelf.onPresenceChange = { [weak self] presence in
            guard let self else { return }
            guard !self.handlingSpaceChange else { return }
            if presence.occupiesTaskbar { self.cancelPreviewHover(); self.preview.hide() }
            self.updateFullscreenReveal(renderChanges: false); self.render()
        }
        shelf.configure(settings.shelfConfiguration,alignment: settings.alignment,appearance: settings.shelfAppearance,animation: settings.shelfAnimation,style: settings.style)
        shelf.start()
        displays = DisplayState.read()
        if !shelfProof {
            if let journal = RecoveryJournal.read(journalURL) { parked = Dictionary(uniqueKeysWithValues: journal.windows.map { ($0.identity,$0) }) }
            startWatchdog()
        }
        service.onInventoryEvent = { [weak self] event in self?.scheduleRefresh(event) }
        settings.changed = { [weak self] in
            guard let self else { return }
            self.configureOpeningShortcut()
            self.snapshots.stageManagerProtection = self.settings.previewStageManagerProtection
            self.snapshots.smallQuality = self.settings.previewSmallQuality
            self.snapshots.cacheLifespan = self.settings.previewCacheLifespan
            self.snapshots.maximumCacheBytes = self.settings.previewCacheBudget.bytes
            self.preview.fullSize.cancel()
            let modeChanged = self.appliedRenderingMode != self.settings.style.renderingMode
            let themeChanged = self.appliedTheme != self.settings.theme
            let overlayChanged = self.appliedOverlayOpacity != self.settings.backgroundOpacity
            self.appliedRenderingMode = self.settings.style.renderingMode
            self.appliedTheme = self.settings.theme
            self.appliedOverlayOpacity = self.settings.backgroundOpacity
            self.shelf.configure(self.settings.shelfConfiguration,alignment: self.settings.alignment,appearance: self.settings.shelfAppearance,animation: self.settings.shelfAnimation,style: self.settings.style)
            self.rectangle.refresh(self)
            self.settingsWindow?.updateStatus()
            self.workArea.configure(enabled: self.settings.keepTaskbarSpaceClear && !self.settings.autoHideTaskbar)
            self.scheduleRefresh()
            for id in Array(self.fullscreenReveal.keys) { self.fullscreenReveal[id]?.resetDwell() }
            self.updateFullscreenReveal(renderChanges: false)
            if modeChanged || themeChanged || overlayChanged {
                self.cancelPreviewHover(); self.preview.applyStyle(self.settings.style)
                // Update inactive desktops and retiring surfaces immediately too;
                // inventory/layout reconciliation may be deferred during motion.
                let bars = Array(self.panels.values) + Array(self.desktopPanelCache.panels.values)
                    + Array(self.desktopPanelCache.fullscreen.values) + self.desktopPanelCache.retiring
                for bar in bars {
                    bar.background.configure(self.settings.style)
                    (bar.buttons + [bar.shelfButton,bar.rescue]).forEach { $0.applyStyle(self.settings.style) }
                }
            } else { self.preview.hide() }
            self.render(); self.writeStatus()
        }
        loginLaunch.changed = { [weak self] in self?.writeStatus(); self?.settingsWindow?.updateStatus() }
        rectangle.changed = { [weak self] in self?.writeStatus(); self?.settingsWindow?.updateStatus() }
        createStatusItem()
        rebuildPanels()
        shelf.onGestureInterruption = { [weak self] in self?.globalGesture.invalidateSession() }
        globalGesture.progress = { [weak self] sample in self?.handleShelfGestureProgress(sample) }
        globalGesture.trigger = { [weak self] direction in self?.handleShelfGesture(direction) }
        globalGesture.changed = { [weak self] in self?.writeStatus(); self?.settingsWindow?.updateStatus() }
        globalShortcut.trigger = { [weak self] in self?.toggleShelfFromShortcut() }
        globalShortcut.changed = { [weak self] in self?.writeStatus(); self?.settingsWindow?.updateStatus() }
        configureOpeningShortcut()
        let mouseEvents: NSEvent.EventTypeMask = [.mouseMoved,.leftMouseDown,.rightMouseDown,.leftMouseDragged,.rightMouseDragged,.leftMouseUp,.rightMouseUp]
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseEvents) { [weak self] event in
            MainActor.assumeIsolated { self?.pointerDidMove(event: event.type) }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseEvents) { [weak self] event in
            MainActor.assumeIsolated { self?.pointerDidMove(event: event.type) }; return event
        }
        for (name,active) in [(NSMenu.didBeginTrackingNotification,true),(NSMenu.didEndTrackingNotification,false)] {
            tokens.append(NotificationCenter.default.addObserver(forName: name,object: nil,queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.trackingMenu = active; self?.pointerDidMove() }
            })
        }
        timer = Timer.scheduledTimer(withTimeInterval: 6, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        timer?.tolerance = 2
        startValidityChecks()
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification, NSWorkspace.didHideApplicationNotification] {
            tokens.append(workspace.addObserver(forName: name,object: nil,queue: .main) { [weak self] note in
                MainActor.assumeIsolated { self?.workspaceInventoryEvent(note) }
            })
        }
        tokens.append(workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,object: nil,queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.activeSpaceDidChange() }
        })
        tokens.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,object: nil,queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
            guard let self else { return }
            self.globalGesture.invalidateSession()
            if self.screenParametersDidChange(DisplayState.read()) {
                Task { await self.restoreWhenIdle(); self.refresh() }
            }
            }
        })
        for (sleep,wake) in [(NSWorkspace.willSleepNotification,NSWorkspace.didWakeNotification),
                             (NSWorkspace.screensDidSleepNotification,NSWorkspace.screensDidWakeNotification),
                             (NSWorkspace.sessionDidResignActiveNotification,NSWorkspace.sessionDidBecomeActiveNotification)] {
            tokens.append(workspace.addObserver(forName:sleep,object:nil,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.preview.hide(animated:false); self?.suspendOpeningInputs(sleep)
                }
            })
            tokens.append(workspace.addObserver(forName:wake,object:nil,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }; self.resumeOpeningInputs(sleep)
                    Task { await self.restoreWhenIdle(); self.refresh() }
                }
            })
        }
        refresh()
        if !parked.isEmpty { Task { await restoreAll(); refresh() } }
        if LaunchOrigin.shouldShowPermissionSettings(accessibility:AXIsProcessTrusted(),isolated:shelfProof,atLogin:launchedAtLogin) { showSettings(page:.general) }
    }
    private func startWatchdog() {
        guard let path = Bundle.main.executableURL else { return }
        let p = Process(); p.executableURL = path
        p.arguments = ["--watchdog",String(getpid()),"--state-dir",stateDirectory.path]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { notice = "Crash recovery could not start. Quit will still restore parked windows." }
    }
    func recordOpeningShortcut(_ recording: Bool) {
        shortcutRecording = recording; configureOpeningShortcut()
    }
    var canRetryOpeningShortcut: Bool {
        settings.shelfShortcutEnabled && !globalShortcut.registered && !openingInputsStopped && !openingInputSuspended && !shortcutRecording
    }
    func retryOpeningShortcut() { configureOpeningShortcut() }
    func suspendOpeningInputs(_ reason: Notification.Name) { openingInputSuspensions.insert(reason); configureOpeningShortcut() }
    func resumeOpeningInputs(_ reason: Notification.Name) { openingInputSuspensions.remove(reason); configureOpeningShortcut() }
    func stopOpeningInputs() { openingInputsStopped = true; shortcutRecording = false; globalShortcut.stop(); globalGesture.stop() }
    func resumeOpeningInputs() { openingInputsStopped = false; configureOpeningShortcut() }
    var canRetryOpeningGesture: Bool { settings.shelfGestureEnabled && !openingInputsStopped && !openingInputSuspended && !shortcutRecording }
    func retryOpeningGesture() { guard canRetryOpeningGesture else { return }; globalGesture.stop(); configureOpeningShortcut() }
    private func configureOpeningShortcut() {
        globalGesture.configure(enabled:settings.shelfGestureEnabled && !openingInputsStopped,paused:openingInputSuspended || shortcutRecording)
        if openingInputsStopped { globalShortcut.stop() }
        else if openingInputSuspended { globalShortcut.pause() }
        else if shortcutRecording { globalShortcut.pauseForRecording() }
        else { globalShortcut.configure(enabled:settings.shelfShortcutEnabled,shortcut:settings.shelfShortcut) }
    }
    private func toggleShelfFromShortcut() {
        guard !openingInputSuspended, !shortcutRecording else { return }
        if shelf.intent.wantsVisible { shelf.dismiss(.escape); return }
        let point = NSEvent.mouseLocation
        guard let display = displays.first(where:{ $0.geometry.frame.contains(point) }) ?? displays.first,
              let bar = panels[display.geometry.id] else { return }
        shelf.toggleFromShortcut(at:screenRect(bar.shelfButton),on:display.screen,style:settings.style)
    }
    private func handleShelfGestureProgress(_ sample:ShelfPinchSnapshot) {
        if sample.phase == .cancelled { shelf.cancelGesture(sample.token); return }
        guard !openingInputsStopped, !openingInputSuspended, !shortcutRecording else { return }
        let point=NSEvent.mouseLocation
        guard let display=displays.first(where:{ $0.geometry.frame.contains(point) }) ?? displays.first,
              let bar=panels[display.geometry.id] else { return }
        shelf.trackGesture(sample,at:screenRect(bar.shelfButton),on:display.screen,style:settings.style)
    }
    private func handleShelfGesture(_ direction: ShelfPinchDirection) {
        guard !openingInputsStopped, !openingInputSuspended, !shortcutRecording else { return }
        if direction == .inward, !shelf.intent.wantsVisible { toggleShelfFromShortcut() }
        else if direction == .outward, shelf.intent.wantsVisible { shelf.dismiss(.escape) }
    }
    func activeSpaceDidChange() {
        globalGesture.invalidateSession()
        preview.fullSize.cancel(animated:false)
        handlingSpaceChange = true
        defer { handlingSpaceChange = false }
        desktopPanelCache.cancelPreparation()
        DesktopTimingTrace.record("notification.begin",revision: spaceRevision+1)
        let start = ProcessInfo.processInfo.systemUptime
        spaceRevision &+= 1
        workArea.cancel()
        cancelPreviewHover(); preview.hide()
        let latest = readActiveSpaces()
        let queried = ProcessInfo.processInfo.systemUptime
        DesktopTimingTrace.record("notification.queried",revision: spaceRevision)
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
        DesktopTimingTrace.record("notification.rendered",revision: spaceRevision)
        lastSpaceTransition = ["revision": spaceRevision,"changed": changed,
            "queryMilliseconds": (queried-start)*1000,
            "cachedRenderMilliseconds": (rendered-queried)*1000,
            "notificationToRenderMilliseconds": (rendered-start)*1000,
            "scanWasInFlight": scanInFlight]
        // Cached arrivals do not wait for reconciliation. An unconfirmed empty
        // destination requests discovery immediately instead of adding a debounce.
        scheduleRefresh()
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
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if let filter = service.onlyPID, app?.processIdentifier != filter { return }
        let pid = app?.processIdentifier
        if let target = preview.fullSize.identity {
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
                service.forgetObserver(app.processIdentifier)
                retireApplication(app.processIdentifier)
            }
        default: kind = .state
        }
        scheduleRefresh(.init(kind,pid: pid))
    }
    func startValidityChecks() {
        validityTimer?.invalidate()
        validityTimer = Timer.scheduledTimer(withTimeInterval: 0.2,repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.globalGesture.checkPermission()
                guard !self.busy, !self.shelf.presentationAnimating, AXIsProcessTrusted() else { return }
                let visible = self.displays.isEmpty && self.service.onlyPID != nil ? self.windows :
                    self.displays.flatMap { self.windows(on: $0) }
                self.service.checkValidity(Array(Set(visible.map(\.identity))))
            }
        }
        validityTimer?.tolerance = 0.03
    }
    func stopInventoryRefresh() {
        widthUpdate?.cancel(); widthUpdate = nil
        preview.hide(animated:false)
        fileDragProbe.reset(); fileDragProbe.changed = nil
        inventoryStopped = true; inventoryRevision &+= 1
        service.scanPublication.stop(); motionWork.stop(); scanInFlight = false
        timer?.invalidate(); validityTimer?.invalidate()
        debounce?.cancel(); fullscreenFollowup?.cancel(); admissionFollowup?.cancel()
        service.onInventoryEvent = nil; service.resetObservers(); service.stopContentChecks()
    }
    func retireApplication(_ pid: Int32) {
        inventoryRevision &+= 1
        guard !busy else {
            RefreshDiagnostics.shared.record("exit.deferred-for-action",fields: ["pid":pid]); return
        }
        let removed = Set(windows.filter { $0.identity.pid == pid }.map(\.identity))
        guard !removed.isEmpty else { return }
        let started = ProcessInfo.processInfo.systemUptime
        var result = WindowScan(windows: windows.filter { $0.identity.pid != pid },successfulPIDs: [],
            runningPIDs: Set(windows.map(\.identity.pid)).subtracting([pid]),activeSpaces: activeSpaces,
            confirmedClosed: removed,serverWindowIDs: nil,fullscreenSurfaces: nil,frontPID: nil,presentingPID: nil)
        result.appIcons = appIcons.filter { $0.key.pid != pid }
        result.lifecycleOnly = true
        _ = acceptScan(result,spaceRevision: spaceRevision)
        RefreshDiagnostics.shared.record("exit.published",fields: ["pid":pid,"removed":removed.count],
                                         elapsed: ProcessInfo.processInfo.systemUptime-started)
    }
    func scheduleRefresh(_ event: InventoryEvent = .init(.manual)) {
        guard !inventoryStopped else { return }
        workArea.cancel()
        let now = ProcessInfo.processInfo.systemUptime
        refreshSchedule.enqueue(event,now: now,immediate: inventoryRefreshDelay == 0)
        RefreshDiagnostics.shared.record("event.\(event.kind.rawValue)",fields: ["pid":event.pid ?? 0])
        armRefresh()
    }
    private func armRefresh() {
        debounce?.cancel()
        debounce = nil
        guard !inventoryStopped, !scanInFlight, let deadline = refreshSchedule.deadline else { return }
        let item = DispatchWorkItem { [weak self] in self?.refresh() }
        let delay = max(0,deadline-ProcessInfo.processInfo.systemUptime)
        DesktopTimingTrace.record(delay == 0 ? "scan.urgent-scheduled" : "scan.scheduled",revision: spaceRevision)
        debounce = item; DispatchQueue.main.asyncAfter(deadline: .now()+delay,execute: item)
    }
    func refresh(fullscreenCheck: Bool = false) {
        guard !inventoryStopped else { return }
        let requiresFullscreenCheck = fullscreenCheck || deferredFullscreenCheck
        if motionWork.deferIfNeeded(.refresh,{ [weak self] in self?.refresh() }) {
            deferredFullscreenCheck = requiresFullscreenCheck
            return
        }
        deferredFullscreenCheck = false
        loginLaunch.refresh()
        rectangle.refresh(self)
        settingsWindow?.updateStatus()
        guard AXIsProcessTrusted() else {
            service.resetObservers()
            fullscreenDetector.reset(); fullscreenFollowup?.cancel(); updateFullscreenReveal(renderChanges: false); render(); writeStatus(); return
        }
        if scanInFlight {
            refreshSchedule.enqueue(.init(.calibration),now: ProcessInfo.processInfo.systemUptime)
            return
        }
        debounce?.cancel(); debounce = nil
        let started = ProcessInfo.processInfo.systemUptime
        if refreshSchedule.isEmpty { refreshSchedule.enqueue(.init(.calibration),now: started) }
        let batch = refreshSchedule.begin()
        let events = batch?.events ?? []
        let scoped = !events.isEmpty && events.allSatisfy { $0.pid != nil &&
            ![InventoryEvent.Kind.manual,.calibration,.space].contains($0.kind) }
        let requestedPIDs: Set<Int32>? = scoped ? Set(events.compactMap(\.pid)) : nil
        RefreshDiagnostics.shared.record("scan.started",fields: ["eventCount":batch?.eventCount ?? 0,
            "deadline":batch?.deadline ?? started],elapsed: started-(batch?.firstPendingAt ?? started))
        scanInFlight = true
        let revision = spaceRevision
        let inventory = inventoryRevision
        let feedback = focusFeedbackRevision
        DesktopTimingTrace.record("scan.begin",revision: revision)
        service.scan(pids: requestedPIDs) { [weak self] result in
            guard let self else { return }
            self.scanInFlight = false; self.scanCount += 1
            let commit = ProcessInfo.processInfo.systemUptime
            let accepted = self.acceptScan(result,spaceRevision: revision,fullscreenCheck: requiresFullscreenCheck,inventoryRevision: inventory,feedbackRevision: feedback)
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
    func acceptScan(_ result: WindowScan, spaceRevision revision: UInt64, fullscreenCheck: Bool = false,
                    inventoryRevision: UInt64? = nil, feedbackRevision: Int? = nil) -> Bool {
        // The scan may contain focus, geometry and fullscreen evidence from the
        // previous Space. Reject it as a whole before any state or window actions.
        guard revision == spaceRevision else { return false }
        if let inventoryRevision, inventoryRevision != self.inventoryRevision { return false }
        let result = result.normalized()
        let previousByIdentity = Dictionary(uniqueKeysWithValues: windows.map { ($0.identity,$0) })
        DesktopTimingTrace.record("scan.accepted",revision: revision)
        if let catalog = result.desktopSpaces {
            for display in displays {
                if let ids = display.spaceValue(in: catalog,separateSpaces: separateSpaces) {
                    desktopPanelCache.desktops[display.geometry.id] = ids
                }
            }
        }
        appIcons.merge(result.appIcons,uniquingKeysWith: { _,new in new })
        let appsByPID = Dictionary(grouping: result.appIcons.keys,by: \.pid)
        appIcons = appIcons.filter { key,_ in result.runningPIDs.contains(key.pid) &&
            (appsByPID[key.pid]?.contains(key) ?? true) }
        let incoming = Dictionary(uniqueKeysWithValues: result.windows.map { ($0.identity,$0) })
        let incomingNative = Set(result.windows.map { NativeWindowKey($0.identity) })
        var next: [TrackedWindow] = []
        for old in windows {
            if let generation = result.processLaunches[old.identity.pid], generation != old.identity.launched {
                missing[old.identity] = nil
                if old.identity.launched > 0 { parked[old.identity] = nil }
                continue
            }
            if result.confirmedClosed.contains(old.identity) { parked[old.identity] = nil; continue }
            if result.excludedCandidates[old.identity] != nil {
                // Semantic exclusion is NOT closure. Recovery still owns parked records.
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
                // two actionable entries or transfer recovery data across PIDs.
                missing[old.identity] = nil
                if old.identity.launched > 0 { parked[old.identity] = nil }
            } else if result.runningPIDs.contains(old.identity.pid) {
                if result.serverWindowIDs?.contains(old.identity.windowID) != false {
                    var retained = old; retained.focused = false
                    next.append(retained); continue
                }
                if result.successfulPIDs.contains(old.identity.pid) { missing[old.identity,default: 0] += 1 }
                if parked[old.identity] != nil || missing[old.identity,default: 0] < 2 {
                    var retained = old; retained.focused = false
                    next.append(retained)
                }
            } else { parked[old.identity] = nil }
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
        itemWidths.retain(Set(next.map(\.token)))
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
                let now = focusFeedbackClock()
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
                let owner = parked[window.identity]?.displayID ?? Geometry.owner(of: window.frame,displays: displays.map(\.geometry))?.id
                let membershipDiscovered = previousByIdentity[window.identity]?.spaces.isEmpty == true &&
                    nextByIdentity[window.identity]?.spaces.isEmpty == false
                return (pids.contains(window.identity.pid) || membershipDiscovered) && owner == display.geometry.id &&
                    SpaceFilter.includes(windowSpaces: window.spaces,activeSpace: activeSpace(for: display),allSpaces: settings.allSpaces)
            } ? display.geometry.id : nil
        })
        defer { deferredDiscoveryUpdates.removeAll() }
        if result.fullscreenSurfaces != nil {
            for display in displays {
                if let space = activeSpace(for: display), desktopPanelCache.desktops[display.geometry.id]?.contains(space) == true {
                    desktopPanelCache.confirmed.insert(DesktopPanelKey(display: display.geometry.id,space: space))
                }
            }
        }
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
            let destination = preparedDesktopBars ? desktopPanelCache.panels[.init(display: id,space: space)] : panels[id]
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
            let work = DispatchWorkItem { [weak self] in self?.refresh(fullscreenCheck: true) }
            fullscreenFollowup = work
            DispatchQueue.main.asyncAfter(deadline: .now()+delay,execute: work)
        }
        if !result.lifecycleOnly { workArea.schedule(self,freshWindows: result.windows) }
        if !busy {
            // A user's manual move out of the corner takes precedence over the recovery record.
            for window in next {
                if let p = parked[window.identity], !Geometry.approximatelyEqual(window.frame,p.parked),
                   !Geometry.isSafelyParked(window.frame,owner: p.displayID,displays: displays.map(\.geometry)) {
                    parked[window.identity] = nil
                }
            }
            journalWriter.submit(recoveryJournal)
        }
        if let id = preview.fullSize.identity, !next.contains(where:{ $0.identity == id }) { preview.fullSize.cancel() }
        snapshots.updateWindowStates(next)
        snapshots.retain(Set(next.map(\.identity)).union(parked.keys))
        if !fullscreenCheck || inventoryChanged || oldHiddenDisplays != fullscreenHiddenDisplays || oldSpaceTransitions != pendingSpaceTransitions {
            render()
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
        admissionFollowup?.cancel(); admissionFollowup = nil
        if result.needsAdmissionFollowup {
            let work = DispatchWorkItem { [weak self] in self?.refresh() }
            admissionFollowup = work
            DispatchQueue.main.asyncAfter(deadline: .now()+0.15,execute: work)
        }
        return true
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
                eligible: !w.appHidden && !w.minimized && parked[w.identity] == nil && onActiveSpace)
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
            let p = parked[window.identity]
            let owner = p?.displayID ?? Geometry.owner(of: window.frame,displays: displays.map(\.geometry))?.id
            return owner == display.geometry.id && SpaceFilter.includes(windowSpaces: p?.spaces ?? window.spaces,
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
    func reorder(_ source: TaskButton, on panel: BarPanel, at x: CGFloat, commit: Bool) -> CGFloat? {
        guard let item = source.draggedItem, reorderDisplayID == panel.displayID,
              panel.targetPresented, !panel.isSliding else { return nil }
        let slots = panel.buttons.compactMap { button -> TaskbarOrderSlot? in
            guard let item = button.reorderItem else { return nil }
            return TaskbarOrderSlot(item: item,minX: button.frame.minX,maxX: button.frame.maxX)
        }
        guard let destination = TaskbarReorder.destination(source: item,x: x,slots: slots,groupByApp: settings.groupItemsByApp) else { return nil }
        source.showGroupReorderPreview(settings.groupItemsByApp && destination.target.app != item.app)
        var updated = windowOrder
        guard updated.move(item,to: destination.target,groupByApp: settings.groupItemsByApp) else { return nil }
        if commit {
            var origins = Dictionary(uniqueKeysWithValues: panels.map { id,bar in
                (id,Dictionary(uniqueKeysWithValues: bar.buttons.map { ($0.accessibilityIdentifier(),$0.frame) }))
            })
            if let offset = source.reorderPreviewOffset() {
                let movingApp = settings.groupItemsByApp && destination.target.app != item.app
                for button in panel.buttons {
                    guard let member = button.reorderItem, member.app == item.app,
                          movingApp || member.windows.contains(where: { item.windows.contains($0) }) else { continue }
                    // Land from the actual drag image, while displaced neighbors
                    // slide from their old slots. All app members move in sync.
                    origins[panel.displayID]?[button.accessibilityIdentifier()] = button.frame.offsetBy(dx: offset.x,dy: offset.y)
                }
            }
            windowOrder = updated; persistWindowOrder()
            // Finish AppKit's drop before replacing/repositioning its views.
            DispatchQueue.main.async { [weak self] in self?.render(reorderFrom: origins); self?.writeStatus() }
        }
        return destination.markerX
    }
    func makePanel(display: DisplayState) -> BarPanel {
        let p = BarPanel(display: display,separateSpaces: separateSpaces)
        p.background.contextMenuProvider = { [weak self] in self?.taskbarContextMenu() }
        p.background.reorderDestination = { [weak self,weak p] source,x,commit in
            guard let self, let p else { return nil }
            return self.reorder(source,on: p,at: x,commit: commit)
        }
        p.presentationSettled = { [weak self] in
            self?.updateMousePassthrough(); self?.writeStatus(); self?.scheduleDesktopPreparation()
        }
        p.shelfButton.enter = { [weak self] in self?.reconcilePreviewHover() }
        p.shelfButton.clicked = { [weak self,weak p] in
            guard let self, let p,
                  let current = self.displays.first(where: { $0.geometry.id == p.displayID && $0.uuid == p.displayUUID }) else { return }
            self.shelf.toggle(at: self.screenRect(p.shelfButton),on: current.screen,style: self.settings.style)
        }
        p.rescue.clicked = { [weak self] in Task { await self?.restoreAll(); self?.refresh() } }
        return p
    }
    /// Dock/menu-bar work-area changes do not invalidate desktop surfaces.
    /// Return whether parked-window geometry needs reconciliation.
    @discardableResult func screenParametersDidChange(_ latest: [DisplayState]) -> Bool {
        let geometryChanged = displays.count != latest.count || displays.contains { old in
            !latest.contains { $0.uuid == old.uuid && $0.geometry == old.geometry }
        }
        displays = latest // Refresh NSScreen references even when only visibleFrame changed.
        if geometryChanged {
            preview.hide()
            rebuildPanels()
        }
        if let id = shelf.displayID, let display = latest.first(where: { $0.geometry.id == id }) {
            shelf.updateVisibleFrame(on: display.screen)
        }
        scheduleRefresh() // Coalesces work-area updates without hiding any panel.
        return geometryChanged
    }

    func rebuildPanels() {
        // Reconcile in place. Resolution/scale changes do not require a new
        // NSPanel, and adding a monitor must not blank the surviving monitors.
        let valid = Dictionary(uniqueKeysWithValues: displays.map { ($0.geometry.id,$0.uuid) })
        func survives(_ panel: BarPanel) -> Bool { valid[panel.displayID] == panel.displayUUID }
        let cache = desktopPanelCache
        cache.cancelPreparation()
        for (key,panel) in cache.panels where !survives(panel) {
            panel.stopPresentation(); cache.panels[key] = nil
            cache.contents[key] = nil; cache.publicationAttempts[key] = nil; cache.confirmed.remove(key)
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
            panel.configureFrame(display: display,height: settings.style.metrics.barHeight)
        }
        updateFullscreenReveal(renderChanges: false)
        render()
    }
    func canPrepareDesktopPanels() -> Bool {
        guard !handlingSpaceChange, !shelf.occupied, reorderDisplayID == nil, !trackingMenu,
              !panels.values.contains(where: { $0.desktopArrivalPending || $0.isSliding }) else { return false }
        let latest = readActiveSpaces()
        return displays.allSatisfy { display in
            guard let state = display.spaceValue(in: latest,separateSpaces: separateSpaces) else { return false }
            return state.id == activeSpace(for: display) && state.kind != .unknown
        }
    }
    func render(reorderFrom: [UInt32:[String:NSRect]] = [:], only displayIDs: Set<UInt32>? = nil) {
        // A single full reconciliation supersedes partial maintenance updates.
        // Pointer/Space routing is outside this gate and remains immediate.
        if !handlingSpaceChange && motionWork.deferIfNeeded(.render,{ [weak self] in self?.render() }) { return }
        if persistentDesktopBars && settings.autoHideTaskbar {
            // Applying auto-hide also hides the inactive desktops immediately.
            for panel in desktopPanelCache.panels.values where panel.keepsDesktopSurfaceVisible {
                panel.keepsDesktopSurfaceVisible = false; panel.keepsDesktopSurfaceReady = false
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
            if preparedDesktopBars, let space = activeSpace(for: display),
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
        settingsWindow?.updateStatus()
        scheduleDesktopPreparation()
    }
    func renderPanel(_ panel: BarPanel, on display: DisplayState, space: UInt64?,
                     preparing: Bool = false, leavingFullscreen: Bool = false,
                     reorderFrom: [String:NSRect]? = nil) {
        let style = settings.style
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
        if preparedDesktopBars && !preparing && panel.fullscreenActive &&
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
        let previousPositions = panel.layoutPositions()
        let previousAppearance = panel.contentAppearance()
        let nextSpace = space
        let spaceChanged = panel.renderedSpace != nil && nextSpace != nil && panel.renderedSpace != nextSpace
        defer { if let nextSpace { panel.renderedSpace = nextSpace } }
        let canAnimate = panel.isVisible && panel.alphaValue == 1 &&
            panel.targetPresented && !panel.isSliding && !panel.desktopArrivalPending && reorderDisplayID == nil
        let discoveryUpdate = preparing || spaceChanged || desktopDiscoveryPending.contains(display.geometry.id) ||
            deferredDiscoveryUpdates.contains(display.geometry.id)
        let animateCenter = settings.alignment == .center && canAnimate && !discoveryUpdate
        if spaceChanged && !fullscreen && !panel.fullscreenActive { panel.prepareDesktopChange() }
        panel.configureFrame(display: display,height: metrics.barHeight)
        let current = taskbarWindows(on: display,space: space)
        if !preparing && shouldHideBar(on: display.geometry.id) {
            if hoverDisplayID == display.geometry.id { cancelPreviewHover(); hoverDisplayID = nil }
            preview.hide(on: display.geometry.id)
            panel.setPresented(false,fadeOut: enteringFullscreen); return
        }
        if !persistentDesktopBars && !preparing && panel.desktopArrivalPending && current.isEmpty &&
            pendingSpaceTransitions[display.geometry.id] == .desktop {
            // A newly visited desktop may not have entered the retained
            // inventory yet. Do not show a launcher-only placeholder.
            // A fresh scan releases this even for a truly empty desktop.
            DesktopTimingTrace.record("arrival.awaiting-inventory",panel: panel,revision: spaceRevision)
            return
        }
        panel.background.configure(style)
        // Keep controls alive across inventory refreshes so a scan cannot discard
        // the button between mouse-down and mouse-up (or cancel its hover).
        let previous = panel.buttons
        let reusable = Dictionary(uniqueKeysWithValues: previous.compactMap { b -> (String,TaskButton)? in
            let key = b.accessibilityIdentifier(); return key.isEmpty ? nil : (key,b)
        })
        panel.buttons.removeAll()
        let buttonY = metrics.controlY, buttonHeight = metrics.controlHeight, gap = metrics.spacing
        panel.shelfButton.frame = NSRect(x: metrics.leadingInset,y: buttonY,width: buttonHeight,height: buttonHeight)
        panel.shelfButton.selected = !preparing && shelf.occupied && shelf.displayID == display.geometry.id
        let shelfSpace = buttonHeight+gap
        panel.rescue.frame = NSRect(x: panel.frame.width-metrics.rescueInset,y: buttonY,width: buttonHeight,height: buttonHeight)
        panel.rescue.isHidden = parked.isEmpty
        let natural = adaptiveWidths(for:current)
        let layout = LayoutEngine.layout(current.map { LayoutItem(app: $0.bundleID,windows: [$0.token]) },
            available: max(0,panel.frame.width-metrics.trailingSpace(hasRescue: !parked.isEmpty)-shelfSpace)/scale,
            previousGroups: panel.groups,spacing: gap/scale,buttonWidth: settings.buttonWidth,
            groupByApp: settings.groupItemsByApp,mergeMode: settings.mergeMode,
            preferredWidths:natural.windows,groupWidths:natural.groups)
        panel.groups = layout.collapsedApps
        var x = metrics.leadingInset+shelfSpace
        for (i,item) in layout.items.enumerated() {
            let members = item.windows.compactMap { token in current.first { $0.token == token } }
            guard let window = members.first else { continue }
            let merged = layout.collapsedApps.contains(window.bundleID)
            let key = !merged ? "window-\(window.identity.windowID)" : "group-\(window.bundleID)"
            let b = reusable[key] ?? TaskButton(); b.frame = NSRect(x: x,y: buttonY,width: layout.widths[i]*scale,height: buttonHeight)
            b.icon = appIcons[TaskbarAppIdentity(window.identity)]
            b.text = merged ? window.appName : (window.title.isEmpty ? window.appName : window.title); b.count = members.count
            b.isMergedApp = merged
            b.compactContent = merged ? !settings.showMergedAppName : layout.compact
            b.reorderItem = item
            b.groupsReorderPreview = settings.groupItemsByApp
            b.reorderStarted = { [weak self] in
                guard let self else { return }
                self.reorderDisplayID = display.geometry.id
                self.cancelPreviewHover(); self.preview.hide()
                self.updateMousePassthrough()
            }
            b.reorderEnded = { [weak self] in
                guard let self else { return }
                self.reorderDisplayID = nil
                self.panels.values.forEach { $0.background.clearReorderMarker() }
                self.updateMousePassthrough()
            }
            b.selected = selectedForFeedback(members)
            b.parked = parkedForFeedback(members)
            b.setAccessibilityLabel(members.count > 1 ? "\(window.appName), \(members.count) windows" : "\(window.appName): \(b.text)")
            b.setAccessibilityIdentifier(key)
            b.toolTip = members.count > 1 ? "\(members.count) \(window.appName) windows" : b.text
            b.clicked = { [weak self,weak b] in
                guard let self, let b else { return }
                if members.count > 1 { self.showPreview(members,button: b,display: display) }
                else { self.suppressPreviewUntilPointerLeaves(button: b,displayID: display.geometry.id); self.activateFromCapsule(window) }
            }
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
            b.fileDragActivate = members.count == 1 ? { [weak self] in
                guard let self, !self.shouldHideBar(on: display.geometry.id),
                      let target = self.windows.first(where: { $0.identity == window.identity }) else { return }
                self.preview.hide(); self.activate(target)
            } : nil
            b.context = { [weak self] in self?.contextMenu(window) ?? NSMenu() }
            if b.superview == nil { panel.background.controls.addSubview(b) }
            b.needsDisplay = true; panel.buttons.append(b); x += layout.widths[i]*scale+gap
        }
        if !layout.overflow.isEmpty {
            let b = reusable["overflow"] ?? TaskButton(); b.setAccessibilityIdentifier("overflow")
            b.frame = NSRect(x: x,y: buttonY,width: 36*scale,height: buttonHeight)
            b.icon = b.icon ?? NSImage(systemSymbolName: "ellipsis",accessibilityDescription: "More windows")
            b.setAccessibilityLabel("More windows")
            let ids = Set(layout.overflow.flatMap(\.windows)); let overflowWindows = current.filter { ids.contains($0.token) }
            b.clicked = { [weak self,weak b] in guard let self, let b else { return }; self.showPreview(overflowWindows,button: b,display: display) }
            if b.superview == nil { panel.background.controls.addSubview(b) }; panel.buttons.append(b)
        }
        if current.isEmpty && !AXIsProcessTrusted() {
            let b = reusable["empty"] ?? TaskButton(); b.setAccessibilityIdentifier("empty")
            b.icon = b.icon ?? NSImage(systemSymbolName: "hand.raised",accessibilityDescription: nil)
            b.text = "Allow \(WindowControlPermission.name) to show your windows"
            b.frame = NSRect(x: metrics.leadingInset+shelfSpace,y: buttonY,
                width: min(TaskButton.titleWidth(b.text)*scale,settings.buttonWidth*scale,max(0,panel.frame.width-metrics.trailingSpace(hasRescue: !parked.isEmpty)-shelfSpace)),height: buttonHeight)
            b.clicked = { [weak self] in self?.showSettings() }
            if b.superview == nil { panel.background.controls.addSubview(b) }; panel.buttons.append(b)
        }
        let aligned = [panel.shelfButton] + panel.buttons
        if let first = aligned.first, let last = aligned.last {
            let contentWidth = last.frame.maxX-first.frame.minX
            let trailing = metrics.trailingInset(hasRescue: !parked.isEmpty)
            let origin = settings.alignment.origin(contentWidth: contentWidth,panelWidth: panel.frame.width,
                                                  leading: metrics.leadingInset,trailing: trailing)
            let offset = origin-first.frame.minX
            for button in aligned { button.frame.origin.x += offset }
        }
        if !preparing { shelf.updateAnchor(screenRect(panel.shelfButton),on: display.geometry.id) }
        (panel.buttons + [panel.shelfButton,panel.rescue]).forEach { $0.applyStyle(style) }
        if canAnimate && !discoveryUpdate && !spaceChanged && settings.itemWidthMode == .adaptive {
            for button in panel.buttons {
                if let old = previousPositions[button.accessibilityIdentifier()] { button.animateCapsuleWidth(from:old.target.width) }
            }
        }
        previous.filter { old in !panel.buttons.contains { $0 === old } }.forEach { $0.removeFromSuperview() }
        DesktopTimingTrace.record("layout.ready",panel: panel,revision: spaceRevision)
        if !nativeFullscreen { panel.desktopPresentationSpace = nextSpace }
        // Custom fullscreen lives in an ordinary desktop. Its own panel can be
        // revealed there without borrowing the native overlay's all-Spaces flags.
        panel.configureFullscreenAccess(fullscreen && nativeFullscreen)
        // Artwork replacements fade even if they arrive in a later scan. A new
        // local item is not an artwork replacement and retains its normal motion.
        let fadeContent = canAnimate && !spaceChanged && !panel.desktopArrivalPending && !fullscreen && !leavingFullscreen &&
            (discoveryUpdate || panel.hasArtworkReplacement(since: previousAppearance))
        if fadeContent { panel.animateContentUpdate(from: previousAppearance) }
        if preparedDesktopBars && !preparing && !fullscreen && !leavingFullscreen &&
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
            DesktopTimingTrace.record("cache.prepared",panel: panel,revision: spaceRevision)
            return
        }
        if leavingFullscreen { panel.setPresented(false,animated: false) }
        panel.setPresented(true,animated: !panel.desktopArrivalPending)
        if let frames = reorderFrom { panel.animateReorder(from: frames) }
        else if animateCenter && !fadeContent { panel.animateCenteredLayout(from: previousPositions) }
    }
    func shouldHideBar(on display: UInt32) -> Bool {
        if shelf.occupied && shelf.displayID == display { return false }
        return (settings.autoHideTaskbar || fullscreenHiddenDisplays.contains(display)) && fullscreenReveal[display]?.revealed != true
    }
    func pointerDidMove(event: NSEvent.EventType? = nil) {
        preview.pointerEvent(event,at:previewPointerLocation())
        fileDragProbe.observe(event:event,pressed:NSEvent.pressedMouseButtons != 0,internalDrag:reorderDisplayID != nil)
        updatePreviewHoverSuppression(at: previewPointerLocation())
        if workArea.pointerChanged(down: NSEvent.pressedMouseButtons != 0) { scheduleRefresh() }
        updateFullscreenReveal()
        preview.updateMousePassthrough(at: NSEvent.mouseLocation)
        preview.reconcileFullSizeHover()
        updateMousePassthrough()
        reconcilePreviewHover()
    }
    func updateFullscreenReveal(renderChanges: Bool = true) {
        let hidden = settings.autoHideTaskbar ? Set(displays.map { $0.geometry.id }) : fullscreenHiddenDisplays
        if hidden.isEmpty { fullscreenPointerTimer?.invalidate(); fullscreenPointerTimer = nil }
        else if fullscreenPointerTimer == nil {
            // Pointer dwell sampling does no AX scans and runs only while auto-hide is active.
            let timer = Timer(timeInterval: 0.05,repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pointerDidMove() }
            }
            fullscreenPointerTimer = timer; RunLoop.main.add(timer,forMode: .common)
        }
        let point = NSEvent.mouseLocation, now = ProcessInfo.processInfo.systemUptime
        var changed = false
        for display in displays {
            let id = display.geometry.id, frame = display.screen.frame
            let atEdge = point.x >= frame.minX && point.x < frame.maxX && point.y >= frame.minY && point.y <= frame.minY+2
            let barFrame = NSRect(x: frame.minX,y: frame.minY,width: frame.width,height: settings.style.metrics.barHeight)
            var state = fullscreenReveal[id] ?? FullscreenReveal()
            let previous = state.revealed
            let interacting = (shelf.occupied && shelf.displayID == id) || barFrame.contains(point) || preview.containsInteraction(at: point,on: id) ||
                (state.revealed && (trackingMenu || NSEvent.pressedMouseButtons != 0))
            state.update(autoHide: hidden.contains(id),atEdge: atEdge,interacting: interacting,
                         keepVisibleOnActivation: settings.autoHideTaskbar && !fullscreenHiddenDisplays.contains(id),
                         now: now,delay: settings.fullscreenRevealDelay)
            fullscreenReveal[id] = state
            changed = changed || previous != state.revealed
        }
        if changed && renderChanges { render(); writeStatus() }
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
        let controls = panels.values.flatMap { $0.buttons + [$0.shelfButton,$0.rescue] }
        if !pressed { controls.forEach { $0.endFileDrag() } }
        if pressed {
            guard !controls.contains(where: { $0.isHighlighted }),
                  fileDragProbe.containsFiles else { return }
        }
        let point = NSEvent.mouseLocation
        for panel in panels.values {
            let ignores = pendingSpaceTransitions[panel.displayID] == .unknown || panel.desktopArrivalPending || !panel.targetPresented || panel.isSliding ||
                (!panel.isSettlingLayout && settings.floatingCapsules && !panel.containsControl(at: point))
            if panel.ignoresMouseEvents != ignores { panel.ignoresMouseEvents = ignores }
        }
    }
    func screenRect(_ view: NSView) -> NSRect { view.window?.convertToScreen(view.convert(view.bounds,to: nil)) ?? .zero }
    func anchor(for window: TrackedWindow) -> NSRect {
        let record = parked[window.identity]
        let geometry = displays.map(\.geometry)
        let preferred = record?.displayID ?? Geometry.owner(of: window.frame,displays: geometry)?.id
        let fallback = Geometry.owner(of: record?.original ?? window.frame,displays: geometry)?.id
        let display = displays.first { $0.geometry.id == preferred } ??
            displays.first { $0.geometry.id == fallback } ?? displays.first
        guard let display, let panel = panels[display.geometry.id] else {
            return NSRect(x: display?.screen.frame.minX ?? 0,y: display?.screen.frame.minY ?? 0,width: 32,height: 32)
        }
        let button = panel.buttons.first { $0.accessibilityIdentifier() == "window-\(window.identity.windowID)" } ??
            panel.buttons.first { $0.accessibilityIdentifier() == "group-\(window.bundleID)" }
        return screenRect(button ?? panel.shelfButton)
    }
    func cancelPreviewHover() {
        previewHoverButton = nil; previewHoverWindows = []
        hover?.cancel(); hover = nil
        previewWarmup?.cancel(); previewWarmup = nil
        preview.cancelPreparation()
        previewHoverRevision &+= 1
    }
    func suppressPreviewUntilPointerLeaves(button: TaskButton,displayID: UInt32) {
        cancelPreviewHover()
        suppressedPreviewCapsule = (displayID,button.accessibilityIdentifier())
        preview.hide()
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
        return suppressedPreviewCapsule?.displayID == displayID &&
            suppressedPreviewCapsule?.key == button.accessibilityIdentifier()
    }
    func leaveHoverPreview(button: TaskButton) {
        let point = previewPointerLocation()
        // AppKit can deliver A's exit after B's enter, or rebuild tracking areas
        // under a stationary pointer. Neither should cancel B's first frame.
        if previewHoverButton === button && !screenRect(button).contains(point) { cancelPreviewHover() }
        updatePreviewHoverSuppression(at:point)
        schedulePreviewDismiss()
    }
    @discardableResult func dismissPreviewOverAppPanel(at point: NSPoint) -> Bool {
        // The launcher is an explicit destination, not part of the corridor
        // that lets the pointer travel from a capsule into its preview.
        let overLauncher = panels.values.contains { panel in
            panel.isVisible && panel.targetPresented && !panel.isSliding && !panel.desktopArrivalPending &&
                !panel.shelfButton.isHidden && screenRect(panel.shelfButton).contains(point)
        }
        guard overLauncher else { return false }
        if previewHoverButton != nil || hover != nil || previewWarmup != nil || preview.isPreparing || preview.panel != nil {
            cancelPreviewHover()
            preview.hide()
        }
        previewDismissTimer?.invalidate(); previewDismissTimer = nil; previewOutsideSince = nil
        return true
    }
    func reconcilePreviewHover() {
        let point = previewPointerLocation()
        guard settings.previews, !shelf.occupied, !trackingMenu, reorderDisplayID == nil,
              NSEvent.pressedMouseButtons == 0 else { return }
        if dismissPreviewOverAppPanel(at: point) { return }
        // When transparent preview padding changes mouse passthrough, an enter
        // may be missed. The existing mouse monitor can recover the actual target.
        let button = panels.values.lazy.filter { $0.isVisible && $0.targetPresented && !$0.isSliding && !$0.desktopArrivalPending }
            .flatMap { $0.buttons }.first { $0.window != nil && !$0.isHidden && screenRect($0).contains(point) }
        if let button {
            if previewHoverButton !== button { button.enter?() }
        } else if previewHoverButton != nil { cancelPreviewHover() }
    }
    func scheduleHoverPreview(_ windows: [TrackedWindow],button: TaskButton,display: DisplayState) {
        let point = previewPointerLocation()
        guard !shelf.occupied, settings.previews, NSEvent.pressedMouseButtons == 0,
              screenRect(button).contains(point),
              !isPreviewHoverSuppressed(button: button,displayID: display.geometry.id,at: point) else { return }
        let identities = windows.map(\.identity)
        guard previewHoverButton !== button || hoverDisplayID != display.geometry.id || previewHoverWindows != identities else { return }
        cancelPreviewHover()
        previewHoverButton = button; previewHoverWindows = identities
        snapshots.beginPreviewSession()
        let revision = previewHoverRevision
        let snapshotService = snapshots, parkedIDs = Set(parked.keys), height = settings.previewHeight
        previewWarmup = Task {
            await PreviewController.prefetch(windows,screen:display.screen,snapshots:snapshotService,parked:parkedIDs,height:height)
        }
        let work = DispatchWorkItem { [weak self,weak button] in
            guard let self, let button, self.previewHoverRevision == revision,
                  NSEvent.pressedMouseButtons == 0, button.window?.isVisible == true,
                  self.settings.previews, self.screenRect(button).contains(self.previewPointerLocation()),
                  !self.isPreviewHoverSuppressed(button: button,displayID: display.geometry.id,at: self.previewPointerLocation()) else { return }
            self.showPreview(windows,button: button,display: display,fromHover: true)
        }
        hover = work; hoverDisplayID = display.geometry.id
        let delay = preview.panel == nil ? settings.previewShowDelay / 1000 : 0
        DispatchQueue.main.asyncAfter(deadline: .now()+delay,execute: work)
    }
    func showPreview(_ windows: [TrackedWindow], button: TaskButton, display: DisplayState,fromHover: Bool = false) {
        if !fromHover {
            // An explicit group/overflow click always opens its preview.
            cancelPreviewHover()
            suppressedPreviewCapsule = nil
        }

        guard !shelf.occupied else { return }
        guard !shouldHideBar(on: display.geometry.id) else { return }
        let hoverRevision = previewHoverRevision
        preview.fullSizeHover = { [weak self] card,target,entered in
            guard let self else { return }
            if !entered { self.preview.fullSize.leave(target.identity); return }
            if self.preview.fullSize.identity == target.identity { return }
            self.preview.fullSize.schedule(target,snapshots:self.snapshots,quality:self.settings.previewFullQuality,
                                           delay:self.settings.previewFullDelay/1000,
                                           hovered:{ [weak self,weak card] in
                guard let self, let card else { return false }
                return !self.shelf.occupied && !self.trackingMenu && self.preview.cards.contains(where:{ $0 === card }) &&
                    card.pointerInside && self.windows.contains(where:{ $0.identity == target.identity })
            },resolve:{ [weak self] in
                guard let self, var current = self.windows.first(where:{ $0.identity == target.identity }) else { return nil }
                if let parked = self.parked[target.identity] { current.frame = parked.original; current.minimized = true }
                else {
                    guard let frame = await withCheckedContinuation({ continuation in
                        self.service.frame(target.identity) { continuation.resume(returning:$0) }
                    }) else { return nil }
                    current.frame = frame
                }
                return current
            })
        }
        preview.show(windows: windows,anchor: screenRect(button),screen: display.screen,snapshots: snapshots,parked: Set(parked.keys),style: settings.style,previewHeight: settings.previewHeight,
                     sessionAlreadyStarted:fromHover,
                     isStillValid: { [weak self,weak button] in
                         guard let self, let button, button.window?.isVisible == true,
                               !self.shelf.occupied, !self.shouldHideBar(on:display.geometry.id),
                               windows.allSatisfy({ candidate in self.windows.contains { $0.identity == candidate.identity } }) else { return false }
                         let point=self.previewPointerLocation()
                         let overCurrentPreview=self.preview.panel?.isVisible == true &&
                             self.preview.cards.map(\.identity) == windows.map(\.identity) &&
                             self.preview.containsPoint(point)
                         return !fromHover || (self.settings.previews && NSEvent.pressedMouseButtons == 0 &&
                             ((self.previewHoverRevision == hoverRevision && self.screenRect(button).contains(point)) || overCurrentPreview))
                     },
                     canCreateWindow: { [weak self] w in
                         guard let self else { return false }
                         return await self.service.canCreateWindow(w.identity)
                     },
                     choose: { [weak self] w in self?.activateFromPreview(w) },
                     perform: { [weak self] w,action in Task { await self?.performPreviewAction(action,on: w) } })
        schedulePreviewDismiss()
    }
    func performPreviewAction(_ action: PreviewAction, on window: TrackedWindow) async {
        guard !busy else { return }
        capsuleActionRevision &+= 1
        let revision = capsuleActionRevision
        let feedback = action == .minimizeWindow ? presentFocusFeedback(.minimized(window.identity)) : nil
        let valid = await withCheckedContinuation { c in service.validateProcess(window.identity) { c.resume(returning: $0) } }
        guard valid, !busy, capsuleActionRevision == revision,
              let app = NSRunningApplication(processIdentifier: window.identity.pid), !app.isTerminated else {
            if let feedback { completeFocusFeedback(revision: feedback,succeeded: false) }
            return
        }
        // A quit/save prompt or native minimize must not leave a parked window
        // stranded at the corner. Restore only this action's affected windows.
        let affected = action == .quitApp ? parked.keys.filter { $0.pid == window.identity.pid } : [window.identity]
        if action != .newWindow {
            for id in affected where parked[id] != nil { await restore(id) }
            guard affected.allSatisfy({ parked[$0] == nil }), capsuleActionRevision == revision else {
                if let feedback { completeFocusFeedback(revision: feedback,succeeded: false) }
                return
            }
        }
        let ok: Bool
        switch action {
        case .quitApp:
            app.unhide(); app.activate(options: [])
            ok = app.terminate() // Cooperative quit preserves the app's save/cancel dialogs.
        case .closeWindow: ok = await self.action(window.identity,"close")
        case .minimizeWindow: ok = await self.action(window.identity,"minimize",feedbackRevision: feedback)
        case .newWindow:
            ok = await withCheckedContinuation { c in service.createWindow(window.identity) { c.resume(returning: $0) } }
        }
        if !ok { notice = "The app could not perform this preview action." }
        refresh()
    }
    func schedulePreviewDismiss() {
        guard previewDismissTimer == nil, preview.panel != nil || preview.isPreparing else { return }
        previewOutsideSince = nil
        let timer = Timer(timeInterval: 0.02,repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
            guard let self, self.preview.panel != nil || self.preview.isPreparing else {
                timer.invalidate(); self?.previewDismissTimer = nil; self?.previewOutsideSince = nil
                return
            }
            let point = self.previewPointerLocation()
            if self.dismissPreviewOverAppPanel(at: point) { return }
            if self.preview.containsMouse || self.panels.values.contains(where: { $0.isVisible && $0.frame.contains(point) }) {
                self.previewOutsideSince = nil
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            if self.previewOutsideSince == nil { self.previewOutsideSince = now }
            if now - self.previewOutsideSince! >= self.settings.previewHideDelay / 1000 {
                self.preview.hide(); timer.invalidate(); self.previewDismissTimer = nil; self.previewOutsideSince = nil
            }
            }
        }
        previewDismissTimer = timer
        RunLoop.main.add(timer,forMode: .common)
    }
    func selectedForFeedback(_ members: [TrackedWindow]) -> Bool {
        switch focusFeedback {
        case .focused(let id): return members.contains { $0.identity == id }
        case .minimized(let id): return members.contains { $0.identity != id && $0.focused && parked[$0.identity] == nil && !$0.minimized && !$0.appHidden }
        case nil: return members.contains { $0.focused && parked[$0.identity] == nil && !$0.minimized && !$0.appHidden }
        }
    }
    func parkedForFeedback(_ members: [TrackedWindow]) -> Bool {
        members.allSatisfy { window in
            switch focusFeedback {
            case .focused(let id) where id == window.identity: return false
            case .minimized(let id) where id == window.identity: return true
            default: return parked[window.identity] != nil || window.minimized || window.appHidden
            }
        }
    }
    @discardableResult
    func presentFocusFeedback(_ feedback: FocusFeedback?) -> Int {
        focusFeedbackProbe?.cancel(); focusFeedbackProbe = nil
        focusFeedback = feedback
        focusFeedbackStarted = focusFeedbackClock()
        focusFeedbackMatchingSince = nil
        focusFeedbackMatches = 0
        focusFeedbackRevision &+= 1
        let revision = focusFeedbackRevision
        for panel in panels.values {
            for button in panel.buttons {
                guard let item = button.reorderItem else { continue }
                let members = item.windows.compactMap { token in windows.first { $0.token == token } }
                button.setWindowStateFeedback(selected: selectedForFeedback(members),parked: parkedForFeedback(members))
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
            guard let self, self.focusFeedbackRevision == revision, self.focusFeedback != nil else { return }
            self.focusFeedbackProbe = nil
            self.scheduleRefresh()
        }
        focusFeedbackProbe = probe
        DispatchQueue.main.asyncAfter(deadline: .now()+0.12,execute: probe)
    }
    func expireFocusFeedback(revision: Int) {
        guard focusFeedbackRevision == revision else { return }
        RefreshDiagnostics.shared.record("feedback.expired")
        presentFocusFeedback(nil)
        scheduleRefresh()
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
        guard !busy, let current = windows.first(where: { $0.identity == window.identity }) else { return }
        capsuleActionRevision &+= 1
        let revision = capsuleActionRevision
        let id = current.identity
        // Rapid toggles follow the latest requested state while AX is catching up.
        if focusFeedback == .minimized(id) { activate(current); return }
        if focusFeedback == .focused(id) {
            let feedback = presentFocusFeedback(.minimized(id))
            Task {
                guard self.capsuleActionRevision == revision else { return }
                _ = await self.action(id,"minimize",feedbackRevision: feedback)
                self.refresh()
            }
            return
        }
        guard parked[id] == nil, !current.minimized, !current.appHidden,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == id.pid else {
            activate(current); return
        }
        presentFocusFeedback(current.focused ? .minimized(id) : .focused(id))
        service.isFocused(id) { [weak self] focused in
            guard let self, self.capsuleActionRevision == revision else { return }
            guard focused, NSWorkspace.shared.frontmostApplication?.processIdentifier == id.pid else {
                self.activate(current); return
            }
            let feedback = self.presentFocusFeedback(.minimized(id))
            Task {
                guard self.capsuleActionRevision == revision else { return }
                _ = await self.action(id,"minimize",feedbackRevision: feedback)
                self.refresh()
            }
        }
    }
    func activateFromPreview(_ window: TrackedWindow) {
        guard !busy, windows.contains(where:{ $0.identity == window.identity }) else {
            preview.fullSize.cancel(animated:false); return
        }
        let id = window.identity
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
        activate(window,previewHandoff:token)
    }
    func activate(_ window: TrackedWindow, previewHandoff: UUID? = nil) {
        guard !busy else { return }
        capsuleActionRevision &+= 1
        let revision = capsuleActionRevision
        let feedback = presentFocusFeedback(.focused(window.identity))
        Task {
            guard capsuleActionRevision == revision else { return }
            let ok: Bool
            if parked[window.identity] != nil {
                await restore(window.identity,animated:true,feedbackRevision:feedback)
                ok = parked[window.identity] == nil
            } else { ok = await action(window.identity,"focus",feedbackRevision:feedback) }
            if !ok, let previewHandoff { preview.fullSize.activationFailed(previewHandoff) }
            refresh()
        }
    }
    func action(_ id: WindowIdentity, _ name: String, feedbackRevision: Int? = nil) async -> Bool {
        let feedback: Int?
        if name == "focus" || name == "minimize" {
            if let feedbackRevision { feedback = feedbackRevision }
            else {
                capsuleActionRevision &+= 1
                feedback = presentFocusFeedback(name == "focus" ? .focused(id) : .minimized(id))
            }
        } else { feedback = nil }
        let ok = await withCheckedContinuation { c in service.action(id,name) { c.resume(returning: $0) } }
        if let feedback { completeFocusFeedback(revision: feedback,succeeded: ok) }
        scheduleRefresh()
        return ok
    }
    func move(_ id: WindowIdentity, to frame: CGRect, positionOnly: Bool = false) async -> Result<CGRect,Error> {
        await withCheckedContinuation { c in service.move(id,frame: frame,positionOnly: positionOnly) { c.resume(returning: $0) } }
    }
    func liveFrame(_ id: WindowIdentity) async -> CGRect? {
        await withCheckedContinuation { c in service.frame(id) { c.resume(returning: $0) } }
    }
    func park(_ window: TrackedWindow, anchor: NSRect) async {
        guard !busy else { return }; busy = true; defer { busy = false; refresh() }
        let geometry = displays.map(\.geometry)
        guard let original = await liveFrame(window.identity) else { notice = "This window is no longer available."; return }
        guard settings.cornerAnimation, !window.fullScreen, !fullscreenDetector.fullscreenWindows.contains(window.identity), snapshots.permitted,
              let display = Geometry.owner(of: original,displays: geometry),
              let target = Geometry.safeCorner(size: original.size,display: display,all: geometry),
              let image = await snapshots.capture(window.identity,fresh: true) else {
            notice = "Used native minimize: corner animation needs a safe screen corner and Screen Recording permission."
            _ = await action(window.identity,"minimize"); writeStatus(); return
        }
        // A drag during asynchronous capture invalidates the planned geometry; do not move it back.
        guard let latest = await liveFrame(window.identity), Geometry.approximatelyEqual(latest,original) else {
            notice = "The window moved during capture. Try again once it has stopped moving."; return
        }
        let record = ParkedWindow(identity: window.identity,original: original,parked: target,
                                  displayID: display.id,spaces: window.spaces,title: window.title)
        parked[window.identity] = record
        guard await persistJournal() else { parked[window.identity] = nil; notice = "Could not save recovery information. Window left in place."; return }
        // Saving can suspend for a slow disk. Recheck both the window and the
        // display topology before acting on the geometry captured before it.
        guard parked[window.identity] == record, displays.map(\.geometry) == geometry,
              let afterSave = await liveFrame(window.identity), Geometry.approximatelyEqual(afterSave,original) else {
            parked[window.identity] = nil; await persistJournal()
            notice = "The window or display changed while saving recovery information. Window left in place."
            return
        }
        let cover = animation.cover(image: image,rect: original)
        let result = await move(window.identity,to: target,positionOnly: true)
        // Some applications accept AX writes, then asynchronously clamp or undo them.
        try? await Task.sleep(nanoseconds: 80_000_000)
        let verified = await liveFrame(window.identity)
        guard case .success = result, let actual = verified, Geometry.isSafelyParked(actual,owner: display.id,displays: geometry),
              displays.map(\.geometry) == geometry else {
            let rollback = await move(window.identity,to: original)
            var rolledBack = false
            if case let .success(actual) = rollback, Geometry.approximatelyEqual(actual,original) { parked[window.identity] = nil; rolledBack = true }
            animation.remove(cover)
            let journalSaved = await persistJournal()
            if rolledBack && journalSaved {
                let minimized = await action(window.identity,"minimize")
                notice = minimized
                    ? "Used native minimize: this window could not be parked safely."
                    : "This window could not be parked safely. Its original position was restored, but native minimize was unavailable."
            } else {
                notice = "Parking failed and recovery is still needed. Use Restore all parked windows."
            }
            return
        }
        parked[window.identity]?.parked = actual; await persistJournal()
        if let i = windows.firstIndex(where: { $0.identity == window.identity }) { windows[i].frame = actual; windows[i].focused = false }
        // Give focus to another visible window; never hide or minimize siblings.
        if let next = windows.first(where: { $0.identity != window.identity && parked[$0.identity] == nil && !$0.minimized && !$0.appHidden &&
            Geometry.owner(of: $0.frame,displays: geometry)?.id == display.id && SpaceFilter.includes(windowSpaces: $0.spaces,activeSpace: activeSpace(for: displays.first { $0.geometry.id == display.id }!),allSpaces: false) }) {
            _ = await action(next.identity,"focus")
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            await withCheckedContinuation { c in animation.animate(cover,to: anchor.insetBy(dx: 4,dy: 4),fading: true) { c.resume() } }
            animationCount += 1
        }
        animation.remove(cover); notice = "Window parked at the screen corner. Restore it from its taskbar button."
    }
    func restore(_ id: WindowIdentity, animated: Bool = false, feedbackRevision: Int? = nil) async {
        guard !busy, let record = parked[id] else { return }
        if animated, feedbackRevision == nil { capsuleActionRevision &+= 1 }
        let feedback = animated ? (feedbackRevision ?? presentFocusFeedback(.focused(id))) : nil
        busy = true; defer { busy = false }
        let target = Geometry.restoredFrame(record.original,preferredID: record.displayID,displays: displays.map(\.geometry))
        var cover: NSPanel?
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let image = snapshots.cached(id), let window = windows.first(where: { $0.identity == id }) {
            let p = animation.cover(image: image,rect: target); p.setFrame(anchor(for: window).insetBy(dx: 4,dy: 4),display: true)
            await withCheckedContinuation { c in animation.animate(p,to: Geometry.appKitRect(target,primaryHeight: DisplayState.primaryHeight),fading: false) { c.resume() } }
            cover = p; animationCount += 1
        }
        let result = await move(id,to: target)
        try? await Task.sleep(nanoseconds: 80_000_000)
        let verified = await liveFrame(id)
        if case .success = result, let actual = verified, Geometry.approximatelyEqual(actual,target) {
            parked[id] = nil; await persistJournal()
            if let i = windows.firstIndex(where: { $0.identity == id }) { windows[i].frame = actual }
            if animated { _ = await action(id,"focus",feedbackRevision: feedback) }
        } else {
            if let feedback { completeFocusFeedback(revision: feedback,succeeded: false) }
            notice = "A window could not be restored yet. Recovery information has been kept."
        }
        if let cover { animation.remove(cover) }
        render(); writeStatus()
    }
    func restoreAll() async {
        guard !busy else { return }
        preview.hide()
        for id in Array(parked.keys) { await restore(id) }
        render(); writeStatus()
    }
    func restoreWhenIdle() async {
        while busy { try? await Task.sleep(nanoseconds: 100_000_000) }
        await restoreAll()
    }
    private var recoveryJournal: RecoveryJournal {
        RecoveryJournal(ownerPID: getpid(),windows: parked.values.sorted { $0.identity.token < $1.identity.token })
    }
    @discardableResult func persistJournal() async -> Bool {
        do { try await journalWriter.write(recoveryJournal); return true }
        catch { return false }
    }
    func flushPendingStateWrites() async {
        // Final values follow any older queued snapshots. Normal termination
        // must not exit while a reorder or recovery update is still in flight.
        orderWriter.submit(windowOrder)
        journalWriter.submit(recoveryJournal)
        await orderWriter.flush()
        await journalWriter.flush()
        await rectangle.drain()
    }
    func writeStatus() {
        if motionWork.deferIfNeeded(.status,{ [weak self] in self?.writeStatus() }) { return }
        DesktopTimingTrace.flush()
        RefreshDiagnostics.shared.flush()
        let json: [String: Any] = ["accessibility": AXIsProcessTrusted(),"screenRecording": snapshots.permitted,"previewStageManagerProtection":settings.previewStageManagerProtection,"previewStageManagerProtectionActive":snapshots.protectionActive,
            "protectedPreviewCount":snapshots.protectedPreviewCount,"protectedPreviewBytes":snapshots.protectedPreviewBytes,"pid": getpid(),
            "loginStartupEnabled":loginLaunch.enabled,"loginStartupState":loginLaunch.state.rawValue,
            "loginStartupStatus":loginLaunch.status,"launchedAtLogin":launchedAtLogin,
            "appPanelShortcutEnabled":settings.shelfShortcutEnabled,"appPanelShortcutRegistered":globalShortcut.registered,
            "appPanelShortcutStatus":globalShortcut.status,"appPanelShortcutRestorationRequired":globalShortcut.restorationRequired,
            "appPanelGestureEnabled":settings.shelfGestureEnabled,"appPanelGestureRegistered":globalGesture.registered,
            "appPanelGestureDesktopMode":globalGesture.desktopMode.rawValue,"appPanelGestureSystemSettings":globalGesture.systemSettings.summary,
            "appPanelGestureDevices":globalGesture.deviceCount,"appPanelGestureStatus":globalGesture.status,
            "displays": displays.map { ["id":$0.geometry.id,"frame":NSStringFromRect($0.geometry.frame),"scale":$0.geometry.scale,
                "activeSpace":activeSpace(for: $0) ?? 0,"barVisible":panels[$0.geometry.id]?.isVisible ?? false,
                "displayName":$0.screen.localizedName,
                "barWindowID":panels[$0.geometry.id]?.windowNumber ?? 0,
                "barOnActiveSpace":panels[$0.geometry.id]?.isOnActiveSpace ?? false,
                "barAlpha":panels[$0.geometry.id]?.alphaValue ?? 0,
                "barDesktopArrivalPending":panels[$0.geometry.id]?.desktopArrivalPending ?? false,
                "barPreparedDesktop":panels[$0.geometry.id]?.desktopPresentationSpace ?? 0,
                "spaceAttachmentRepairs":panels[$0.geometry.id]?.spaceAttachmentRepairs ?? 0,
                "fullscreenDetected":fullscreenHiddenDisplays.contains($0.geometry.id),
                "autoHideActive":settings.autoHideTaskbar || fullscreenHiddenDisplays.contains($0.geometry.id),
                "edgeRevealed":fullscreenReveal[$0.geometry.id]?.revealed ?? false,
                "barHiddenProgress":panels[$0.geometry.id]?.hiddenProgress ?? 0,
                "barSliding":panels[$0.geometry.id]?.isSliding ?? false,
                "windowIDs":windows(on: $0).map { $0.identity.windowID }] as [String:Any] },
            "windows": windows.map { ["id":$0.identity.windowID,"pid":$0.identity.pid,"launched":$0.identity.launched,
                "token":$0.token,"bundleID":$0.bundleID,"title":$0.title,"frame":NSStringFromRect($0.frame),
                "parked":parked[$0.identity] != nil,"focused":$0.focused,"minimized":$0.minimized,"spaces":$0.spaces] as [String:Any] },
            "refreshDiagnostics":RefreshDiagnostics.shared.snapshot(),
            "preparedDesktopBars":preparedDesktopBars,
            "preparedDesktopPanelCount":desktopPanelCache.panels.count,
            "persistentDesktopBars":persistentDesktopBars,
            "preparedDesktopPanels":desktopPanelCache.status(),
            "autoHideTaskbar":settings.autoHideTaskbar,
            "keepTaskbarSpaceClear":settings.keepTaskbarSpaceClear,
            "rectangleCompatibility":rectangle.enabled,"rectangleRestartRequired":rectangle.needsRestart,
            "rectangleStatus":rectangle.summary(self),
            "workAreaAdjustments":workArea.adjustmentCount,"workAreaPausedWindows":workArea.pausedCount,
            "lastWorkAreaAdjustment":workArea.lastAdjustment,
            "groupItemsByApp":settings.groupItemsByApp,
            "itemWidthMode":settings.itemWidthMode.rawValue,"keepItemWidthsStable":settings.keepItemWidthsStable,
            "mergeMode":settings.mergeMode.rawValue,"showMergedAppName":settings.showMergedAppName,
            "fullscreenRevealDelay":settings.fullscreenRevealDelay,
            "fullscreenReasons":Dictionary(uniqueKeysWithValues: fullscreenDetector.reasons.map { (String($0.key),$0.value) }),
            "parkedCount": parked.count,"scans":scanCount,"animations":animationCount,"notice":notice,"allSpaces":settings.allSpaces,
            "backgroundOpacity":NSNumber(value: settings.backgroundOpacity),
            "opacitySource":"appOverlay",
            "layout":settings.floatingCapsules ? "floating" : "continuous","alignment":settings.alignment.rawValue,
            "floatingGap":settings.floatingGap,"capsuleGap":settings.style.metrics.spacing,"previewHeight":settings.previewHeight,"barHeight":settings.style.metrics.barHeight,
            "spaceTransition":lastSpaceTransition,
            "launcherArtwork":shelf.artworkDiagnostics,
            "launcherAnimation":shelf.animationDiagnostics,
            "inventoryDeferredPublications":service.scanPublication.deferredCount,
            "motionMaintenance":["deferred":motionWork.deferredCount,"pending":motionWork.pendingCount],
            "imageDynamicRange":"SDR",
            "renderingMode":settings.style.renderingMode.rawValue,
            "backgroundEffect":settings.liquidGlassEnabled ? "nativeLiquidGlass" : "customSDROverlay",
            "backgroundBlur":settings.liquidGlassEnabled ? "systemGlass" : "hudWindow"]
        statusWriter.submit(json,to: stateDirectory.appendingPathComponent("status.json"))
    }
    func createStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "rectangle.bottomthird.inset.filled",accessibilityDescription: "Mac Taskbar")
        let menu = NSMenu()
        menu.addItem(actionItem("Settings…") { [weak self] in self?.showSettings() })
        menu.addItem(actionItem("Restore all parked windows") { [weak self] in Task { await self?.restoreAll(); self?.refresh() } })
        menu.addItem(.separator())
        menu.addItem(actionItem("Quit Mac Taskbar") { NSApp.terminate(nil) })
        statusItem.menu = menu
    }
    func taskbarContextMenu() -> NSMenu? {
        guard !settings.floatingCapsules else { return nil }
        let menu = NSMenu()
        let toggle = actionItem("Auto-hide outside fullscreen") { [weak self] in
            guard let self else { return }; self.settings.autoHideTaskbar.toggle()
        }
        toggle.state = settings.autoHideTaskbar ? .on : .off
        menu.addItem(toggle)
        menu.addItem(.separator())
        menu.addItem(actionItem("Settings…") { [weak self] in self?.showSettings() })
        return menu
    }
    func contextMenu(_ window: TrackedWindow) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(actionItem("Activate") { [weak self] in self?.activate(window) })
        menu.addItem(actionItem(parked[window.identity] != nil ? "Restore window" : "Hide to taskbar") { [weak self] in
            guard let self else { return }; Task {
                if self.parked[window.identity] != nil { await self.restore(window.identity,animated: true) }
                else { await self.park(window,anchor: self.anchor(for: window)) }
            }
        })
        menu.addItem(actionItem("Minimize using macOS") { [weak self] in Task { await self?.performPreviewAction(.minimizeWindow,on: window) } })
        menu.addItem(.separator())
        menu.addItem(actionItem("Close window") { [weak self] in Task { await self?.performPreviewAction(.closeWindow,on: window) } })
        return menu
    }
    func showSettings(page: SettingsPage? = nil) {
        cancelPreviewHover(); preview.hide(animated:false)
        shelf.dismiss(.settings)
        if settingsWindow == nil { settingsWindow = SettingsWindow(controller: self) }
        settingsWindow?.show(page:page)
    }
}

private final class MenuAction: NSObject {
    let block: () -> Void
    init(_ block: @escaping () -> Void) { self.block = block }
    @objc func invoke() { block() }
}
func actionItem(_ title: String, block: @escaping () -> Void) -> NSMenuItem {
    let target = MenuAction(block); let item = NSMenuItem(title: title,action: #selector(MenuAction.invoke),keyEquivalent: "")
    item.target = target; item.representedObject = target; return item
}
