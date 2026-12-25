import AppKit
import CoreServices
import GenieWarpMesh
import TaskbarCore

private final class WeakShelfPortalBox {
    weak var portal: ShelfPortal?
    init(_ portal: ShelfPortal) { self.portal = portal }
}

struct ShelfPresence: Equatable {
    let displayID: CGDirectDisplayID?
    let occupiesTaskbar: Bool
}
enum ShelfDismissal { case outsideInteraction, escape, appLaunch, settings, taskbarRebuild, displayRemoved, spaceChanged, hostShutdown }

@MainActor final class ShelfPortal {
    var onGestureInterruption: (() -> Void)?
    var onGestureSettled: ((UInt) -> Void)?
    private let openerMenuPresenter = AppContextMenuPresenter()
    var openerContextMenu: (() -> AppMenu?)?
    var onVisibilityChange: ((Bool, CGDirectDisplayID?) -> Void)?
    var onPresenceChange: ((ShelfPresence) -> Void)?
    var onSettings: (() -> Void)?
    var onManageCategories: ((String?) -> Void)?
    var onCategoriesChanged: (() -> Void)?
    var requestBadgeRefresh: (() -> Void)?
    var isPinnedToTaskbar: ((String) -> Bool)?
    var onTogglePinToTaskbar: ((String) -> Void)?
    var onVisibilityUpdated: (([String], Bool) -> Void)?
    var onAlertAction: ((SetupAlertID) -> Void)?
    var onIgnoreAlert: ((SetupAlertID) -> Void)?
    var onIgnoreAllAlerts: (() -> Void)?
    var onRefreshSetupAlerts: (() -> Void)?
    private let alertPopover = ShelfAlertPopover()
    private var setupAlerts: [SetupAlertItem] = []
    private(set) var notificationBadgesEnabled = true
    private(set) var notificationBadges: [String:String] = [:]
    private var deferredBadgeProjection = false
    private(set) var intent = ShelfIntent()
    private(set) var panel: ShelfPanel?
    private(set) var canvas: ShelfCanvas?
    private var presence = ShelfPresence(displayID: nil,occupiesTaskbar: false)
    private let index: ApplicationIndex
    private let writer: ShelfSnapshotWriter
    private let artwork: ArtworkQueue
    private let metrics: ShelfMetrics
    private let readGestureReduceMotion: () -> Bool
    private var accessibilityAppearancePending = false
    private let directory: URL
    private var catalogue: [ShelfApplication] = []
    private(set) var browsePreferences: ShelfBrowsePreferences
    private let categoryStore: ShelfCategoryStore
    private(set) var categorySnapshot = ShelfCategorySnapshot(state:.init(),revision:0,loadError:nil)
    private(set) var categoryBusy = false
    private(set) var categoryError: String?
    private(set) var categoryUIRevision: UInt64 = 0
    private var categoryLoaded = false
    private var categoryCatalogueReady = false
    private var categoryTask: Task<Bool,Never>?
    private var newAppAITask: Task<Void,Never>?
    private var newAppAIWorkerToken: UInt64 = 0
    private var pendingNewAppAIIDs: Set<String> = []
    private var deferredCategoryProjection = false
    var categoryControlsReady: Bool { intent.lifecycle == .running && categoryLoaded && categoryCatalogueReady && !categoryBusy && categorySnapshot.loadError == nil }
    var customCategories: Bool { categorySnapshot.state.grouping == .custom }
    var categoryApplications: [ShelfApplication] { ShelfLibrary.sorted(catalogue) }
    var hiddenApplications: Set<String> { categorySnapshot.state.hiddenApplications }
    private var visibleCatalogue: [ShelfApplication] { catalogue.filter { !hiddenApplications.contains($0.id) } }
    private var librarySnapshot: ShelfArrangement?
    private var librarySnapshotGrid: (columns:Int,rows:Int)?
    private var cachedSections: [(letter:String,apps:[ShelfApplication])]?
    private var alphabetSections: [(letter:String,apps:[ShelfApplication])] {
        if let cachedSections { return cachedSections }
        let sections = ShelfLibrary.sections(visibleCatalogue); cachedSections = sections; return sections
    }
    private var browseBookmarks: [ShelfBrowseMode:(page:Int,focus:String?)] = [:]
    private var listScroll: CGFloat = 0
    private var projectingView = false
    private var artworkDeliveryActive = false
    private var browseSave: Task<Void,Never>?
    private var browsePreferencesURL: URL { directory.appendingPathComponent("shelf-browse.json") }
    private var showMostUsed = true
    private var usageHistory = ShelfUsageHistory()
    private var usageLoaded = false
    private var usageLoadFailed = false
    private var needsSpotlightUsageSeed = false
    private var usageSeedToken: UInt64 = 0
    private var usageSeedTask: Task<Void,Never>?
    private var usageSaveTask: Task<Void,Never>?
    private var sessionMostUsedIDs: [String]?
    private var deferredUsageProjection = false
    private var usageURL: URL { directory.appendingPathComponent("shelf-usage.json") }
    private func computeMostUsedIDs(at now: TimeInterval = Date().timeIntervalSince1970) -> [String] {
        guard showMostUsed else { return [] }
        let eligible = Set(visibleCatalogue.map(\.id))
        return usageHistory.topAppIDs(among: eligible, limit: ShelfUsageHistory.defaultLimit, at: now)
    }
    private func resolvedMostUsedApps() -> [ShelfApplication] {
        guard showMostUsed else { return [] }
        let ids: [String]
        if occupied && !preparingHiddenContent {
            if let frozen = sessionMostUsedIDs {
                ids = frozen
            } else {
                let computed = computeMostUsedIDs()
                sessionMostUsedIDs = computed
                ids = computed
            }
        } else {
            ids = computeMostUsedIDs()
        }
        return ids.compactMap { id in
            guard !hiddenApplications.contains(id) else { return nil }
            return apps[id]
        }
    }
    private func enqueueUsageSave() {
        guard !usageLoadFailed else { return }
        let snapshot = usageHistory
        let url = usageURL
        let previous = usageSaveTask
        usageSaveTask = Task.detached(priority: .utility) {
            await previous?.value
            do {
                try snapshot.save(to: url)
            } catch {
                NSLog("Could not save App Panel usage history: %@", error.localizedDescription)
            }
        }
    }
    private func enqueueUsageDelete() {
        let url = usageURL
        let previous = usageSaveTask
        usageSaveTask = Task.detached(priority: .utility) {
            await previous?.value
            do {
                try FileManager.default.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
            } catch {
                NSLog("Could not remove App Panel usage history: %@", error.localizedDescription)
            }
        }
    }
    private func invalidateListBrowseScene() {
        if let stale = warmBrowseScenes.removeValue(forKey: .list), stale.stage.superview === canvas?.parkedBrowseHost {
            stale.stage.removeFromSuperview()
        }
        if browsePreferences.mode == .list || retiringBrowseScene?.mode == .list || browsePreview?.mode == .list {
            invalidateBrowseSceneCache()
        }
    }
    private func setShowMostUsed(_ enabled: Bool) {
        guard showMostUsed != enabled else { return }
        showMostUsed = enabled
        usageSeedToken &+= 1
        usageSeedTask?.cancel()
        usageSeedTask = nil
        sessionMostUsedIDs = nil
        invalidateListBrowseScene()
        hiddenContentPrepared = false
        if enabled {
            usageLoaded = true
            needsSpotlightUsageSeed = true
            scheduleSpotlightUsageSeedIfNeeded()
        } else {
            usageLoaded = true
            usageLoadFailed = false
            needsSpotlightUsageSeed = false
            usageHistory = ShelfUsageHistory()
            enqueueUsageDelete()
        }
        projectUsageChanges()
    }
    private func scheduleSpotlightUsageSeedIfNeeded() {
        guard intent.lifecycle == .running, showMostUsed, usageLoaded, needsSpotlightUsageSeed,
              categoryCatalogueReady, !catalogue.isEmpty, usageSeedTask == nil else { return }
        usageSeedToken &+= 1
        let token = usageSeedToken
        let generation = intent.generation
        let targets = catalogue.map { ($0.id, $0.url) }
        usageSeedTask = Task.detached(priority: .utility) { [weak self] in
            var entries: [(id: String, useCount: Int, lastUsed: TimeInterval?)] = []
            for (id, url) in targets {
                if Task.isCancelled { return }
                guard let item = MDItemCreateWithURL(nil, url as CFURL) else { continue }
                let useCount = (MDItemCopyAttribute(item, "kMDItemUseCount" as CFString) as? NSNumber)?.intValue ?? 0
                let lastUsed = (MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date)?.timeIntervalSince1970
                if useCount > 0 || lastUsed != nil {
                    entries.append((id: id, useCount: useCount, lastUsed: lastUsed))
                }
            }
            if Task.isCancelled { return }
            let collected = entries
            await MainActor.run { [weak self] in
                guard let self, self.usageSeedToken == token else { return }
                self.usageSeedTask = nil
                guard self.intent.lifecycle == .running, self.intent.generation == generation,
                      self.showMostUsed, self.needsSpotlightUsageSeed else { return }
                self.needsSpotlightUsageSeed = false
                let now = Date().timeIntervalSince1970
                var seededAny = false
                for entry in collected {
                    if self.usageHistory.seed(appID: entry.id, useCount: entry.useCount, lastUsed: entry.lastUsed, at: now) {
                        seededAny = true
                    }
                }
                self.enqueueUsageSave()
                guard seededAny else { return }
                self.invalidateListBrowseScene()
                self.hiddenContentPrepared = false
                if !self.occupied {
                    self.sessionMostUsedIDs = nil
                } else if self.sessionMostUsedIDs?.isEmpty != false {
                    self.sessionMostUsedIDs = nil
                    self.projectUsageChanges()
                }
            }
        }
    }
    private func usageAppID(for running: NSRunningApplication?) -> String? {
        guard let running else { return nil }
        if let bundleID = running.bundleIdentifier, !bundleID.isEmpty, apps[bundleID] != nil {
            return bundleID
        }
        if let url = running.bundleURL {
            let pathID = "path:" + url.resolvingSymlinksInPath().standardizedFileURL.absoluteString
            if apps[pathID] != nil { return pathID }
        }
        return nil
    }
    private func recordUsage(appID: String, at timestamp: TimeInterval = Date().timeIntervalSince1970) {
        guard showMostUsed, usageLoaded, apps[appID] != nil, !hiddenApplications.contains(appID) else { return }
        guard usageHistory.record(appID: appID, at: timestamp) else { return }
        enqueueUsageSave()
        if !occupied {
            sessionMostUsedIDs = nil
            invalidateListBrowseScene()
            hiddenContentPrepared = false
        }
    }
    private func removeFromMostUsed(_ appID: String) {
        guard showMostUsed, usageHistory.remove(appID: appID) else { return }
        enqueueUsageSave()
        sessionMostUsedIDs = occupied ? computeMostUsedIDs() : nil
        invalidateListBrowseScene()
        hiddenContentPrepared = false
        projectUsageChanges()
    }
    private func projectUsageChanges() {
        guard browsePreferences.mode == .list && intent.query.isEmpty else {
            deferredUsageProjection = false
            return
        }
        if canProjectBadgeChanges {
            deferredUsageProjection = false
            project()
        } else if occupied {
            deferredUsageProjection = true
        }
    }
    private var apps: [String:ShelfApplication] = [:]
    private var deferredCatalogue: (values:[ShelfApplication],preset:Bool,confirmed:Bool)?
    private var catalogueAdmissionOrder: [String] = []
    private var deferredArtwork = Set<ArtworkQueue.Key>()
    private var layout = ShelfArrangement() { didSet { browsingSnapshot = nil } }
    private var browsingSnapshot: (tree: ShelfArrangement,index: ShelfArrangementIndex,columns: Int,rows: Int)?
    private var loaded = false
    private var loadError: String?
    private var saveError: String?
    private var activeDialog: AppDialog?
    private var activeDialogController: AppDialogController?
    private var pendingSaveFailurePrompt = false
    private var pendingLoadFailurePrompt = false
    private var pendingCategoryFailurePrompt: String?
    private var pendingCategoryFailureIsReconcile = false
    private var lastPresentedReconcileError: String?
    private var suppressingPromptDrain = false
    private var removingApp = false
    private let requiresSpaceSwitch: (URL) -> Bool
    private let applicationLauncher: (URL, @escaping @MainActor (Error?) -> Void) -> Void
    private var sequence: UInt64 = 0
    private var durable: UInt64 = 0
    private var saveTail: Task<Void,Never>?
    private var discovery: Task<Void,Never>?
    private var queryWork: DispatchWorkItem?
    private var rescanWork: DispatchWorkItem?
    private var idleReclaimWork: DispatchWorkItem?
    private var memoryPressure: DispatchSourceMemoryPressure?
    var allBundleIDs: Set<String> { Set(apps.keys) }
    private var appRootStream: FSEventStreamRef?
    func cachedCategoryIcon(for app: ShelfApplication) -> NSImage? {
        guard let cg = artwork.cachedCGImage(for: app) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: 28, height: 28))
    }
    private var effectiveCanvasSize: NSSize {
        if let canvas { return canvas.bounds.size }
        if let hint = gestureWarmupTarget?() {
            return resolvedFrame(anchor: hint.anchor,visible: hint.screen.visibleFrame).size
        }
        if let screen = NSScreen.main {
            let anchor = NSRect(x: screen.visibleFrame.midX,y: screen.visibleFrame.minY,width: 32,height: 32)
            return resolvedFrame(anchor: anchor,visible: screen.visibleFrame).size
        }
        return NSSize(width: configuration.width,height: configuration.height)
    }
    private func entryPageArtworkIDs() -> Set<String> {
        let mode = browsePreferences.mode
        let targetPage = max(0, browseBookmarks[mode]?.page ?? 0)
        let projection: ShelfContentProjection
        let geometry: ShelfContentLayout
        if let canvas, !contentProjection.artworkIDs.isEmpty,
           contentProjection.mode == mode, contentProjection.scope == nil,
           contentProjection.query.isEmpty {
            projection = contentProjection
            geometry = canvas.pageLayout.geometry
        } else {
            let size = effectiveCanvasSize
            let tree = browsing(mode: mode)
            let grid: (columns: Int, rows: Int)
            if mode == .categories {
                let metrics = canvas?.categoryGridMetrics ?? ShelfCanvas.categoryGridMetrics(for: size)
                grid = (metrics.gridColumns, metrics.gridRows)
            } else {
                grid = rootGridDimensions
            }
            let limits = canvas?.folderLimits ?? ShelfCanvas.folderLimits(for: size)
            projection = ShelfContentProjection(
                tree: tree,applications: apps,visibleCatalogue: visibleCatalogue,
                parents: browsingSnapshot?.index.parents ?? [:],mode: mode,folder: nil,query: "",
                selection: nil,hidden: hiddenApplications,sections: mode == .list ? alphabetSections : [],
                mostUsed: mode == .list ? resolvedMostUsedApps() : [],
                folderLimits: limits,badges: [:]
            )
            geometry = ShelfCanvas.makeContentGeometry(for: size,mode: mode,gridDimensions: grid,projection: projection)
        }
        var ids = Set<String>()
        if geometry.verticalList {
            let topIndices = geometry.listIndices(in: CGRect(x: 0,y: 0,width: geometry.width,height: min(geometry.contentSize.height,geometry.height + 240)))
            let clampedY = max(0,min(listScroll,geometry.contentSize.height - geometry.height))
            let minY = max(0,floor(clampedY - 240))
            let maxY = min(geometry.contentSize.height,ceil(clampedY + geometry.height + 240))
            let restoredIndices = geometry.listIndices(in: CGRect(x: 0,y: minY,width: geometry.width,height: max(1,maxY - minY)))
            for index in Set(topIndices).union(restoredIndices) where projection.artworkIDs.indices.contains(index) {
                ids.formUnion(projection.artworkIDs[index])
            }
            return ids
        }
        let clampedTarget = min(targetPage,max(0,geometry.pageCount - 1))
        for pageIndex in Set([0, clampedTarget]) where pageIndex < geometry.pageCount {
            for index in geometry.indices(on: pageIndex) where projection.artworkIDs.indices.contains(index) {
                ids.formUnion(projection.artworkIDs[index])
            }
        }
        return ids
    }
    private func scheduleIdleReclamation() {
        idleReclaimWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.idleReclaimWork = nil
                guard !self.occupied, !self.intent.wantsVisible, !self.presentationAnimating,
                      self.intent.lifecycle == .running else { return }
                let entryPage = max(0, self.browseBookmarks[self.browsePreferences.mode]?.page ?? 0)
                self.canvas?.reclaimIdleMemory(entryPage: entryPage, retainedArtworkIDs: nil)
                self.hiddenContentPrepared = false
                self.invalidateBrowseSceneCache()
                self.retiringBrowseScene = nil
                self.browsePreview = nil
            }
        }
        idleReclaimWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: work)
    }
    func handleMemoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
        guard event.contains(.critical), intent.lifecycle == .running,
              !occupied, !intent.wantsVisible, !presentationAnimating else { return }
        idleReclaimWork?.cancel()
        idleReclaimWork = nil
        let retained = entryPageArtworkIDs()
        let entryPage = max(0, browseBookmarks[browsePreferences.mode]?.page ?? 0)
        artwork.trimForMemoryPressure(retaining: retained)
        var trimmedUpdates: [Int: [CGImage]] = [:]
        for index in contentProjection.items.indices {
            guard contentProjection.artworkIDs[index].contains(where: { !retained.contains($0) }) else { continue }
            refreshArtwork(at: index, updates: &trimmedUpdates)
        }
        if !trimmedUpdates.isEmpty {
            canvas?.applyArtwork(trimmedUpdates)
        }
        canvas?.reclaimIdleMemory(entryPage: entryPage, retainedArtworkIDs: retained)
        hiddenContentPrepared = false
        invalidateBrowseSceneCache()
        retiringBrowseScene = nil
        browsePreview = nil
    }
    private var diagnosticsTimer: Timer?
    private var tokens: [(NotificationCenter,NSObjectProtocol)] = []
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var keyMonitor: Any?
    private var opener = NSRect.zero
    private var currentStyle = TaskbarStyle()
    private var revealMotion: ShelfRevealMotion?
    private var centeredRevealMotion: ShelfCenteredRevealMotion?
    private var revealSubmission: DispatchWorkItem?
    private var gesturePulse: ShelfDisplayPulse?
    private var pendingRevealFocus = false
    private struct GestureSession {
        let token: UInt
        var playback: ShelfGesturePlayback
        var lastTimestamp: TimeInterval
        var freshHiddenOpening = false
        var hasPresented = true
        var startHiddenDisplayClock = false
        var preparedPose: ShelfPinchSnapshot?
        var latestSample: (() -> ShelfPinchSnapshot?)?
        var firstDisplayInput: (() -> ShelfPinchFirstDisplayInput?)?
        var unavailableInputSince: TimeInterval?
        var needsOpeningFocus = false
        var firstPulse = true
        var firstVisiblePose = true
        var progress: Double { playback.reduced ? 1 : playback.progress }
    }
    private var gestureSession: GestureSession?
    private weak var gestureReturnKeyWindow: NSWindow?
    private var gestureReturnApplication: NSRunningApplication?
    private var gestureHasEarlyFocus = false
    private struct DeferredOpeningGesture {
        let sample: ShelfPinchSnapshot
        let anchor: NSRect
        let screen: NSScreen
        let style: TaskbarStyle
        let latestSample: (() -> ShelfPinchSnapshot?)?
        let firstDisplayInput: (() -> ShelfPinchFirstDisplayInput?)?
        let expires: TimeInterval
    }
    private var deferredOpeningGesture: DeferredOpeningGesture?
    private var deferredOpeningTimeout: DispatchWorkItem?
    private var preparingGesture = false
    private var hiddenPreparation: DispatchWorkItem?
    private var hiddenContentPrepared = false
    private var preparingHiddenContent = false
    private var canonicalRootGridDimensions: (columns:Int,rows:Int) {
        layout.positions == nil ? configuration.defaultGridDimensions : (layout.placementContext.columns,layout.placementContext.rows)
    }
    private var establishedRootGrid: (columns: Int, rows: Int)?
    private var rootGridDimensions: (columns: Int, rows: Int) {
        if let canvas, occupied || preparingHiddenContent { return (canvas.rootGridColumns,canvas.rootGridRows) }
        return establishedRootGrid ?? configuration.gridDimensions(for: effectiveCanvasSize)
    }
    private var gestureWarmupTarget: (() -> (anchor: NSRect, screen: NSScreen)?)?
    private var nativeWindowNeedsRenewal = false

    private let genie: GenieEffect
    private let layerGenie = GenieLayerEffect()
    private var genieSurface: ShelfGenieSurface?
    private let preferLayerGenie: Bool
    private var layerGenieFailed = false
    private var layerGenieEnabled: Bool { (currentStyle.usesLiquidGlass || preferLayerGenie) && !layerGenieFailed && GenieLayerEffect.isAvailable }
    private var genieFailed = false
    private var genieFailureCount = 0
    private var animation: ShelfAnimation = .genie
    private(set) var centeredPresentation = false
    private(set) var allowTaskbarPinning = true
    private(set) var lastOutsideDismissUptime: TimeInterval?
    private var usesGenieAnimation: Bool { !centeredPresentation && animation.usesGenie }
    private var genieEnabled: Bool { usesGenieAnimation && !genieFailed && (layerGenieEnabled || (!currentStyle.usesLiquidGlass && GenieEffect.isAvailable)) && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var genieDuration: TimeInterval { 0.50 / animation.playbackRate }
    var genieAnimating: Bool { genie.isAnimating || layerGenie.isAnimating }
    var presentationDefersInventory: Bool { gestureSession != nil || revealSubmission != nil || revealMotion != nil || centeredRevealMotion != nil || genieAnimating || revealHost?.isRevealing == true }
    var presentationAnimating: Bool { presentationDefersInventory || launchDepartureActive }
    var animationDiagnostics: [String:Any] {
        let frames = genie.diagnostics
        return ["gestureActive":gestureSession != nil,"gestureVisibility":gestureSession?.playback.visibility ?? -1,
                "gestureProgress":gestureSession?.progress ?? -1,"gestureVelocity":gestureSession?.playback.velocity ?? 0,
                "gestureRequested":gestureSession?.playback.requestedProgress ?? -1,
                "gestureHasPresented":gestureSession?.hasPresented ?? false,
                "gestureReleasePath":gestureSession?.playback.releasePath ?? "none",
                "gestureDeferred":deferredOpeningGesture != nil,
                "selectedAnimation":animation.rawValue,"backend":genieEnabled ? (layerGenieEnabled ? "genieCoreAnimation" : "genie") : "coreAnimation", "animating":presentationAnimating,
                "meshKeyframes":layerGenie.keyframeCount,"meshPreparation":layerGenie.preparationDuration,
                "warpFailures":genieFailureCount,"lastWarpError":genie.lastWarpError.rawValue,
                "firstCallbackDelay":genieEnabled ? (layerGenieEnabled ? layerGenie.firstCallbackDelay : frames.firstCallbackDelay ?? 0) : 0,
                "frameCount":genieEnabled ? (layerGenieEnabled ? 0 : frames.frameCount) : 0,
                "maxCallbackGap":genieEnabled ? (layerGenieEnabled ? 0 : frames.maxCallbackGap) : 0,
                "maxTargetGap":genieEnabled ? (layerGenieEnabled ? 0 : frames.maxTargetGap) : 0,"repeatedTargets":genieEnabled ? (layerGenieEnabled ? 0 : frames.repeatedTargets) : 0,
                "maxWarpSubmission":genieEnabled ? (layerGenieEnabled ? 0 : frames.maxWarpSubmission) : 0,"lateSubmissions":genieEnabled ? (layerGenieEnabled ? 0 : frames.lateSubmissions) : 0]
    }
    private var pagePlayback: ShelfPagePlayback?
    private var configuration = ShelfConfiguration()
    private var alignment: TaskbarAlignment = .center
    private var shelfAppearance: ShelfAppearance = .dark
    private var pageMotion: ShelfPageMotion?
    private var opacity = 0.0
    private var storedRevealProgress = 0.0
    private(set) var revealProgress: Double {
        get {
            if layerGenie.isAnimating { return 1-layerGenie.progress }
            if let centered = centeredRevealMotion { return centered.sample(at:CACurrentMediaTime()) }
            return revealMotion?.sample(at:CACurrentMediaTime()).size ?? storedRevealProgress
        }
        set { storedRevealProgress = newValue }
    }
    private var revealFrame = NSRect.zero
    private var revealEnvelope = NSRect.zero
    private var revealHost: ShelfRevealHost?
    private(set) var launchDepartureActive = false
    func configure(_ value: ShelfConfiguration, alignment: TaskbarAlignment, appearance: ShelfAppearance = .dark, animation: ShelfAnimation = .genie, style: TaskbarStyle? = nil, showMostUsed: Bool? = nil, centeredPresentation: Bool = false, allowTaskbarPinning: Bool = true) {
        let geometryChanged = value != configuration || self.alignment != alignment || self.centeredPresentation != centeredPresentation
        let animationChanged = self.animation != animation
        let styleChanged = style.map { $0 != currentStyle } ?? false
        let backendChanged = style.map { $0.usesLiquidGlass != currentStyle.usesLiquidGlass } ?? false
        let mostUsedChanged = showMostUsed.map { $0 != self.showMostUsed } ?? false
        let pinningChanged = self.allowTaskbarPinning != allowTaskbarPinning
        guard geometryChanged || shelfAppearance != appearance || animationChanged || styleChanged || mostUsedChanged || pinningChanged else { return }
        if pinningChanged { self.allowTaskbarPinning = allowTaskbarPinning }
        if mostUsedChanged, let enabled = showMostUsed { setShowMostUsed(enabled) }
        guard geometryChanged || shelfAppearance != appearance || animationChanged || styleChanged else { return }
        if gestureSession != nil || deferredOpeningGesture != nil { cancelGesturePresentation(notify:true) }
        // A settled material switch also changes the effective animation. Keep
        // that panel/editor in place; only active motion needs cancellation.
        if (geometryChanged || (animationChanged && (!backendChanged || presentationAnimating))) && occupied { dismiss(.settings) }
        invalidateBrowseSceneCache()
        hiddenContentPrepared = false
        if geometryChanged { establishedRootGrid = nil }
        configuration = value; self.alignment = alignment; shelfAppearance = appearance; self.animation = animation; self.centeredPresentation = centeredPresentation
        if let style { currentStyle = style }
        if geometryChanged { canvas?.configuration = value }
        // Drop a cached icon plane so a material switch cannot retain old glass.
        if styleChanged || animationChanged || geometryChanged { genieSurface?.motionLayer.shouldRasterize = false }
        if backendChanged, let surface = genieSurface {
            genie.cancel(); layerGenie.cancel(); revealHost?.windowWarpActive = false
            surface.restoreForMaterialChange()
            if intent.wantsVisible {
                revealProgress = 1; opacity = 1
                _ = intent.presented(epoch:intent.presentationEpoch)
                if panel?.isKeyWindow == true, canvas?.search.activeEditor == nil {
                    canvas?.focusSearch(explicit:false)
                }
                flushDeferredPresentation()
            } else { finishClose(epoch:intent.presentationEpoch) }
        }
        canvas?.style(currentStyle,appearance: shelfAppearance,calibratedControls:usesGenieAnimation); genieSurface?.refreshBackdrop()
        if alertPopover.isShown {
            alertPopover.update(alerts:setupAlerts,usesLiquidGlass:canvas?.usesLiquidGlass ?? false,appearance:canvas?.effectiveAppearance)
        }
        scheduleHiddenPreparation()
    }
    private var gestureToken: UInt64?
    private var gestureInput: ShelfGestureInput?
    private var browseGestureOwner: ShelfBrowseGestureOwner?
    private var browseEdge: ShelfBrowseEdgeTransition?
    private var outerBounce: ShelfOuterEdgeBounce?
    private var browsePreview: ShelfBrowseScene?
    private var retiringBrowseScene: ShelfBrowseScene?
    private var warmBrowseScenes: [ShelfBrowseMode:ShelfBrowseScene] = [:]
    private var browseSceneRevision: UInt64 = 0
    private var browseWarmScheduled = false
    private func invalidateBrowseSceneCache() {
        browseSceneRevision &+= 1
        for scene in warmBrowseScenes.values where scene.stage.superview === canvas?.parkedBrowseHost {
            scene.stage.removeFromSuperview()
        }
        warmBrowseScenes.removeAll()
    }
    private var pendingListEvents: [NSEvent] = []
    private var suppressHorizontalMomentum = false
    private var cancelledBrowseInput = false
    private var wheelInput = ShelfWheelInput()
    private var dragID: String?
    private var dragCommitted = false
    private var dragOrigin: (String?,Int,String?)?
    private var renameID: String?
    private var contentProjectionRevision: UInt64 = 0
    private(set) var contentProjection = ShelfContentProjection()
    private var artworkUsers: [String:Set<Int>] = [:]
    private var scanAgain = false
    private var proofEvents: [[String:Any]] = []
    private lazy var callbackTrace = ShelfCallbackTrace(directory:directory)
    init(directory: URL, proof: Bool = false, catalogueProvider: ApplicationIndex? = nil, storage: ShelfSnapshotWriter? = nil, applicationLauncher: ((URL, @escaping @MainActor (Error?) -> Void) -> Void)? = nil, requiresSpaceSwitch: ((URL) -> Bool)? = nil, genieEffect: GenieEffect? = nil, categoryStorage: ShelfCategoryStore? = nil, artworkProvider: ArtworkQueue? = nil,
         gestureReduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }) {
        self.genie = genieEffect ?? GenieEffect()
        readGestureReduceMotion = gestureReduceMotion
        preferLayerGenie = genieEffect == nil
        self.requiresSpaceSwitch = requiresSpaceSwitch ?? ShelfLaunchSpacePolicy.requiresSwitch
        self.applicationLauncher = applicationLauncher ?? { url, completion in
            let configuration = NSWorkspace.OpenConfiguration(); configuration.activates = true
            NSWorkspace.shared.openApplication(at:url,configuration:configuration) { _,error in
                Task { @MainActor in completion(error) }
            }
        }
        self.directory = directory; browsePreferences = ShelfBrowsePreferences.load(from:directory.appendingPathComponent("shelf-browse.json")); artwork = artworkProvider ?? ArtworkQueue(directory: directory.appendingPathComponent("shelf-icons-v1"))
        categoryStore = categoryStorage ?? ShelfCategoryStore(url:directory.appendingPathComponent("category-groups.json"))
        index = catalogueProvider ?? ApplicationIndex(directory: directory)
        writer = storage ?? ShelfSnapshotWriter(url: directory.appendingPathComponent("launcher-layout.json"))
        metrics = ShelfMetrics(enabled: proof)
    }
    deinit { memoryPressure?.cancel(); idleReclaimWork?.cancel(); usageSeedTask?.cancel() }
    var occupied: Bool { presence.occupiesTaskbar }
    var artworkDiagnostics: [String:Int] { artwork.diagnostics }
    var displayID: UInt32? { presence.displayID }
    func start() {
        guard intent.lifecycle == .stopped else { return }
        categoryCatalogueReady = false
        intent.start(); artwork.resume(); onPresenceChange?(presence)
        let generation = intent.generation
        artwork.shouldDefer = { [weak self] in self?.presentationAnimating == true }
        artwork.delivered = { [weak self] keys in self?.applyPreparedArtwork(keys) }
        discovery = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let category = await categoryStore.load()
            guard intent.generation == generation, intent.lifecycle == .running else { return }
            categoryLoaded = true; acceptCategorySnapshot(category)
            if !loaded {
                let saved = await writer.load()
                guard intent.generation == generation, intent.lifecycle == .running else { return }
                layout = saved.layout; loadError = saved.error; loaded = true
                if loadError != nil {
                    pendingLoadFailurePrompt = true
                    drainPendingFailurePrompts()
                }
            }
            if showMostUsed && !usageLoaded {
                let url = usageURL
                let pendingSave = usageSaveTask
                let loadedUsage: Result<ShelfUsageHistory?, Error> = await Task.detached(priority: .utility) {
                    await pendingSave?.value
                    do { return .success(try ShelfUsageHistory.load(from: url)) }
                    catch { return .failure(error) }
                }.value
                guard intent.generation == generation, intent.lifecycle == .running else { return }
                if showMostUsed && !usageLoaded {
                    usageLoaded = true
                    switch loadedUsage {
                    case .success(let saved?):
                        usageHistory = saved
                        usageLoadFailed = false
                        needsSpotlightUsageSeed = false
                    case .success(nil):
                        usageHistory = ShelfUsageHistory()
                        usageLoadFailed = false
                        needsSpotlightUsageSeed = true
                    case .failure(let error):
                        NSLog("Failed to load %@: %@", url.path, error.localizedDescription)
                        usageHistory = ShelfUsageHistory()
                        usageLoadFailed = true
                        needsSpotlightUsageSeed = false
                    }
                }
            }
            let cached = await index.cached()
            guard intent.generation == generation, intent.lifecycle == .running else { return }
            // Start scanning before the first AppKit layout so a cold window
            // cannot hold up discovery. Cached apps remain available immediately.
            async let scan = index.scan()
            applyCatalogue(cached)
            if !usesGenieAnimation && panel == nil {
                makePanel()
                canvas?.layoutSubtreeIfNeeded()
            }
            let scanned = await scan
            guard intent.generation == generation, intent.lifecycle == .running else { return }
            discovery = nil; applyCatalogue(scanned,applyPreset: true,confirmed: await index.lastScanComplete)
            if scanAgain { scanAgain = false; requestScan() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace,NSWorkspace.activeSpaceDidChangeNotification) { [weak self] in self?.dismiss(.spaceChanged) }
        observeNotification(workspace,NSWorkspace.didActivateApplicationNotification) { [weak self] note in
            guard let self else { return }
            let running = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication) ?? NSWorkspace.shared.frontmostApplication
            if let appID = self.usageAppID(for: running) {
                self.recordUsage(appID: appID)
            }
            self.recordEvent("workspaceActivation",details: ["frontPID":NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1,"frontBundle":NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"])
            // Activation notifications can precede the key-window handoff, and
            // a nonactivating panel can remain key over another active app.
            // Do not abort a folder-close animation while this panel still owns input.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.occupied,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
                // The launch completion chooses the launch-specific exit. Activation
                // may arrive before that callback or while its animation is running.
                if self.intent.launch != nil || self.launchDepartureActive || self.authorizingRemoval { return }
                if self.canvas?.closingFolder == true, self.panel?.isKeyWindow == true { return }
                self.dismiss(.outsideInteraction)
            }
        }
        observeNotification(workspace,NSWorkspace.didLaunchApplicationNotification) { [weak self] note in
            guard let self else { return }
            if let appID = self.usageAppID(for: note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication) {
                self.recordUsage(appID: appID)
            }
            self.requestScan()
        }
        for name in [NSWorkspace.didTerminateApplicationNotification,NSWorkspace.didMountNotification,NSWorkspace.didUnmountNotification] {
            observe(workspace,name) { [weak self] in self?.requestScan() }
        }
        observe(workspace,NSWorkspace.accessibilityDisplayOptionsDidChangeNotification) { [weak self] in
            self?.accessibilityDisplayChanged()
        }
        if memoryPressure == nil {
            let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.critical], queue: .main)
            pressure.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let event = DispatchSource.MemoryPressureEvent(rawValue: self.memoryPressure?.data ?? 0)
                    self.handleMemoryPressure(event)
                }
            }
            memoryPressure = pressure
            pressure.resume()
        }
    }
    private func accessibilityDisplayChanged() {
        if gestureSession != nil { accessibilityAppearancePending = true; return }
        accessibilityAppearancePending = false
        canvas?.style(currentStyle,appearance:shelfAppearance,calibratedControls:usesGenieAnimation); genieSurface?.refreshBackdrop()
        if readGestureReduceMotion() {
            cancelRevealSubmission(); revealMotion = nil; centeredRevealMotion = nil; gesturePulse?.invalidate(); gesturePulse = nil; cancelGenie(); canvas?.cancelContentMotion()
            if intent.wantsVisible {
                revealProgress = 1; settleReveal()
                _ = intent.presented(epoch: intent.presentationEpoch)
                flushDeferredPresentation()
            } else { finishClose(epoch: intent.presentationEpoch) }
            interruptPagePlayback(); intent.settle(epoch: intent.navigationEpoch); syncNavigation()
        }
    }
    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor () -> Void) {
        tokens.append((center,center.addObserver(forName: name,object: nil,queue: .main) { _ in MainActor.assumeIsolated { action() } }))
    }
    private func observeNotification(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor (Notification) -> Void) {
        tokens.append((center,center.addObserver(forName: name,object: nil,queue: .main) { note in MainActor.assumeIsolated { action(note) } }))
    }
    private func requestScan() {
        rescanWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.intent.lifecycle == .running else { return }
            if self.discovery != nil { self.scanAgain = true; return }
            let generation = self.intent.generation
            self.discovery = Task(priority: .utility) { [weak self] in
                guard let self else { return }; let values = await self.index.scan()
                guard self.intent.generation == generation, self.intent.lifecycle == .running else { return }
                self.discovery = nil; self.applyCatalogue(values,applyPreset: true,confirmed: await self.index.lastScanComplete)
                if self.scanAgain { self.scanAgain = false; self.requestScan() }
            }
        }
        rescanWork = work; DispatchQueue.main.asyncAfter(deadline: .now()+0.4,execute: work)
    }
    func applyCatalogue(_ incoming: [ShelfApplication], applyPreset: Bool = false, confirmed: Bool = false) {
        defer { if applyPreset || !incoming.isEmpty || gestureWarmupTarget != nil { scheduleHiddenPreparation() } }
        let current = Dictionary(incoming.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
        if confirmed {
            catalogueAdmissionOrder = catalogueAdmissionOrder.filter { current[$0] != nil }
            let seen = Set(catalogueAdmissionOrder)
            catalogueAdmissionOrder += incoming.map(\.id).filter { !seen.contains($0) }
        }
        let seen = Set(catalogueAdmissionOrder)
        let values = catalogueAdmissionOrder.compactMap { current[$0] } + incoming.filter { !seen.contains($0.id) }
        // An empty launch has no existing grid to protect. Populate it once
        // as soon as discovery completes, on the same fixed-size icon plane.
        let initialGrid = catalogue.isEmpty && !values.isEmpty && intent.wantsVisible &&
            (revealSubmission != nil || revealMotion != nil || centeredRevealMotion != nil) && !usesGenieAnimation
        if intent.drag != nil || (presentationAnimating && !initialGrid) || horizontalMotionActive || canvas?.closingFolder == true || categoryBusy {
            deferredCatalogue = (values,applyPreset || deferredCatalogue?.preset == true,confirmed)
            return
        }
        let applyPreset = applyPreset || deferredCatalogue?.preset == true
        deferredCatalogue = nil
        var organizationChanged = false
        if confirmed, loaded, loadError == nil, saveError == nil {
            var cleaned = layout.removingUninstalled(keeping:Set(values.map(\.id)))
            // Preserve page membership before filling gaps within each page.
            // Removing an app must not pull items across subsequent pages.
            if cleaned.root != layout.root {
                let dimensions = canonicalRootGridDimensions
                let canonical = layout.positions == nil ? layout.projectedGrid(columns:dimensions.columns,rows:dimensions.rows) : layout
                cleaned = canonical.removingUninstalled(keeping:Set(values.map(\.id)))
                let pending = Set(canonical.pendingApplications ?? [])
                let existingIDs = canonical.root.filter { !pending.contains($0) }
                let grid = ShelfGrid(footprints:existingIDs.map { canonical.canonicalFootprint(for:$0) },columns:dimensions.columns,rows:dimensions.rows,anchors:existingIDs.map { canonical.positions?[$0] })
                let retained = Set(cleaned.root)
                cleaned.positions = Dictionary(uniqueKeysWithValues:zip(existingIDs,grid.placements).filter { retained.contains($0.0) }.map { ($0.0,$0.1.position) })
                var existing = cleaned
                existing.root.removeAll { pending.contains($0) }
                cleaned.positions = existing.fillingCanonicalGaps().positions
            }
            if layout.applePresetApplied {
                if layout.positions != nil || establishedRootGrid != nil {
                    let grid = canonicalRootGridDimensions
                    cleaned = cleaned.admittingApplications(values.map(\.id),columns:grid.columns,rows:grid.rows)
                } else {
                    cleaned = cleaned.recordingApplications(values.map(\.id))
                }
            }
            if cleaned != layout {
                layout = cleaned; sequence &+= 1; organizationChanged = true
                enqueueSave(cleaned,sequence:sequence)
            }
        }
        if confirmed, showMostUsed, usageLoaded {
            let validIDs = Set(values.map(\.id))
            if usageHistory.prune(keeping: validIDs) {
                enqueueUsageSave()
                invalidateBrowseSceneCache()
            }
        }
        let changed = catalogue != values
        if confirmed { categoryCatalogueReady = true }
        if changed { librarySnapshot = nil; cachedSections = nil }
        let needsPreset = applyPreset && loaded && loadError == nil && !layout.applePresetApplied && !values.isEmpty
        guard changed || needsPreset || organizationChanged else {
            if confirmed { synchronizeCategories() }
            scheduleSpotlightUsageSeedIfNeeded()
            artwork.retryFailuresIfDue(); return
        }
        hiddenContentPrepared = false
        invalidateBrowseSceneCache()
        let presentationChanged = catalogue.count != values.count || !zip(catalogue,values).allSatisfy { $0.hasSamePresentation(as: $1) }
        if changed {
            catalogue = values; browsingSnapshot = nil
            apps = Dictionary(values.map { ($0.id,$0) },uniquingKeysWith: { first,_ in first })
            if let current = sessionMostUsedIDs {
                if current.isEmpty && !values.isEmpty {
                    sessionMostUsedIDs = nil
                } else if current.contains(where: { apps[$0] == nil || hiddenApplications.contains($0) }) {
                    sessionMostUsedIDs = nil
                }
            }
        }
        scheduleSpotlightUsageSeedIfNeeded()
        if confirmed { synchronizeCategories() }
        if applyPreset, loaded, loadError == nil, !layout.applePresetApplied, !values.isEmpty {
            let preset = ShelfApplePreset.apply(to: layout.browsing(appending: values.map(\.id)),installedIDs: values.map(\.id))
            layout = preset; layout.applePresetApplied = true
            sequence &+= 1; enqueueSave(layout,sequence: sequence)
            if intent.folder == nil && intent.query.isEmpty {
                intent.rootPage = 0; intent.rootFocus = nil; intent.page = 0; intent.target = 0; intent.offset = 0; intent.focus = nil
            }
        }
        if changed {
            artwork.preload(values, prioritizing: entryPageArtworkIDs())
        }
        if occupied && !launchDepartureActive {
            if presentationChanged || needsPreset || organizationChanged { project() } else { deliverArtwork() }
        }
    }
    private func browsing(mode:ShelfBrowseMode) -> ShelfArrangement {
        if mode == .categories {
            let metrics = canvas?.categoryGridMetrics ?? ShelfCanvas.categoryGridMetrics(for: effectiveCanvasSize)
            let dimensions = (columns:metrics.gridColumns,rows:metrics.gridRows)
            if let librarySnapshot, librarySnapshotGrid?.columns == dimensions.columns, librarySnapshotGrid?.rows == dimensions.rows { return librarySnapshot }
            let effective = metrics.effectiveSize(for:browsePreferences.categorySize)
            let placement: ShelfCategoryGridPlacement?
            var tree: ShelfArrangement
            if customCategories, let custom = categorySnapshot.state.custom {
                tree = custom.projection(ShelfLibrary.categoryApplications(catalogue),size:effective)
                placement = custom.placement
            } else {
                tree = ShelfLibrary.categories(catalogue,size:effective,order:browsePreferences.categoryOrder)
                placement = browsePreferences.categoryPlacement
            }
            if effective == .eighteen {
                let visibleIDs = tree.visibleItems(in:nil,hiding:hiddenApplications)
                let counts = visibleIDs.map { tree.visibleItems(in:$0,hiding:hiddenApplications).count }
                let resolved = metrics.sizes(forAppCounts:counts,requested:.eighteen)
                for (id,size) in zip(visibleIDs,resolved) { tree.folders[id]?.size = size }
                tree.recordPlacement([:],columns:dimensions.columns,rows:dimensions.rows)
            } else {
                tree.recordPlacement(placement?.positions(for:tree.root,columns:dimensions.columns,rows:dimensions.rows,size:effective) ?? [:],columns:dimensions.columns,rows:dimensions.rows)
            }
            librarySnapshotGrid = dimensions
            librarySnapshot = tree
            return tree
        }
        let columns = rootGridDimensions.columns, rows = rootGridDimensions.rows
        if let browsingSnapshot, browsingSnapshot.columns == columns, browsingSnapshot.rows == rows { return browsingSnapshot.tree }
        let tree = layout.admittingApplications(catalogue.map(\.id),columns:columns,rows:rows).projectedGrid(columns:columns,rows:rows)
        browsingSnapshot = (tree,ShelfArrangementIndex(tree),columns,rows)
        return tree
    }
    private func acceptCategorySnapshot(_ snapshot: ShelfCategorySnapshot, deferDuringMotion: Bool = false) {
        guard snapshot.revision >= categorySnapshot.revision else { return }
        let hiddenChanged = categorySnapshot.state.hiddenApplications != snapshot.state.hiddenApplications
        categorySnapshot = snapshot; categoryError = snapshot.loadError; librarySnapshot = nil
        if hiddenChanged {
            if !occupied || sessionMostUsedIDs?.contains(where: { snapshot.state.hiddenApplications.contains($0) }) == true {
                sessionMostUsedIDs = nil
            }
        }
        if snapshot.loadError == nil { pendingCategoryFailurePrompt = nil; pendingCategoryFailureIsReconcile = false }
        cachedSections = nil; invalidateBrowseSceneCache()
        canvas?.configureCategoryEditing(available:categoryControlsReady)
        notifyCategoriesChanged()
        if occupied {
            let canProject = deferDuringMotion ? canProjectCategoryChanges : (intent.drag == nil && !presentationAnimating)
            if canProject {
                deferredCategoryProjection = false
                project()
            } else {
                deferredCategoryProjection = true
            }
        }
    }
    private func synchronizeCategories() {
        guard categoryControlsReady, let custom = categorySnapshot.state.custom,
              catalogue.contains(where:{ custom.assignments[$0.id] == nil }) else {
            notifyCategoriesChanged(); return
        }
        _ = beginCategoryCommand(.reconcile)
    }
    private func notifyCategoriesChanged() {
        categoryUIRevision &+= 1
        onCategoriesChanged?()
    }
    func refreshCategoryCatalogue() { artwork.resume(); requestScan() }
    @discardableResult func changeCategories(_ command: ShelfCategoryCommand) async -> Bool {
        guard let task = beginCategoryCommand(command) else { return false }
        return await task.value
    }
    private func beginCategoryCommand(_ command: ShelfCategoryCommand,
                                      optimistic: ShelfCategoryState? = nil) -> Task<Bool,Never>? {
        guard categoryControlsReady else { return nil }
        let previous = categorySnapshot
        let records = ShelfLibrary.categoryApplications(catalogue)
        let order = browsePreferences.categoryOrder, placement = browsePreferences.categoryPlacement
        let isReconcile: Bool
        let cancelsPendingAI: Bool
        switch command {
        case .reconcile, .assignNewApplications:
            isReconcile = true; cancelsPendingAI = false
        case .reset, .applyLayout, .grouping(.automatic):
            isReconcile = false; cancelsPendingAI = true; lastPresentedReconcileError = nil
        case let .newApplications(policy) where policy != .appleIntelligence:
            isReconcile = false; cancelsPendingAI = true; lastPresentedReconcileError = nil
        default:
            isReconcile = false; cancelsPendingAI = false; lastPresentedReconcileError = nil
        }
        categoryBusy = true; categoryError = nil; pendingCategoryFailurePrompt = nil; pendingCategoryFailureIsReconcile = false
        canvas?.suspendPointerLight()
        if let optimistic {
            categorySnapshot = .init(state:optimistic,revision:previous.revision,loadError:nil)
            librarySnapshot = nil; invalidateBrowseSceneCache()
        }
        canvas?.configureCategoryEditing(available:false); notifyCategoriesChanged()
        let task = Task { [weak self] in
            guard let self else { return false }
            defer {
                categoryBusy = false
                canvas?.configureCategoryEditing(available:categoryControlsReady)
                notifyCategoriesChanged(); flushDeferredPresentation()
            }
            do {
                var currentRecords = records
                if case .reset = command {
                    let fresh = try await index.completeScan()
                    guard intent.lifecycle == .running else { return false }
                    // Keep the projection in step with the catalogue used by
                    // the reset. Busy defers its publication until this saves.
                    applyCatalogue(fresh,applyPreset:true,confirmed:true)
                    currentRecords = ShelfLibrary.categoryApplications(fresh)
                }
                let result = try await categoryStore.update(command,apps:currentRecords,order:order,placement:placement)
                lastPresentedReconcileError = nil
                if cancelsPendingAI { cancelNewAppAICategorization() }
                let deferDuringMotion: Bool
                if case .assignNewApplications = command { deferDuringMotion = true } else { deferDuringMotion = false }
                acceptCategorySnapshot(result, deferDuringMotion: deferDuringMotion)
                if !result.newlyReconciledOtherIDs.isEmpty {
                    enqueueNewAppAICategorization(result.newlyReconciledOtherIDs)
                }
                if case let .visibility(ids, hidden) = command { onVisibilityUpdated?(ids, hidden) }
                return true
            } catch {
                if optimistic != nil { acceptCategorySnapshot(previous) }
                let message = L10n.fmt("Categories were not saved. Your previous categories were kept. %@", error.localizedDescription)
                categoryError = message
                if (intent.wantsVisible || occupied), (!isReconcile || message != lastPresentedReconcileError) {
                    pendingCategoryFailurePrompt = message
                    pendingCategoryFailureIsReconcile = isReconcile
                }
                if occupied, intent.drag == nil { project() }
                return false
            }
        }
        categoryTask = task; return task
    }
    private func cancelNewAppAICategorization() {
        newAppAIWorkerToken &+= 1
        newAppAITask?.cancel()
        newAppAITask = nil
        pendingNewAppAIIDs.removeAll()
    }
    private func enqueueNewAppAICategorization(_ ids: [String]) {
        guard intent.lifecycle == .running,
              ShelfAIAvailability.current.isAvailable,
              categorySnapshot.state.grouping == .custom,
              categorySnapshot.state.newApplications == .appleIntelligence else { return }
        pendingNewAppAIIDs.formUnion(ids)
        guard newAppAITask == nil else { return }
        newAppAIWorkerToken &+= 1
        let token = newAppAIWorkerToken
        newAppAITask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.newAppAIWorkerToken == token { self.newAppAITask = nil }
            }
            while !Task.isCancelled, self.newAppAIWorkerToken == token,
                  self.intent.lifecycle == .running, !self.pendingNewAppAIIDs.isEmpty {
                let batchIDs = self.pendingNewAppAIIDs
                self.pendingNewAppAIIDs.removeAll()
                guard self.categorySnapshot.state.grouping == .custom,
                      self.categorySnapshot.state.newApplications == .appleIntelligence,
                      let layout = self.categorySnapshot.state.custom else { break }
                let allApps = self.catalogue
                let newApps = allApps.filter {
                    batchIDs.contains($0.id) && layout.assignments[$0.id] == ShelfCategoryLayout.otherID
                }
                guard !newApps.isEmpty else { continue }
                let mapping = await ShelfAICategorizer.classifyNewApps(newApps, existingLayout: layout, allApps: allApps)
                guard !Task.isCancelled, self.newAppAIWorkerToken == token,
                      self.intent.lifecycle == .running, !mapping.isEmpty else { continue }
                while self.categoryBusy, !Task.isCancelled, self.newAppAIWorkerToken == token {
                    guard let active = self.categoryTask else { break }
                    _ = await active.value
                }
                guard !Task.isCancelled, self.newAppAIWorkerToken == token,
                      self.intent.lifecycle == .running,
                      self.categorySnapshot.state.grouping == .custom,
                      self.categorySnapshot.state.newApplications == .appleIntelligence else { break }
                _ = await self.changeCategories(.assignNewApplications(mapping))
            }
        }
    }
    func retryCategoryLoad() async {
        guard !categoryBusy else { return }
        lastPresentedReconcileError = nil
        let snapshot = await categoryStore.load(retry:true)
        categoryLoaded = true; acceptCategorySnapshot(snapshot)
        if categoryControlsReady { _ = await changeCategories(.reconcile) }
    }
    private func saveBrowsePreferences() {
        let value = browsePreferences, url = browsePreferencesURL, previous = browseSave
        browseSave = Task.detached(priority:.utility) {
            await previous?.value
            do {
                try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
                try JSONEncoder().encode(value).write(to:url,options:.atomic)
            } catch { NSLog("Could not save App Panel browsing preferences: %@",error.localizedDescription) }
        }
    }
    func switchBrowseMode(_ mode:ShelfBrowseMode) {
        guard mode != browsePreferences.mode, intent.drag == nil, activeDialog == nil, !removingApp, canvas?.composing != true else { return }
        canvas?.cancelCategoryDensityMotion()
        cancelBrowseGesture(resumePendingPage:false)
        let prepared = canvas?.canAdoptBrowseScene == true ? buildBrowseScene(for:mode,entryFrom:nil) : nil
        if let canvas {
            performBrowseChange(on:canvas,to:mode,prepared:prepared,entryPage:nil)
        } else { applyBrowseMode(mode,prepared:prepared) }
    }
    private func performBrowseChange(on canvas:ShelfCanvas,to mode:ShelfBrowseMode,prepared:ShelfBrowseScene?,entryPage:Int?) {
        if pagePlayback != nil {
            interruptPagePlayback()
            syncNavigation()
        }
        let modes = ShelfBrowseMode.allCases
        let adjacent = abs(modes.firstIndex(of:mode)!-modes.firstIndex(of:browsePreferences.mode)!) == 1
        canvas.performBrowseChange(to:mode,targetPages:prepared?.pages,targetPage:prepared?.page,
                                   targetLetters:prepared?.availableLetters,retiredScene:prepared,
                                   finished:{ [weak self] in self?.retireBrowseScene($0) },
                                   commitTakeover:adjacent && prepared != nil ? makeProgrammaticTakeoverCommit() : nil) {
            applyBrowseMode(mode,prepared:prepared,entryPage:entryPage)
            browsePreview = adjacent ? prepared : nil
            retiringBrowseScene = prepared
        }
    }
    private func applyBrowseMode(_ mode:ShelfBrowseMode,prepared:ShelfBrowseScene? = nil,entryPage:Int? = nil) {
        let keepSearchFocus = canvas?.keyboardFocusVisible == false &&
            canvas?.folderPresented == false &&
            canvas?.search.activeEditor != nil &&
            canvas?.search.text.isEmpty == true &&
            canvas?.search.activeEditor?.string.isEmpty == true
        if canvas?.verticalList == true { listScroll = canvas?.listScrollY ?? 0 }
        cancelNavigation(); queryWork?.cancel()
        canvas?.cancelContentMotion(); canvas?.setEditingApps(false)
        if !intent.query.isEmpty { intent.search("") }
        if intent.folder != nil { intent.back() }
        // During a settle, focus already belongs to the destination page.
        browseBookmarks[browsePreferences.mode] = (intent.target,intent.page == intent.target ? intent.focus : nil)
        browsePreferences.mode = mode
        canvas?.search.text = ""
        let bookmark = browseBookmarks[mode]
        let requestedPage = max(0,entryPage ?? bookmark?.page ?? 0)
        let targetPage = prepared.map { min(requestedPage,max(0,$0.pages-1)) } ?? requestedPage
        let targetFocus = entryPage == nil || bookmark?.page == targetPage ? bookmark?.focus : nil
        intent.cancelPointer(); intent.folder = nil; intent.page = targetPage; intent.target = targetPage
        intent.rootPage = targetPage; intent.focus = targetFocus; intent.offset = Double(targetPage)
        if let prepared {
            let selectable: (ShelfTileContent) -> Bool = { $0.presentation != .letterHeader }
            let resolvedFocus = targetFocus.flatMap { id in prepared.items.contains { $0.id == id && selectable($0) } ? id : nil }
                ?? prepared.pageLayout.geometry.indices(on:targetPage).first(where: { prepared.items.indices.contains($0) && selectable(prepared.items[$0]) }).map { prepared.items[$0].id }
                ?? prepared.items.first(where: selectable)?.id
            prepared.selected = resolvedFocus
            prepared.projection.selection = resolvedFocus
            let incomingProjection = prepared.projection
            let incomingRevision = prepared.revision
            let outgoing = contentProjection
            let outgoingRevision = contentProjectionRevision
            canvas?.adoptBrowseScene(prepared)
            if let canvas, !canvas.verticalList {
                intent.offset = canvas.offset
            }
            prepared.projection = outgoing
            prepared.revision = outgoingRevision
            contentProjectionRevision = incomingRevision
            saveBrowsePreferences(); project(prepared:incomingProjection)
        } else {
            saveBrowsePreferences(); project()
            intent.rootPage = intent.page
            if let canvas {
                let items = contentProjection.items
                let indices = canvas.pageLayout.geometry.indices(on:intent.page)
                let onPage = indices.contains { items.indices.contains($0) && items[$0].id == intent.focus }
                if !onPage {
                    let resolved = indices.first.flatMap { items.indices.contains($0) ? items[$0].id : nil } ?? items.first?.id
                    intent.focus = resolved
                    contentProjection.selection = resolved
                    if let resolved { canvas.select(resolved) }
                }
            }
        }
        intent.rootFocus = intent.focus
        if !keepSearchFocus {
            canvas?.window?.makeFirstResponder(canvas?.content)
        }
    }
    func setCategorySize(_ size:ShelfFolderSize) {
        guard size != .small, size != .twentySeven, intent.drag == nil else { return }
        if size == .eighteen && canvas?.categoryEighteenAvailable == false { return }
        guard size != browsePreferences.categorySize else { return }
        let previousSize = browsePreferences.categorySize
        let isFourNineToggle = (previousSize == .four && size == .nine) || (previousSize == .nine && size == .four)
        let activeFullCardMorph = canvas?.categoryDensityMorph?.isFullCardMorph == true
        let usePerIconMorph = isFourNineToggle && !activeFullCardMorph
        let beforeSnapshot = (!usePerIconMorph && occupied && browsePreferences.mode == .categories && intent.folder == nil && intent.query.isEmpty)
            ? canvas?.captureCategoryDensitySnapshot() : nil
        cancelNavigation()
        if usePerIconMorph, let canvas,
           abs(intent.offset-Double(intent.page)) > 0.001 || intent.target != intent.page {
            let page = min(max(0,Int(intent.offset.rounded())),max(0,canvas.pages-1))
            intent.navigate(to:page,pages:canvas.pages,visual:Double(page))
            intent.settle(epoch:intent.navigationEpoch)
            syncNavigation()
        }
        if !usePerIconMorph { canvas?.cancelCategoryDensityMotion(notify:false) }
        browsePreferences.categorySize = size; librarySnapshot = nil
        if let stale = warmBrowseScenes.removeValue(forKey:.categories), stale.stage.superview === canvas?.parkedBrowseHost {
            stale.stage.removeFromSuperview()
        }
        for key in warmBrowseScenes.keys { warmBrowseScenes[key]?.categorySize = size }
        saveBrowsePreferences()
        project(animateCategoryDensity:usePerIconMorph)
        if !usePerIconMorph { reflow() }
        if !usePerIconMorph, let beforeSnapshot, occupied {
            canvas?.animateCategoryDensityTransition(from:beforeSnapshot)
        }
    }
    @discardableResult func trackGesture(_ sample: ShelfPinchSnapshot, at anchor: NSRect, on screen: NSScreen, style: TaskbarStyle,
                                        latestSample: (() -> ShelfPinchSnapshot?)? = nil,
                                        firstDisplayInput: (() -> ShelfPinchFirstDisplayInput?)? = nil) -> Bool {
        var pose = sample
        var refreshedDuringPreparation = false
        guard let direction=sample.direction else { return false }
        if sample.phase == .cancelled {
            if deferredOpeningGesture?.sample.token == sample.token { clearDeferredOpening(); return true }
            guard gestureSession?.token == sample.token else { return false }
            cancelGesturePresentation(notify:false)
            return true
        }
        if let session = gestureSession, session.token == sample.token, session.playback.releaseTarget != nil {
            // A display pulse may observe the raw terminal before its mailbox
            // delivery. Acknowledge that delivery without releasing twice.
            return sample.phase == .ended
        }
        let startingVisibility = direction == .inward ? 0.0 : 1.0
        if let session=gestureSession, session.token != sample.token {
            if let target=session.playback.releaseTarget {
                guard sample.ownsGesture, target == startingVisibility, let panel else { return false }
                let reduced = readGestureReduceMotion()
                let limit = reduced ? 0 : ShelfGestureOverpull.limit(frame:revealFrame)
                if reduced != session.playback.reduced {
                    let envelope = reduced ? revealFrame.insetBy(dx:-ShelfReveal.shadowInset,dy:-ShelfReveal.shadowInset)
                        : ShelfGestureOverpull.envelope(frame:revealFrame,limit:limit,shadowInset:ShelfGestureOverpull.shadowPadding)
                    settleReveal(visibleOpacity:session.playback.visibility,envelope:envelope)
                }
                startGesturePlayback(sample.token,direction:direction,from:session.playback.visibility,panel:panel,
                                     overpullLimit:limit,reduced:reduced,
                                     progress:reduced ? 1 : session.progress,velocity:reduced || session.playback.reduced ? 0 : session.playback.velocity,
                                     hasPresented:session.hasPresented || session.playback.visibility > 0,latestSample:latestSample,
                                     needsOpeningFocus:session.needsOpeningFocus)
                revealHost?.beginGesturePresentation(reduced:reduced)
                revealHost?.setGesturePose(progress:reduced ? 1 : session.progress,alpha:session.playback.visibility)
            } else {
                cancelGesturePresentation(notify:false)
            }
        }
        var initializeHidden = false
        if gestureSession == nil {
            guard sample.ownsGesture, intent.lifecycle == .running,
                  direction == .inward ? !intent.wantsVisible : intent.wantsVisible else { return false }
            if direction == .inward, sample.phase == .ended, !sample.releasesVisible {
                if deferredOpeningGesture?.sample.token == sample.token { clearDeferredOpening() }
                onGestureSettled?(sample.token)
                return true
            }
            // A non-pinch close may use a nonuniform warp that cannot be mapped
            // onto the centered pinch scale. Finish it before showing a new pose.
            if direction == .inward, panel?.isVisible == true, presentationAnimating {
                let now = ProcessInfo.processInfo.systemUptime
                let received = sample.terminalReceivedTime ?? sample.receivedTime ?? now
                let expires = min(now,received)+0.75
                guard expires > now else {
                    if deferredOpeningGesture?.sample.token == sample.token { clearDeferredOpening() }
                    onGestureSettled?(sample.token)
                    return true
                }
                let record = deferredOpeningGesture?.sample.token != sample.token
                    || deferredOpeningGesture?.sample.phase != sample.phase
                deferredOpeningGesture = .init(sample:sample,anchor:anchor,screen:screen,style:style,
                                               latestSample:latestSample,firstDisplayInput:firstDisplayInput,expires:expires)
                deferredOpeningTimeout?.cancel()
                let timeout = DispatchWorkItem { [weak self] in
                    guard let self, self.deferredOpeningGesture?.sample.token == sample.token,
                          self.deferredOpeningGesture?.expires == expires else { return }
                    self.clearDeferredOpening(); self.onGestureSettled?(sample.token)
                }
                deferredOpeningTimeout = timeout
                DispatchQueue.main.asyncAfter(deadline:.now()+expires-now,execute:timeout)
                if record { recordEvent("gestureDeferred",details:["token":sample.token,"phase":String(describing:sample.phase)]) }
                return true
            }
            initializeHidden = direction == .inward && (panel?.isVisible != true || panel?.alphaValue == 0)
            recordEvent("gesturePreparationStarted",details:["token":sample.token,"phase":String(describing:sample.phase),
                          "hardwareTime":sample.inputTime ?? -1,"inputReceivedAt":sample.receivedTime ?? -1])
            let interruptedCentered = direction == .outward ? centeredRevealMotion?.sample(at:CACurrentMediaTime()) : nil
            cancelRevealSubmission(); revealMotion = nil; centeredRevealMotion = nil; gesturePulse?.invalidate(); gesturePulse = nil; cancelGenie(preservingGlass:direction == .outward); revealHost?.cancelReveal(); revealHost?.cancelDeparture()
            if direction == .inward {
                preparingGesture=true; toggle(at:anchor,on:screen,style:style,preserveBrowsePosition:true); preparingGesture=false
            }
            guard let panel else { return false }
            let reduced = readGestureReduceMotion()
            let initialVisibility = interruptedCentered ?? startingVisibility
            let initialProgress = reduced ? (interruptedCentered != nil ? 1 : startingVisibility) : initialVisibility
            let limit = reduced ? 0 : ShelfGestureOverpull.limit(frame:revealFrame)
            let envelope = reduced ? revealFrame.insetBy(dx:-ShelfReveal.shadowInset,dy:-ShelfReveal.shadowInset)
                : ShelfGestureOverpull.envelope(frame:revealFrame,limit:limit,shadowInset:ShelfGestureOverpull.shadowPadding)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            measureGesturePreparation("gestureEnvelope",active:true) { settleReveal(visibleOpacity:initialVisibility,envelope:envelope,draw:direction != .inward && interruptedCentered == nil) }
            if direction == .inward {
                measureGesturePreparation("project",active:true) { project() }
            }
            revealHost?.setHeaderVisible(true)
            revealHost?.beginGesturePresentation(reduced:reduced)
            if interruptedCentered != nil {
                revealHost?.setGesturePose(progress:initialProgress,alpha:initialVisibility)
            }
            revealProgress = initialVisibility
            startGesturePlayback(sample.token,direction:direction,from:initialVisibility,panel:panel,
                                 overpullLimit:limit,reduced:reduced,progress:initialProgress,freshHiddenOpening:initializeHidden && !reduced,
                                 startPulse:!(initializeHidden && !reduced),latestSample:latestSample,needsOpeningFocus:initializeHidden)
            if initializeHidden && !reduced { gestureSession?.firstDisplayInput = firstDisplayInput }
            if initializeHidden, !reduced, sample.phase == .tracking, let latestSample {
                if let latest = latestSample(), latest.token == sample.token {
                    guard latest.direction == direction, latest.phase != .cancelled, latest.ownsGesture else {
                        CATransaction.commit(); cancelGesturePresentation(notify:false); return true
                    }
                    if latest.phase == .ended, !latest.releasesVisible {
                        CATransaction.commit(); cancelGesturePresentation(notify:false); return true
                    }
                    pose = latest
                    refreshedDuringPreparation = true
                    gestureSession?.preparedPose = latest
                    traceCallback("gesturePreparedLatestPose",details:["token":sample.token,
                        "phase":String(describing:latest.phase),"raw":latest.rawAmount ?? latest.amount])
                } else {
                    // A newer contact generation may have retired this raw
                    // snapshot. Stay invisible until its ordered terminal (or
                    // cancellation) arrives; do not consume that terminal here.
                    gestureSession?.unavailableInputSince = CACurrentMediaTime()
                }
            }
            CATransaction.commit()
            if direction == .inward {
                measureGesturePreparation("drawAndOrder",active:true) {
                    panel.orderFrontRegardless(); panel.displayIfNeeded(); CATransaction.flush()
                }
                installVisibleSession()
            }
        }
        guard var session=gestureSession, session.playback.releaseTarget == nil else { return false }
        traceCallback("gestureInputBeforeTrack",details:["token":sample.token,"phase":String(describing:sample.phase),
            "raw":sample.rawAmount ?? sample.amount,"rawVelocity":sample.rawVelocity ?? 0,
            "hardwareTime":sample.inputTime ?? -1,"receivedTime":sample.receivedTime ?? -1,
            "terminalReceivedTime":sample.terminalReceivedTime ?? -1,"initializeHidden":initializeHidden,
            "q":session.progress,"requested":session.playback.requestedProgress,"alpha":session.playback.visibility,
            "v":session.playback.velocity,"origin":session.playback.origin])
        if !refreshedDuringPreparation, sample.phase == .tracking, let prepared = session.preparedPose,
           prepared.phase == .ended || sample.isOlderTracking(than:prepared) { return true }
        session.latestSample = latestSample ?? session.latestSample
        session.playback.track(amount:direction == .inward && !session.playback.reduced ? pose.rawAmount ?? pose.amount : sample.amount)
        traceCallback("gestureInputAfterTrack",details:["token":sample.token,"phase":String(describing:sample.phase),
            "q":session.progress,"requested":session.playback.requestedProgress,"alpha":session.playback.visibility,
            "v":session.playback.velocity,"raw":sample.rawAmount ?? sample.amount])
        if initializeHidden || (session.freshHiddenOpening && !session.hasPresented) {
            // Geometry is submitted while alpha is still zero, never one pulse
            // after the first visible frame. place() and pose() disable actions.
            CATransaction.begin(); CATransaction.setDisableActions(true)
            revealHost?.setGesturePose(progress:session.progress,alpha:session.playback.visibility)
            CATransaction.commit()
            if initializeHidden {
                recordEvent("gesturePreparationFinished",details:["token":sample.token,"q":session.progress,
                                                                   "v":session.playback.velocity])
            }
        }
        if sample.phase == .ended, settleGesture(sample,session:&session) { return true }
        gestureSession = session
        if gesturePulse == nil, let panel { installGesturePulse(sample.token,panel:panel) }
        return true
    }
    /// Returns true when an invisible/no-distance terminal finished immediately.
    private func settleGesture(_ sample: ShelfPinchSnapshot, session: inout GestureSession) -> Bool {
        let target = sample.releasesVisible ? 1.0 : 0.0
        traceCallback("gestureTerminalBeforeSettle",details:["token":sample.token,"q":session.progress,
            "requested":session.playback.requestedProgress,"alpha":session.playback.visibility,
            "v":session.playback.velocity,"target":target,"raw":sample.rawAmount ?? sample.amount])
        if target == 0 && session.playback.visibility == 0 {
            gestureSession = session; finishGesture(wantsVisible:false,token:sample.token)
            return true
        }
        if session.playback.visibility == target,
           session.playback.reduced || (abs(session.progress-target) < 0.0000001 && abs(session.playback.velocity) < 0.000001),
           !(target == 1 && session.playback.hasPendingInwardStretch) {
            gestureSession = session
            finishGesture(wantsVisible:target == 1,token:sample.token)
            return true
        }
        if session.freshHiddenOpening && !session.hasPresented && !session.playback.reduced {
            session.playback.beginFreshInwardDisplay()
            session.startHiddenDisplayClock = true
        }
        let pace = sample.releasePaceVelocity ?? sample.velocity
        let paceVelocity = session.playback.direction == .inward ? pace : -pace
        session.playback.settle(to:target,velocity:sample.velocity,paceVelocity:paceVelocity,
                                releaseMotion:sample.releaseMotion)
        recordEvent("gestureRelease",details:["token":sample.token,"q":session.progress,"v":session.playback.velocity,
                      "requested":session.playback.requestedProgress,"alpha":session.playback.visibility,
                      "raw":sample.rawAmount ?? sample.amount,"rawVelocity":sample.rawVelocity ?? 0,"pace":pace,
                      "endVelocity":sample.releaseMotion?.velocity ?? 0,
                      "motionConfidence":sample.releaseMotion?.confidence ?? 0,
                      "braking":sample.releaseMotion?.braking ?? 0,
                      "crossingAllowance":session.playback.releaseCrossingSpeed,
                      "path":session.playback.releasePath,"velocityBounds":session.playback.velocityBounds,
                      "monotonicVelocityResets":session.playback.monotonicVelocityResets])
        return false
    }
    private func focusFirstGestureDisplay(_ session: inout GestureSession) {
        guard session.needsOpeningFocus,
              let canvas, canvas.usesLiquidGlass, let panel else { return }
        let responder = panel.firstResponder
        let editingSearch = responder != nil
            && (responder === canvas.search || responder === canvas.search.activeEditor)
        guard !editingSearch || panel.makeFirstResponder(nil) else { return }
        let previousKey = NSApp.keyWindow
        let previousApplication = NSWorkspace.shared.frontmostApplication
        panel.makeKey()
        if panel.isKeyWindow {
            gestureReturnKeyWindow = previousKey === panel ? nil : previousKey
            gestureReturnApplication = previousApplication
            gestureHasEarlyFocus = true
            session.needsOpeningFocus = false
        }
    }
    private func restoreGestureFocus(_ shouldRestore: Bool) {
        defer {
            gestureReturnKeyWindow = nil
            gestureReturnApplication = nil
            gestureHasEarlyFocus = false
        }
        guard shouldRestore, gestureHasEarlyFocus else { return }
        guard let app = gestureReturnApplication,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return }
        if let previous = gestureReturnKeyWindow, previous.isVisible {
            previous.makeKey()
        } else {
            _ = app.activate()
        }
    }
    private func startGesturePlayback(_ token: UInt, direction: ShelfPinchDirection, from visibility: Double, panel: NSPanel,
                                      overpullLimit: Double, reduced: Bool, progress: Double, velocity: Double = 0,
                                      freshHiddenOpening: Bool = false, hasPresented: Bool = false, startPulse: Bool = true,
                                      latestSample: (() -> ShelfPinchSnapshot?)? = nil, needsOpeningFocus: Bool = false) {
        gesturePulse?.invalidate()
        let playback = ShelfGesturePlayback(visibility:visibility,progress:progress,velocity:velocity,
                                            direction:direction,reduced:reduced,limit:overpullLimit)
        gestureSession = .init(token:token,playback:playback,lastTimestamp:CACurrentMediaTime(),
                               freshHiddenOpening:freshHiddenOpening,hasPresented:hasPresented || visibility > 0,
                               startHiddenDisplayClock:freshHiddenOpening,latestSample:latestSample,needsOpeningFocus:needsOpeningFocus)
        canvas?.suspendPointerLight()
        if startPulse { installGesturePulse(token,panel:panel) }
        recordEvent("gestureStarted",details:["token":token,"direction":direction.rawValue,"q":progress,"alpha":visibility])
    }
    private func installGesturePulse(_ token: UInt, panel: NSPanel) {
        gesturePulse = ShelfDisplayPulse(window:panel) { [weak self] link in
            self?.advanceGesture(token:token,at:link.targetTimestamp,frameStart:link.timestamp)
        }
    }
    private func advanceGesture(token: UInt, at timestamp: TimeInterval, frameStart: TimeInterval) {
        guard var session=gestureSession, session.token == token,
              session.startHiddenDisplayClock || timestamp > session.lastTimestamp else { return }
        let step = session.startHiddenDisplayClock ? max(0,timestamp-frameStart) : timestamp-session.lastTimestamp
        session.startHiddenDisplayClock = false
        // Read the input source, not the delayed main-queue mailbox. This path
        // belongs only to a fresh opening; visible takeovers keep their policy.
        var firstDisplayHistory: ShelfPinchTrackingHistory?
        if session.freshHiddenOpening, session.playback.releaseTarget == nil,
           session.firstDisplayInput != nil || session.latestSample != nil {
            let latest: ShelfPinchSnapshot?
            if let firstDisplayInput = session.firstDisplayInput {
                let input = firstDisplayInput()
                latest = input?.pose
                firstDisplayHistory = input?.history
            } else {
                latest = session.latestSample?()
            }
            guard let latest, latest.token == token, latest.direction == session.playback.direction,
                  latest.ownsGesture, latest.phase != .cancelled else {
                // A new contact generation can retire the old raw snapshot
                // before its queued terminal is delivered. Freeze this token;
                // never invalidate the newer gesture or chase the stale target.
                let now = CACurrentMediaTime()
                let since = session.unavailableInputSince ?? now
                if now-since >= 0.4 { cancelGesturePresentation(notify:false); return }
                session.unavailableInputSince = since; session.lastTimestamp = timestamp
                gestureSession = session
                return
            }
            session.unavailableInputSince = nil
            session.playback.track(amount:latest.rawAmount ?? latest.amount)
            if latest.phase == .ended {
                traceCallback("gesturePulseTerminal",details:["token":token,"terminalReceivedTime":latest.terminalReceivedTime ?? -1])
                if settleGesture(latest,session:&session) { return }
            }
        }
        var evaluatedFirstDisplay: (seconds: TimeInterval, startProgress: Double)?
        if session.freshHiddenOpening && !session.hasPresented && !session.playback.reduced {
            if session.playback.releaseTarget == nil, let history = firstDisplayHistory {
                let end = ProcessInfo.processInfo.systemUptime+min(step,max(0,timestamp-CACurrentMediaTime()))
                evaluatedFirstDisplay = session.playback.advanceToFirstDisplay(history,through:end)
            }
            session.firstDisplayInput = nil
            session.playback.beginFreshInwardDisplay()
        }
        let previousProgress = evaluatedFirstDisplay?.startProgress ?? session.progress
        let previousOpacity = evaluatedFirstDisplay == nil ? session.playback.visibility : 0
        let firstGeometryStep = session.freshHiddenOpening && session.firstVisiblePose ? 1.0/120 : nil
        let finished = evaluatedFirstDisplay == nil && session.playback.advance(seconds:step,firstGeometryStep:firstGeometryStep)
        session.lastTimestamp = timestamp
        if session.firstPulse {
            recordEvent("gestureFirstPulse",details:["token":token,"targetTimestamp":timestamp])
            session.firstPulse = false
        }
        let visibility = session.playback.visibility
        if visibility > 0, session.firstVisiblePose {
            focusFirstGestureDisplay(&session)
            recordEvent("gestureFirstVisiblePoseSubmitted",details:["token":token,"q":session.progress,"alpha":visibility])
            session.firstVisiblePose = false
        }
        if visibility > 0 { session.hasPresented = true }
        gestureSession = session
        revealProgress = visibility; opacity = visibility
        if evaluatedFirstDisplay != nil || previousProgress != session.progress || previousOpacity != visibility {
            revealHost?.setGesturePose(progress:session.progress,alpha:visibility)
        }
        traceCallback("gestureDisplaySubmitted",details:["token":token,"targetTimestamp":timestamp,
            "qBefore":previousProgress,"q":session.progress,"requested":session.playback.requestedProgress,
            "v":session.playback.velocity,"alpha":visibility,"finished":finished,
            "releasePath":session.playback.releasePath,"releaseTarget":session.playback.releaseTarget ?? -1,
            "layerScale":revealHost?.softShadow.affineTransform().a ?? -1,
            "presentationScale":revealHost?.softShadow.presentation()?.affineTransform().a ?? -1,
            "windowAlpha":panel?.alphaValue ?? -1,"windowVisible":panel?.isVisible ?? false,
            "step":step,"firstDisplayEvaluatedSeconds":evaluatedFirstDisplay?.seconds ?? 0,"hasPresented":session.hasPresented])
        if finished { finishGesture(wantsVisible:session.playback.releaseTarget == 1,token:token) }
    }
    private func finishGesture(wantsVisible:Bool, token:UInt, allowOpeningFocus: Bool = true) {
        guard let session = gestureSession, session.token == token else { return }
        let focusOpening = allowOpeningFocus && session.needsOpeningFocus
        traceCallback("gestureFinishBeforeNativeRest",details:["token":token,"visible":wantsVisible,
            "q":session.progress,"requested":session.playback.requestedProgress,"alpha":session.playback.visibility])
        gesturePulse?.invalidate(); gesturePulse=nil
        let restoreEarlyFocus = !wantsVisible && panel?.isKeyWindow == true
        if !wantsVisible { canvas?.suspendPointerLight(); panel?.orderOut(nil) }
        restoreGestureFocus(restoreEarlyFocus)
        gestureSession=nil
        if wantsVisible {
            revealProgress=1; settleReveal(); revealHost?.setHeaderVisible(true)
            _=intent.presented(epoch:intent.presentationEpoch)
            if focusOpening { panel?.makeKey() }
            if panel?.isKeyWindow == true { canvas?.focusSearch() }
            flushDeferredPresentation()
        } else {
            rememberBrowsePosition()
            intent.dismiss(immediate:false); onVisibilityChange?(false, nil); finishClose(epoch:intent.presentationEpoch)
        }
        recordEvent("gestureSettled",details:["token":token,"visible":wantsVisible])
        if accessibilityAppearancePending { accessibilityDisplayChanged() }
        onGestureSettled?(token)
    }
    func cancelGesture(_ token:UInt) {
        if deferredOpeningGesture?.sample.token == token { clearDeferredOpening() }
        if gestureSession?.token == token { cancelGesturePresentation(notify:false) }
    }
    private func cancelGesturePresentation(notify:Bool) {
        let deferred = deferredOpeningGesture != nil
        clearDeferredOpening()
        if deferred, notify { onGestureInterruption?() }
        guard let session=gestureSession else { return }
        finishGesture(wantsVisible:session.playback.direction == .outward,token:session.token,allowOpeningFocus:false)
        if notify { onGestureInterruption?() }
    }
    private func clearDeferredOpening() {
        deferredOpeningTimeout?.cancel(); deferredOpeningTimeout = nil; deferredOpeningGesture = nil
    }
    func toggleFromShortcut(at anchor: NSRect, on display: NSScreen, style: TaskbarStyle) {
        toggle(at:anchor,on:display,style:style,preserveBrowsePosition:true)
        if intent.wantsVisible {
            pendingRevealFocus = false
            canvas?.focusSearch()
            recordEvent("shortcutOpened",details:["frontBundle":NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"])
        }
    }
    func toggle(at anchor: NSRect, on display: NSScreen, style: TaskbarStyle, preserveBrowsePosition: Bool = false) {
        if !preparingGesture { cancelGesturePresentation(notify:true) }
        let start = ProcessInfo.processInfo.systemUptime; defer { metrics.record("toggleHandler",since: start) }
        recordEvent("toggle")
        guard intent.lifecycle == .running else { return }
        pendingRevealFocus = false
        let id = (display.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        let wasOccupied = occupied, wasVisible = intent.wantsVisible, sameDisplay = displayID == id
        let styleChanged = currentStyle != style
        if styleChanged { invalidateBrowseSceneCache() }
        let reuseWindow = (preparingGesture || !usesGenieAnimation) && !nativeWindowNeedsRenewal && panel != nil
        if wasVisible { rememberBrowsePosition() }
        if launchDepartureActive { revealHost?.setHeaderVisible(false); revealHost?.cancelReveal(); revealHost?.cancelDeparture(); launchDepartureActive = false }
        if dragID != nil { cancelDrag(restore: true) }
        cancelNavigation(); canvas?.cancelCategoryDensityMotion(); canvas?.browseTransition.cancel(); queryWork?.cancel()
        let reverseGlass = !centeredPresentation && style.usesLiquidGlass && !styleChanged && sameDisplay && genieAnimating &&
            resolvedFrame(anchor:anchor,visible:display.visibleFrame) == revealFrame
        intent.toggle(display:id,preservingContent:reverseGlass); onVisibilityChange?(intent.wantsVisible, intent.wantsVisible ? intent.display : nil); opener = anchor; currentStyle = style
        if reverseGlass {
            if intent.wantsVisible {
                panel?.orderFrontRegardless(); panel?.makeKey(); canvas?.focusSearch(explicit:false)
                resumeInterruptedPageIfNeeded()
            }
            publishPresence(); animateVisibility(); return
        }
        if intent.wantsVisible && !wasVisible {
            // Grid views always open on page 0; within-session tab bookmarks
            // start fresh per opening while shortcut/pinch still keep listScroll.
            browseBookmarks.removeAll()
            sessionMostUsedIDs = nil
            invalidateBrowseSceneCache()
        }
        if !intent.wantsVisible {
            if usesGenieAnimation { invalidateBrowseSceneCache() }
            canvas?.letterIndex.endScrubbing(animated:false); canvas?.cancelLetterJumpMotion()
        }
        if intent.wantsVisible {
            idleReclaimWork?.cancel()
            idleReclaimWork = nil
        }
        if intent.wantsVisible {
            // A native warp failure belongs to that window session. A fresh
            // opening gets a new window and one new attempt, not a permanent
            // downgrade for the lifetime of the app. Keep the current session's
            // CA fallback intact through rapid reversals and its closing path.
            if !wasOccupied { genieFailed = false; layerGenieFailed = false }
            measureGesturePreparation("scan") { requestScan() }
            // Only a completed flat reveal or an unused prewarmed window is
            // clean. Never carry a native warp into the next session.
            measureGesturePreparation("window") {
                if !wasOccupied && !reuseWindow { retireHiddenPresentationWindow() }
                makePanel()
            }
            canvas?.search.text = ""; canvas?.cancelContentMotion(); wheelInput = ShelfWheelInput()
            measureGesturePreparation("presence") { publishPresence() }
            let destination = resolvedFrame(anchor: anchor,visible: display.visibleFrame)
            let prepareLayout = !wasOccupied || !sameDisplay || destination != revealFrame
            let singlePassGenie = !preparingGesture && genieEnabled && layerGenieEnabled
            revealFrame = destination
            revealEnvelope = centeredPresentation
                ? destination.insetBy(dx:-ShelfReveal.shadowInset,dy:-ShelfReveal.shadowInset)
                : ShelfReveal.envelope(anchor:opener,destination:destination)
            revealHost?.logicalSize = revealFrame.size
            // Prepare one full-size layout before exposing the icon-sized surface.
            if prepareLayout && !preparingGesture {
                panel?.alphaValue = 0
                canvas?.suspendPointerLight()
                if panel?.isVisible == true { panel?.orderOut(nil) }
                canvas?.finishSearchHeaderResize()
                cancelGenie()
                if !singlePassGenie {
                    let frame = genieEnabled || centeredPresentation || readGestureReduceMotion()
                        ? destination.insetBy(dx:-ShelfReveal.shadowInset,dy:-ShelfReveal.shadowInset) : revealEnvelope
                    if panel?.frame != frame { panel?.setFrame(frame,display:false) }
                }
                revealHost?.setBoundsOrigin(NSPoint(x:-ShelfReveal.shadowInset,y:-ShelfReveal.shadowInset))
                revealHost?.present(NSRect(origin: .zero,size: revealFrame.size),
                                    preparingScale:!centeredPresentation && animation.usesScale && !wasOccupied && reuseWindow && !styleChanged)
            }
            measureGesturePreparation("style") {
                if !reuseWindow || styleChanged || canvas?.calibratedGlassControls != usesGenieAnimation {
                    canvas?.style(style,appearance:shelfAppearance,calibratedControls:usesGenieAnimation)
                }
            }
            // Preparing the retained window can report its old clip position.
            // Reset after that preparation, immediately before projecting rows.
            if !wasVisible && !preserveBrowsePosition { listScroll = 0 }
            // The gesture caller places its final elastic envelope once, then
            // projects/draws. Do not start a separate reveal or field editor here.
            if preparingGesture { revealProgress = 0; return }
            let firstPresentation = establishedRootGrid == nil
            measureGesturePreparation("project") { project() }
            if !singlePassGenie {
                measureGesturePreparation("layout") { canvas?.layoutSubtreeIfNeeded() }
            }
            if !wasOccupied || !sameDisplay { revealMotion = nil; centeredRevealMotion = nil; revealProgress = 0 }
            if genieEnabled && !genieAnimating { panel?.alphaValue = 0 }
            if !genieAnimating { revealHost?.setHeaderVisible(true) }
            if !singlePassGenie {
                measureGesturePreparation("orderAndFocus") {
                    panel?.orderFrontRegardless(); panel?.makeKey()
                    // Glass needs a key window now. The editor can wait until
                    // the first keystroke or settlement on a fresh flat reveal.
                    pendingRevealFocus = firstPresentation && !usesGenieAnimation && !wasOccupied
                    if !pendingRevealFocus { canvas?.focusSearch(explicit:false) }
                }
                // Prepare the material and canvas while hidden so the first
                // draw cannot consume the start of the Scale spring.
                let prepareScale = !centeredPresentation && animation.usesScale && !wasOccupied && !readGestureReduceMotion()
                if prepareScale {
                    let (seed,final) = Self.revealCoordinates(opener,destination,in:revealEnvelope)
                    revealHost?.prepareScale(animation,seed:seed,final:final)
                }
                if prepareScale || (!pendingRevealFocus && revealHost?.isRevealing != true) {
                    measureGesturePreparation("drawAndFlush") {
                        panel?.displayIfNeeded(); CATransaction.flush()
                    }
                }
            }
            measureGesturePreparation("visibleSession") { installVisibleSession() }
        }
        if !preparingGesture { animateVisibility() }
    }
    func updateVisibleFrame(on screen: NSScreen) {
        cancelGesturePresentation(notify:true)
        guard occupied, intent.wantsVisible else { return }
        let destination = resolvedFrame(anchor: opener,visible: screen.visibleFrame)
        guard destination != revealFrame else { return }
        cancelGenie()
        revealFrame = destination; revealHost?.logicalSize = destination.size
        revealEnvelope = centeredPresentation
            ? destination.insetBy(dx:-ShelfReveal.shadowInset,dy:-ShelfReveal.shadowInset)
            : ShelfReveal.envelope(anchor: opener,destination: destination)
        if revealProgress == 1 { settleReveal() }
        else { animateVisibility() }
        canvas?.layoutSubtreeIfNeeded()
        if let canvas { establishedRootGrid = (canvas.rootGridColumns,canvas.rootGridRows) }
    }
    func updateAnchor(_ anchor: NSRect, on display: UInt32) {
        if occupied && displayID == display { opener = anchor }
    }
    private func resolvedFrame(anchor: NSRect, visible: NSRect) -> NSRect {
        centeredPresentation
            ? Self.centeredFrame(visible: visible,configuration: configuration)
            : Self.frame(anchor: anchor,visible: visible,configuration: configuration,alignment: alignment)
    }
    static func centeredFrame(visible: NSRect, configuration: ShelfConfiguration = .init()) -> NSRect {
        let safe = visible.insetBy(dx: min(12,visible.width/8),dy: min(12,visible.height/8))
        let width = min(configuration.width,max(1,safe.width))
        let height = min(configuration.height,max(1,safe.height))
        let x = min(max(safe.minX,(safe.midX-width/2).rounded()),safe.maxX-width)
        let y = min(max(safe.minY,(safe.midY-height/2).rounded()),safe.maxY-height)
        return NSRect(x: x,y: y,width: width,height: height).integral
    }
    static func frame(anchor: NSRect, visible: NSRect, configuration: ShelfConfiguration = .init(), alignment: TaskbarAlignment = .center) -> NSRect {
        let safe = visible.insetBy(dx: min(12,visible.width/8),dy: min(12,visible.height/8))
        let width = min(configuration.width,max(1,safe.width))
        let above = max(0,safe.maxY-(anchor.maxY+8)), below = max(0,anchor.minY-8-safe.minY)
        let useAbove = above >= configuration.height || above >= below
        let region = max(above,below)
        let height = min(configuration.height,max(min(310,safe.height),region))
        let y = useAbove ? anchor.maxY+8 : anchor.minY-8-height
        let x = alignment == .center ? safe.midX-width/2 : anchor.minX
        return NSRect(x: min(max(safe.minX,x),safe.maxX-width),y: min(max(safe.minY,y),safe.maxY-height),width: width,height: min(height,safe.height)).integral
    }
    private func retireHiddenPresentationWindow() {
        guard let old = panel, !old.isVisible, !presentationAnimating else { return }
        cancelGenie(resetWarp:false)
        old.makeFirstResponder(nil)
        // revealHost and canvas retain the prepared view tree and icon resources.
        // Close the native surface while hidden; never unwarp a visible close.
        old.contentView = nil
        old.close()
        panel = nil; nativeWindowNeedsRenewal = false
    }
    func cancelGesturePreparation() {
        hiddenContentPrepared = false; gestureWarmupTarget = nil
    }
    func prepareGesturePresentation(target: @escaping () -> (anchor: NSRect, screen: NSScreen)?) {
        gestureWarmupTarget = target
        scheduleHiddenPreparation()
    }
    // Button reveals only need the first backing. Pinch also keeps content warm
    // after catalogue changes. The real opening always chooses its own display.
    private var needsHiddenPreparation: Bool {
        !hiddenContentPrepared && (gestureWarmupTarget != nil || (!usesGenieAnimation && establishedRootGrid == nil))
    }
    private func scheduleHiddenPreparation() {
        guard intent.lifecycle == .running, loaded, categoryLoaded, !occupied, !presentationAnimating,
              needsHiddenPreparation, hiddenPreparation == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hiddenPreparation = nil
            guard self.needsHiddenPreparation, self.intent.lifecycle == .running, self.loaded,
                  !self.occupied, !self.presentationAnimating else { return }
            let start = CACurrentMediaTime()
            if self.nativeWindowNeedsRenewal { self.retireHiddenPresentationWindow() }
            self.makePanel()
            guard let panel = self.panel else { return }
            let hint = self.gestureWarmupTarget?()
            let frame = hint.map { self.resolvedFrame(anchor:$0.anchor,visible:$0.screen.visibleFrame) }
                ?? (self.centeredPresentation ? NSScreen.main.map { Self.centeredFrame(visible:$0.visibleFrame,configuration:self.configuration) } : nil)
                ?? NSRect(origin:.zero,size:NSSize(width:self.configuration.width,height:self.configuration.height))
            let savedIntent = self.intent, savedListScroll = self.listScroll, ignoresMouse = panel.ignoresMouseEvents
            self.preparingHiddenContent = true
            defer {
                panel.orderOut(nil); panel.ignoresMouseEvents = ignoresMouse
                self.intent = savedIntent; self.listScroll = savedListScroll
                self.preparingHiddenContent = false
                self.browsingSnapshot = nil; self.librarySnapshot = nil
            }
            panel.alphaValue = 0; panel.ignoresMouseEvents = true
            self.canvas?.style(self.currentStyle,appearance:self.shelfAppearance,calibratedControls:self.usesGenieAnimation)
            self.revealHost?.logicalSize = frame.size
            let reduced = self.readGestureReduceMotion()
            let envelope = reduced ? frame.insetBy(dx:-ShelfReveal.shadowInset,dy:-ShelfReveal.shadowInset)
                : ShelfGestureOverpull.envelope(frame:frame,limit:0.1,shadowInset:ShelfGestureOverpull.shadowPadding)
            self.revealHost?.place(frame,in:envelope,opacity:0,draw:false)
            self.project(); self.revealHost?.setHeaderVisible(true)
            if !reduced, !self.centeredPresentation, let hint, self.animation.usesScale {
                let window = ShelfReveal.envelope(anchor:hint.anchor,destination:frame)
                let (seed,target) = Self.revealCoordinates(hint.anchor,frame,in:window)
                self.revealHost?.prepareScale(self.animation,seed:seed,final:target)
            }
            // Ordering at alpha zero primes the native backing without taking
            // key status or accepting clicks. It is ordered out in this turn.
            panel.orderFrontRegardless(); panel.displayIfNeeded(); CATransaction.flush()
            self.hiddenContentPrepared = true
            // Yield to any opening already queued during the first layout.
            // Only prime an editor if the same panel is still unused.
            if !self.usesGenieAnimation && self.establishedRootGrid == nil {
                DispatchQueue.main.async { [weak self, weak panel] in
                    guard let self, let panel, self.panel === panel, self.hiddenContentPrepared,
                          self.intent.lifecycle == .running, !self.occupied, self.establishedRootGrid == nil else { return }
                    self.canvas?.focusSearch(explicit:false)
                    panel.makeFirstResponder(nil)
                }
            }
            self.recordEvent("gestureHiddenPreparation",details:["seconds":CACurrentMediaTime()-start,"catalogue":self.catalogue.count])
        }
        hiddenPreparation = work; DispatchQueue.main.async(execute:work)
    }
    private func makePanel() {
        guard panel == nil else { return }
        _ = TaskbarGlassAppearance.isShelfInstalled
        let p = ShelfPanel(contentRect: NSRect(x:0,y:0,width:configuration.width,height:configuration.height),styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        p.title = L10n.tr("App Panel"); p.identifier = .init("app-shelf")
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false; p.isFloatingPanel = true; p.becomesKeyOnlyIfNeeded = false
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue+2); p.collectionBehavior = [.fullScreenAuxiliary,.ignoresCycle]
        p.animationBehavior = .none; p.isMovable = false
        p.acceptsMouseMovedEvents = true
        if let host = revealHost, canvas != nil {
            p.contentView = genieSurface ?? host; p.setAccessibilityLabel(L10n.tr("App Panel")); panel = p
            return
        }
        let c = ShelfCanvas(frame: NSRect(origin: .zero,size: p.frame.size)); c.autoresizingMask = [.width,.height]
        c.configuration = configuration
        c.style(currentStyle,appearance:shelfAppearance,calibratedControls:usesGenieAnimation)
        let host = ShelfRevealHost(canvas: c,shadowInset:ShelfReveal.shadowInset); host.autoresizingMask = [.width,.height]
        p.contentView = host; p.setAccessibilityLabel(L10n.tr("App Panel")); panel = p; canvas = c; revealHost = host
        c.browseModeChanged = { [weak self] in self?.switchBrowseMode($0) }
        c.categorySizeChanged = { [weak self] in self?.setCategorySize($0) }
        c.categoryDensityMotionEnded = { [weak self] in self?.flushDeferredPresentation() }
        c.manageCategories = { [weak self] in self?.onManageCategories?(nil) }
        c.verticalScrollChanged = { [weak self] in
            guard let self, self.occupied, !self.preparingHiddenContent, !self.projectingView,
                  self.canvas?.verticalList == true else { return }
            self.listScroll = self.canvas?.listScrollY ?? 0
            self.deliverArtwork()
        }
        c.removalKind = { [weak self] id in
            let appID = ShelfLibrary.appID(forRowID: id)
            guard let app = self?.apps[appID], !ShelfRemovalKind.protectedPath(app.url) else { return .protected }
            return app.removalKind
        }
        c.removeApp = { [weak self] in self?.confirmRemoval($0) }
        c.activate = { [weak self] in self?.activate($0) }
        c.openSettings = { [weak self] in self?.onSettings?() }
        c.onActionCenter = { [weak self] in self?.toggleAlertPopover() }
        c.setSetupAlertCount(setupAlerts.count)
        c.activateFocused = { [weak self] in self?.activateFocused() }
        c.queryChanged = { [weak self] in self?.query($0) }
        c.navigate = { [weak self] in self?.navigate($0) }
        c.stepPage = { [weak self] in self?.navigateOrStepBrowse(by:$0) }
        c.appearanceChanged = { [weak self] in self?.invalidateBrowseSceneCache() }
        c.escape = { [weak self] in self?.escape() }
        c.goBack = { [weak self] in self?.back() }
        c.wheelInput = { [weak self] in self?.wheel($0) ?? true }
        c.onCancelOuterBounce = { [weak self, unowned c] in
            guard let self, self.outerBounce != nil || c.outerBounceActive else { return }
            self.outerBounce = nil
            if self.hasDeferredPresentation {
                // Cancellation can run inside projection or a handoff to a page drag.
                DispatchQueue.main.async { [weak self] in self?.flushDeferredPresentation() }
            }
        }
        c.cancelBrowseGesture = { [weak self] in self?.cancelBrowseGesture() }
        c.browseTransition.onHandoffComplete = { [weak self] in
            guard let self else { return }
            if self.hasDeferredPresentation { self.flushDeferredPresentation() }
            self.scheduleAdjacentBrowseWarming()
        }
        c.selectionChanged = { [weak self] id in
            guard let self else { return }; self.intent.focus = id
            self.contentProjection.selection = id
            if self.intent.folder == nil && self.intent.query.isEmpty { self.intent.rootFocus = id }
        }
        c.beforePageLayoutChange = { [weak self] in
            self?.cancelBrowseGesture(resumePendingPage:false); self?.interruptPagePlayback()
        }
        c.beforePointerHit = { [weak self] in
            self?.interruptPagePlayback()
            if let canvas = self?.canvas, canvas.outerBounceActive, abs(canvas.displayedOuterBounceTranslation) <= 2 {
                canvas.cancelOuterBounce()
            }
            if let canvas = self?.canvas, canvas.browseTransition.nearRest {
                canvas.browseTransition.cancel()
            }
        }
        c.pointerLightBlocked = { [weak self] in
            guard let self else { return true }
            return self.intent.drag != nil || self.presentationAnimating || self.browseEdge != nil ||
                self.horizontalMotionActive || self.pageMotion != nil || self.categoryBusy
        }
        c.armInput = { [weak self] id in
            guard let self else { return }; self.interruptPagePlayback(); self.canvas?.cancelCategoryDensityMotion()
            self.intent.armed = id; self.intent.focus = id
        }
        c.releaseInput = { [weak self] id,inside in
            guard let self, self.intent.armed == id else { return }
            self.intent.armed = nil
            if inside { self.activate(id) } else { self.navigate(self.intent.target) }
        }
        c.beginDrag = { [weak self] in self?.beginDrag($0) }
        c.endDrag = { [weak self] in guard let self else { return }; self.cancelDrag(restore: !self.dragCommitted,nativeEnded:true) }
        c.dragBackAction = { [weak self] in self?.dragBack() }
        c.dragSourceIsFolder = { [weak self] id in self.map { $0.browsing(mode:$0.browsePreferences.mode).folders[id] != nil } ?? false }
        c.canReorderCategoryScope = { [weak self] id in
            self?.categorySnapshot.state.custom?.groups.first { $0.id == id }?.appSort == .custom
        }
        if metrics.enabled { c.dragResolution = { [weak self] in self?.recordEvent("dragResolution",details:$0) } }
        c.dragValid = { [weak self] id,nonce in self?.dragID == id && self?.intent.drag == nonce }
        c.commitSpatialDrop = { [weak self] id,positions,columns,rows in
            guard let self, self.intent.drag != nil, self.dragID == id, self.intent.folder == nil, !self.dragCommitted else { return false }
            if self.browsePreferences.mode == .categories {
                let result = self.reorderCategories(positions,columns:columns,rows:rows)
                if result { self.dragCommitted = true }
                return result
            }
            let unchanged = self.browsing(mode:self.browsePreferences.mode).positions == positions
            let result = unchanged || self.change(.placeRoot(positions,columns:columns,rows:rows))
            if result { self.dragCommitted = true }; return result
        }
        c.rootInsertionPlan = { [weak self, weak c] id,position in
            guard let self, let c else { return nil }
            var next = self.browsing(mode:self.browsePreferences.mode)
            guard (try? next.apply(.extractToRoot(id,position,columns:c.rootGridColumns,rows:c.rootGridRows))) == true else { return nil }
            let placed = next.fillingRootGaps(columns:c.rootGridColumns,rows:c.rootGridRows)
            let visible = Set(placed.visibleItems(in:nil,hiding:self.hiddenApplications))
            return placed.positions?.filter { visible.contains($0.key) }
        }
        c.commitRootInsertion = { [weak self, weak c] id,position in
            guard let self, let c, self.intent.drag != nil, self.dragID == id, !self.dragCommitted else { return false }
            let result = self.change(.extractToRoot(id,position,columns:c.rootGridColumns,rows:c.rootGridRows))
            if result { self.dragCommitted = true }; return result
        }
        c.commitFolderDrop = { [weak self] id,target,positions in self?.drop(id,scope:nil,index:0,target:target,positions:positions) == true }
        c.commitDrop = { [weak self] id,scope,index,target in self?.drop(id,scope: scope,index: index,target: target) == true }
        c.contextMenuForItem = { [weak self] in self?.contextMenu($0) ?? AppMenu() }
        c.renameEvent = { [weak self] event in self?.recordEvent("rename",details: ["phase":event]) }
        c.renameFolder = { [weak self] in
            guard let self, self.browsePreferences.mode == .custom, let id = self.intent.folder, let folder = self.browsing(mode:self.browsePreferences.mode).folders[id],
                  self.loaded else { return }
            if let loadError = self.loadError { self.presentLoadFailure(loadError); return }
            if let saveError = self.saveError { self.presentSaveFailure(saveError); return }
            self.renameID = id; self.canvas?.beginRename(folder.name)
        }
        c.renameCommit = { [weak self] name in guard let self, let id = self.renameID else { return }; self.renameID = nil; self.change(.rename(id,name)) }
        c.geometryChanged = { [weak self] in
            guard let self else { return }
            self.invalidateBrowseSceneCache()
            if !self.projectingView {
                if self.canvas?.closingFolder == true { self.canvas?.finishClosingFolder() }
                else { self.project() }
            }
            if self.occupied && !self.preparingHiddenContent && !self.preparingGesture {
                self.reflow()
            }
        }
    }
    private func publishPresence() {
        onVisibilityChange?(intent.wantsVisible, intent.wantsVisible ? intent.display : nil)
        let value = ShelfPresence(displayID: intent.display,occupiesTaskbar: intent.occupied)
        guard value != presence else { return }; presence = value; onPresenceChange?(value)
    }
    private func rememberBrowsePosition() {
        guard intent.wantsVisible else { return }
        if canvas?.verticalList == true, intent.query.isEmpty { listScroll = canvas?.listScrollY ?? listScroll }
        if intent.query.isEmpty {
            let page = intent.folder == nil ? intent.target : intent.rootPage
            let focus = intent.folder == nil ? (intent.page == intent.target ? intent.focus : nil) : intent.rootFocus
            browseBookmarks[browsePreferences.mode] = (page,focus)
        } else { browseBookmarks[browsePreferences.mode] = (intent.rootPage,intent.rootFocus) }
    }
    func dismiss(_ reason: ShelfDismissal, launchSpeed: Double = 1, afterLaunchDeparture: (() -> Void)? = nil) {
        let wasAnimating = presentationAnimating
        let wasPresented = occupied || intent.wantsVisible
        cancelGesturePresentation(notify:true)
        if authorizingRemoval {
            switch reason { case .outsideInteraction,.escape: return; default: break }
        }
        rememberBrowsePosition()
        recordEvent("dismiss",details: ["reason":String(describing: reason)])
        guard intent.lifecycle == .running else { return }
        let immediate: Bool
        switch reason { case .outsideInteraction,.escape,.appLaunch: immediate = false; default: immediate = true }
        // A second activation/click cannot restart the bounded launch departure.
        if launchDepartureActive && !immediate { return }
        if case .outsideInteraction = reason, wasPresented {
            lastOutsideDismissUptime = ProcessInfo.processInfo.systemUptime
        }
        pendingRevealFocus = false
        cancelDrag(restore: true); cancelNavigation(); queryWork?.cancel()
        canvas?.browseTransition.cancel()
        canvas?.setEditingApps(false)
        canvas?.letterIndex.endScrubbing(animated:false); canvas?.cancelLetterJumpMotion()
        cancelVisiblePrompts()
        canvas?.cancelRename(); renameID = nil
        if immediate && occupied {
            hiddenContentPrepared = false
            let reuseFlatWindow = reason == .settings && !usesGenieAnimation && !wasAnimating && genieSurface == nil
            if !reuseFlatWindow { nativeWindowNeedsRenewal = true }
        }
        intent.dismiss(immediate: immediate)
        onVisibilityChange?(intent.wantsVisible, intent.wantsVisible ? intent.display : nil)
        if immediate {
            cancelRevealSubmission(); gesturePulse?.invalidate(); gesturePulse = nil; canvas?.keyboardFocusVisible = false; canvas?.suspendPointerLight(); panel?.alphaValue = 0; panel?.orderOut(nil); cancelGenie(resetWarp:false)
            canvas?.finishSearchHeaderResize()
            revealHost?.setHeaderVisible(false); revealHost?.cancelReveal(); revealHost?.cancelDeparture(); launchDepartureActive = false
            revealHost?.setBoundsOrigin(NSPoint(x:-ShelfReveal.shadowInset,y:-ShelfReveal.shadowInset))
            revealMotion = nil; centeredRevealMotion = nil; opacity = 0; revealProgress = 0; endVisibleSession(); publishPresence(); flushDeferredPresentation()
        } else if case .appLaunch = reason {
            let wasAnimating = presentationAnimating
            cancelRevealSubmission()
            // A settled Glass Scale already has the correct live backing and geometry.
            // Rebuilding it here produces a brightness flash before the exit starts.
            if wasAnimating || genieSurface != nil || (revealHost?.keepsFlatSurface == true && !currentStyle.usesLiquidGlass) { cancelGenie(preservingGlass:true); settleReveal() }
            launchDepartureActive = true
            canvas?.suspendPointerLight()
            let epoch = intent.presentationEpoch
            recordEvent("launchDepartureStarted",details:["speed":launchSpeed,"duration":ShelfLaunchDeparture.duration/launchSpeed])
            revealHost?.depart(reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,speed:launchSpeed,nativeBackdrop:genieSurface?.nativeBackdrop) { [weak self] in
                guard let self, self.launchDepartureActive, self.intent.presentationEpoch == epoch else { return }
                self.recordEvent("launchDepartureCompleted")
                self.finishClose(epoch: epoch)
                afterLaunchDeparture?()
            }
        } else { animateVisibility() }
    }
    private func cancelRevealSubmission() {
        revealSubmission?.cancel()
        revealSubmission = nil
    }

    private static func revealCoordinates(_ opener:NSRect,_ frame:NSRect,in envelope:NSRect) -> (NSRect,NSRect) {
        func local(_ frame:NSRect) -> NSRect {
            NSRect(x:frame.minX-envelope.minX-ShelfReveal.shadowInset,
                   y:envelope.maxY-frame.maxY-ShelfReveal.shadowInset,width:frame.width,height:frame.height)
        }
        // A shortcut can arrive before AppKit lays out the launcher. Keep
        // the first transform invertible until the real button has a frame.
        let origin = local(opener.isEmpty
            ? NSRect(x:opener.midX-0.5,y:opener.midY-0.5,width:1,height:1)
            : opener)
        let destination = local(frame)
        return (origin,destination)
    }
    private func animateVisibility() {
        cancelRevealSubmission()
        guard let panel else { return }
        let epoch = intent.presentationEpoch, opening = intent.wantsVisible
        if genieEnabled { revealMotion = nil; centeredRevealMotion = nil; animateGenie(epoch:epoch,opening:opening); return }
        // A material switch can leave a settled Genie viewport around the
        // host. Flat tracks use window-local coordinates throughout.
        if genieSurface != nil {
            unwrapGenieSurface()
            revealHost?.setBoundsOrigin(NSPoint(x:-ShelfReveal.shadowInset,y:-ShelfReveal.shadowInset))
        }
        let reduced = readGestureReduceMotion()
        if centeredPresentation {
            let envelope = revealFrame.insetBy(dx:-ShelfReveal.shadowInset,dy:-ShelfReveal.shadowInset)
            revealEnvelope = envelope
            if panel.frame != envelope { panel.setFrame(envelope,display:false) }
            revealHost?.setBoundsOrigin(NSPoint(x:-ShelfReveal.shadowInset,y:-ShelfReveal.shadowInset))
            canvas?.suspendPointerLight()
            let submit = DispatchWorkItem { [weak self] in
                guard let self, let host = self.revealHost, self.intent.presentationEpoch == epoch else { return }
                self.revealSubmission = nil
                let currentProgress = self.revealProgress
                if self.revealMotion == nil && self.centeredRevealMotion == nil && currentProgress == (opening ? 1 : 0) {
                    self.finishReveal(epoch:epoch,opening:opening,reduced:reduced)
                    return
                }
                let motion = ShelfCenteredRevealMotion(closing:!opening,reduced:reduced,from:currentProgress)
                if motion.duration == 0 {
                    self.centeredRevealMotion = nil
                    self.finishReveal(epoch:epoch,opening:opening,reduced:reduced)
                    return
                }
                self.revealMotion = nil
                CATransaction.begin()
                CATransaction.setCompletionBlock { [weak self, motion] in
                    MainActor.assumeIsolated {
                        guard let self, self.intent.presentationEpoch == epoch,
                              self.centeredRevealMotion === motion else { return }
                        self.finishReveal(epoch:epoch,opening:opening,reduced:reduced)
                    }
                }
                host.animateCentered(motion)
                if opening && self.pendingRevealFocus { self.panel?.displayIfNeeded() }
                self.panel?.alphaValue = 1
                motion.start = CACurrentMediaTime()
                self.centeredRevealMotion = motion
                CATransaction.commit()
                CATransaction.flush()
            }
            revealSubmission = submit
            DispatchQueue.main.async(execute:submit)
            return
        }
        revealEnvelope = ShelfReveal.envelope(anchor: opener,destination: revealFrame)
        let envelope = reduced ? revealFrame.insetBy(dx:-ShelfReveal.shadowInset,dy:-ShelfReveal.shadowInset) : revealEnvelope
        if panel.frame != envelope { panel.setFrame(envelope,display:false) }
        let (origin,destination) = Self.revealCoordinates(opener,revealFrame,in:envelope)
        canvas?.suspendPointerLight()
        // CA owns completion. The glass plate samples this same clock after commit.
        let submit = DispatchWorkItem { [weak self] in
            guard let self, let host = self.revealHost, self.intent.presentationEpoch == epoch else { return }
            self.revealSubmission = nil
            if self.revealMotion == nil && self.centeredRevealMotion == nil && self.revealProgress == (opening ? 1 : 0) {
                self.finishReveal(epoch:epoch,opening:opening,reduced:reduced)
                return
            }
            self.centeredRevealMotion = nil
            let motion = ShelfRevealMotion(animation:self.animation,closing:!opening,reduced:reduced,
                                           from:self.revealProgress,previous:self.revealMotion)
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self, motion] in
                MainActor.assumeIsolated {
                    guard let self, self.intent.presentationEpoch == epoch,
                          self.revealMotion === motion else { return }
                    self.finishReveal(epoch:epoch,opening:opening,reduced:reduced)
                }
            }
            host.animate(motion,origin:origin,destination:destination,softFocus:self.animation.usesSoftFocus)
            if opening && self.pendingRevealFocus { self.panel?.displayIfNeeded() }
            self.panel?.alphaValue = 1
            motion.start = CACurrentMediaTime()
            self.revealMotion = motion
            CATransaction.commit()
            CATransaction.flush()
        }
        revealSubmission = submit
        DispatchQueue.main.async(execute:submit)
    }

    // The model is already at the destination. On actual input, release
    // the residual travel at the same point as an opening folder.
    private func finishRevealForInput() {
        guard intent.wantsVisible, revealSubmission == nil else { return }
        if let motion = centeredRevealMotion {
            guard !motion.reduced, CACurrentMediaTime()-motion.start >= motion.duration*0.7 else { return }
            finishReveal(epoch:intent.presentationEpoch,opening:true,reduced:false,handlingInput:true)
            return
        }
        guard let motion = revealMotion, !motion.reduced,
              CACurrentMediaTime()-motion.start >= ShelfSpring.openingInteractionDelay*motion.duration/ShelfSpring.duration(closing:false) else { return }
        finishReveal(epoch:intent.presentationEpoch,opening:true,reduced:false,handlingInput:true)
    }

    private func finishReveal(epoch:UInt64,opening:Bool,reduced:Bool,handlingInput:Bool = false) {
        let wasCentered = centeredRevealMotion != nil
        revealMotion = nil
        centeredRevealMotion = nil
        revealProgress = opening ? 1 : 0
        guard opening else { finishClose(epoch:epoch); return }
        if wasCentered {
            revealHost?.settleCenteredReveal()
            opacity = 1
        } else if !reduced && revealHost?.settleFlatReveal() == true {
            opacity = 1
        } else { settleReveal() }
        _ = intent.presented(epoch:epoch)
        revealHost?.setHeaderVisible(true)
        if pendingRevealFocus {
            pendingRevealFocus = false
            if panel?.isKeyWindow == true, let canvas,
               !canvas.keyboardFocusVisible, canvas.search.activeEditor == nil {
                canvas.focusSearch(explicit:false)
            }
        }
        // A local event monitor runs before AppKit resolves the target. Let
        // this event arm the visible tile or submit the visible selection
        // before a pending scan can move a different app into its place.
        if handlingInput {
            DispatchQueue.main.async { [weak self] in self?.flushDeferredPresentation() }
        } else { flushDeferredPresentation() }
    }

    static func genieDirection(anchor: NSRect, panel: NSRect) -> GenieDirection {
        // Prefer the adjoining edge, even when a left-aligned taskbar puts the
        // button farther horizontally than vertically from the panel's centre.
        if anchor.maxY <= panel.minY { return .bottom }
        if anchor.minY >= panel.maxY { return .top }
        if anchor.maxX <= panel.minX { return .left }
        if anchor.minX >= panel.maxX { return .right }
        return anchor.midY < panel.midY ? .bottom : .top
    }
    static func genieTarget(anchor: NSRect, direction: GenieDirection,
                            backingScale: CGFloat) -> NSRect {
        // Match the button's actual material contour, rather than its rectangular
        // hit area. Compute one chord half a physical pixel inside the facing edge
        // so the passage meets the antialiased outline without a floating gap.
        let pixel = 1 / max(1,backingScale)
        let depth = min(pixel/2,min(anchor.width,anchor.height)/4)
        let shape = ConcentricCapsule.launcher(height:anchor.height).path(in:anchor)
        let vertical = direction == .bottom || direction == .top || direction == .auto
        let facing: CGFloat
        switch direction {
        case .auto,.bottom: facing = anchor.maxY-depth
        case .top: facing = anchor.minY+depth
        case .left: facing = anchor.minX+depth
        case .right: facing = anchor.maxX-depth
        }
        func inside(_ cross: CGFloat) -> Bool {
            let point = vertical ? CGPoint(x:cross,y:facing) : CGPoint(x:facing,y:cross)
            return shape.contains(point)
        }
        let low = vertical ? anchor.minX : anchor.minY
        let high = vertical ? anchor.maxX : anchor.maxY
        let middle = (low+high)/2
        var lowerOutside = low, lowerInside = middle
        var upperInside = middle, upperOutside = high
        // Preflight only: no path queries or mask updates in the display-link loop.
        for _ in 0..<24 {
            let lower = (lowerOutside+lowerInside)/2
            if inside(lower) { lowerInside = lower } else { lowerOutside = lower }
            let upper = (upperInside+upperOutside)/2
            if inside(upper) { upperInside = upper } else { upperOutside = upper }
        }
        let span = max(pixel/4,upperInside-lowerInside), seam = pixel/4
        switch direction {
        case .auto,.bottom: return NSRect(x:lowerInside,y:facing-seam,width:span,height:seam)
        case .top: return NSRect(x:lowerInside,y:facing,width:span,height:seam)
        case .left: return NSRect(x:facing-seam,y:lowerInside,width:seam,height:span)
        case .right: return NSRect(x:facing,y:lowerInside,width:seam,height:span)
        }
    }

    private func cancelGenie(resetWarp: Bool = true, preservingGlass: Bool = false) {
        genie.cancel(resetWarp:resetWarp); layerGenie.cancel(); revealHost?.windowWarpActive = false
        if preservingGlass, currentStyle.usesLiquidGlass, let surface = genieSurface, surface.usesNativeMaterial {
            surface.settled()
        } else { unwrapGenieSurface() }
    }
    private func animateGenie(epoch: UInt64, opening: Bool) {
        guard let panel, let host = revealHost else { return }
        canvas?.suspendPointerLight()
        nativeWindowNeedsRenewal = true; hiddenContentPrepared = false
        let complete: () -> Void = { [weak self] in
            guard let self, self.intent.presentationEpoch == epoch else { return }
            self.revealHost?.windowWarpActive = false
            if opening {
                self.genieSurface?.settled()
                // Genie warps the native window, not its prepared content tree.
                // The window, backdrop and shadow already have their final geometry.
                // Re-presenting them here needlessly resubmits the live material and
                // shadow at the same moment WindowServer releases the final warp.
                self.revealProgress = 1; self.opacity = 1
                _ = self.intent.presented(epoch:epoch)
                self.revealHost?.setHeaderVisible(true)
                if self.panel?.isKeyWindow == true, self.canvas?.keyboardFocusVisible != true, self.canvas?.search.activeEditor == nil {
                    self.canvas?.focusSearch(explicit:false)
                }
                self.flushDeferredPresentation()
            } else { self.finishClose(epoch:epoch) }
        }
        if layerGenieEnabled {
            if layerGenie.reverse(opening:opening,duration:genieDuration,completion:complete) {
                if opening, !(panel.isKeyWindow) { panel.orderFrontRegardless(); panel.makeKey() }
                return
            }
            if animateLayerGenie(opening:opening,completion:complete) { return }
            layerGenieFailed = true
            recordEvent("genieLayerFallback")
            unwrapGenieSurface()
            if opening {
                panel.orderFrontRegardless(); panel.makeKey(); canvas?.focusSearch(explicit:false)
            }
            if currentStyle.usesLiquidGlass { animateVisibility(); return }
        }
        // Keep a rapid reversal on the exact same mesh and native window frame.
        if genie.reverse(opening:opening,completion:complete) { return }
        if opening { panel.alphaValue = 0 }
        cancelGenie()
        panel.setFrame(revealFrame.insetBy(dx:-ShelfReveal.shadowInset,dy:-ShelfReveal.shadowInset),display:false)
        host.present(NSRect(origin:.zero,size:revealFrame.size)); host.setHeaderVisible(true)
        host.layoutSubtreeIfNeeded(); panel.displayIfNeeded()
        // Submit the prepared backing at normal opacity before the first warp.
        // A transparent first submission can stay blank until the warp resets.
        // Keep layout hidden; expose only after drawing, immediately before the
        // collapsed mesh is installed in this same run-loop turn.
        if opening { panel.alphaValue = 1 }
        CATransaction.flush()
        host.windowWarpActive = true
        genie.duration = genieDuration
        genie.timingProfile = animation == .genieFast ? .gentleFast : .standard
        genie.passesThroughTarget = true
        // Preserve the established full-duration shadow-clearance track. The
        // passage owns separate bend/travel tracks on the same reversible clock;
        // a short initial retreat would reintroduce a moving shadow at handoff.
        genie.retreatEnd = 1
        genie.retreatEasingType = genie.easingType
        genie.progressHandler = { [weak self] progress in self?.revealProgress = 1-progress }
        genie.failureHandler = { [weak self] error in
            guard let self else { return }
            self.genieFailed = true; self.genieFailureCount += 1; self.cancelGenie()
            self.recordEvent("genieFallback",details:["error":error.rawValue])
            self.animateVisibility()
        }
        let direction = Self.genieDirection(anchor:opener,panel:revealFrame)
        let target = Self.genieTarget(anchor:opener,direction:direction,
                                      backingScale:panel.backingScaleFactor)
        if opening {
            genie.restore(window:panel,from:target,direction:direction,completion:complete)
        } else {
            panel.alphaValue = 1
            genie.minimize(window:panel,to:target,direction:direction,completion:complete)
        }
    }
    private func animateLayerGenie(opening: Bool, completion: @escaping () -> Void) -> Bool {
        guard let panel, let host = revealHost else { return false }
        let source = revealFrame.insetBy(dx:-ShelfReveal.shadowInset,dy:-ShelfReveal.shadowInset)
        let direction = Self.genieDirection(anchor:opener,panel:revealFrame)
        let target = Self.genieTarget(anchor:opener,direction:direction,backingScale:panel.backingScaleFactor)
        let corrected = genie.computeCorrectedFrame(sourceFrame:source,targetFrame:target,direction:direction) ?? source
        let viewport = source.union(corrected).union(target).insetBy(dx:-2,dy:-2).integral
        let surface = genieSurface ?? ShelfGenieSurface(frame:CGRect(origin:.zero,size:viewport.size))
        genieSurface = surface
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if opening { panel.alphaValue = 0 }
        if panel.contentView !== surface { panel.contentView = surface }
        panel.setFrame(viewport,display:false)
        surface.prepare(host:host,source:source,viewport:viewport,scale:panel.backingScaleFactor)
        if opening { panel.orderFrontRegardless(); panel.makeKey() }
        host.setHeaderVisible(true); surface.layoutSubtreeIfNeeded(); panel.displayIfNeeded()
        host.windowWarpActive = true
        layerGenie.failureHandler = { [weak self] in
            guard let self else { return }
            self.layerGenieFailed = true
            self.recordEvent("genieLayerFallback")
            self.unwrapGenieSurface()
            if opening {
                self.panel?.orderFrontRegardless(); self.panel?.makeKey()
                self.canvas?.focusSearch(explicit:false)
            }
            self.animateVisibility()
        }
        let ok = layerGenie.play(layer:surface.motionLayer,source:source,viewport:viewport,target:target,
            direction:direction,opening:opening,duration:genieDuration,
            timing:animation == .genieFast ? .gentleFast : .standard,backingScale:panel.backingScaleFactor,
            backdropMask:surface.usesNativeMaterial ? nil : surface.backdropMask,materialInset:ShelfReveal.shadowInset,
            screen:panel.screen,liveShadowLayer:surface.nativeShadowLayer,liveMaterial:surface.usesNativeMaterial ? { [weak surface] map, visible in
                surface?.presentNativeMaterials(map,visible:visible)
            } : nil,completion:completion)
        panel.alphaValue = 1
        CATransaction.commit()
        CATransaction.flush()
        return ok
    }
    private func unwrapGenieSurface() {
        guard let surface = genieSurface else { return }
        surface.detach(); genieSurface = nil
        if let host = revealHost { panel?.contentView = host }
    }
    private func settleReveal(visibleOpacity: Double = 1, envelope: NSRect? = nil, draw: Bool = true) {
        revealMotion = nil
        centeredRevealMotion = nil
        let envelope = envelope ?? revealFrame.insetBy(dx:-ShelfReveal.shadowInset,dy:-ShelfReveal.shadowInset)
        opacity = visibleOpacity
        if currentStyle.usesLiquidGlass, let surface = genieSurface, surface.usesNativeMaterial, panel?.isVisible == true {
            surface.placeHost(revealFrame,in:envelope,opacity:visibleOpacity,draw:draw)
        } else {
            unwrapGenieSurface()
            revealHost?.place(revealFrame,in:envelope,opacity:visibleOpacity,draw:draw)
        }
    }

    private func finishClose(epoch: UInt64) {
        guard intent.presented(epoch: epoch), !intent.wantsVisible else { return }
        revealMotion = nil
        centeredRevealMotion = nil
        canvas?.keyboardFocusVisible = false
        canvas?.suspendPointerLight()
        panel?.alphaValue = 0; panel?.orderOut(nil); cancelGenie(resetWarp:false)
        revealHost?.setHeaderVisible(false); revealHost?.finishClosedReveal(); revealHost?.cancelDeparture(); launchDepartureActive = false
        revealHost?.setBoundsOrigin(NSPoint(x:-ShelfReveal.shadowInset,y:-ShelfReveal.shadowInset))
        opacity = 0; revealProgress = 0; endVisibleSession(); publishPresence(); flushDeferredPresentation()
        if let deferred = deferredOpeningGesture {
            clearDeferredOpening()
            if intent.lifecycle == .running, ProcessInfo.processInfo.systemUptime <= deferred.expires {
                _ = trackGesture(deferred.sample,at:deferred.anchor,on:deferred.screen,style:deferred.style,latestSample:deferred.latestSample,
                                 firstDisplayInput:deferred.firstDisplayInput)
            } else { onGestureSettled?(deferred.sample.token) }
        }
        scheduleHiddenPreparation()
    }
    private func installVisibleSession() {
        if !preparingGesture, intent.wantsVisible, saveError != nil {
            pendingSaveFailurePrompt = true
        }
        guard localMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown,.rightMouseDown,.otherMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self else { return false }
                if self.handleCoveredOpener(event) { return true }
                if self.alertPopover.isShown, event.window === self.alertPopover.window {
                    let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
                    if !self.alertPopover.containsScreenPoint(point) {
                        self.alertPopover.dismiss(animated: true)
                        return true
                    }
                    return false
                }
                if event.window === self.panel {
                    self.finishRevealForInput()
                    if self.alertPopover.isShown {
                        if let canvas = self.canvas {
                            let localPoint = canvas.convert(event.locationInWindow,from:nil)
                            if !canvas.actionCenterButton.frame.contains(localPoint) {
                                self.alertPopover.dismiss(animated: true)
                                return true
                            }
                        } else {
                            self.alertPopover.dismiss(animated: true)
                        }
                    }
                    let point = self.panel?.convertPoint(toScreen:event.locationInWindow) ?? NSEvent.mouseLocation
                    if !self.visibleInteractionFrame.contains(point) { self.outsideClick(event,source:"shadow-padding") }
                    return false
                }
                if event.window?.parent === self.panel { return false }
                if event.window?.level.rawValue ?? 0 >= NSWindow.Level.popUpMenu.rawValue { return false }
                self.outsideClick(event,source: "local")
                return false
            }; return consumed ? nil : event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in MainActor.assumeIsolated { self?.outsideClick(event,source: "global") } }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.recordEvent("keyDown",details: ["keyCode":Int(event.keyCode),"modifiers":event.modifierFlags.rawValue,"eventWindow":event.windowNumber,"shelfWindow":self?.panel?.windowNumber ?? -1,"composing":self?.canvas?.composing == true])
            guard let self, event.window === self.panel, self.canvas?.composing != true else { return event }
            if self.launchDepartureActive || (self.gestureSession != nil && event.keyCode != 53) { return nil }
            if event.keyCode != 53 { self.finishRevealForInput() }
            if self.intent.wantsVisible, let canvas = self.canvas, canvas.handleEmptySearchPageKey(event) {
                return nil
            }
            let find = event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "f"
            // SwiftUI focus may finish on the next render. Preserve an ordinary
            // initiating text packet while settling; Return still cannot launch.
            if self.presentationAnimating && event.keyCode != 53 && !(find && self.intent.wantsVisible) {
                if [36,76].contains(event.keyCode) { return nil }
                // The first key takes ownership, even if SwiftUI hasn't installed
                // its editor yet. A second focus request would clear queued text.
                let firstKey = self.pendingRevealFocus
                self.pendingRevealFocus = false
                if let canvas = self.canvas, canvas.search.activeEditor == nil {
                    if self.intent.wantsVisible, canvas.keyboardFocusVisible, [123,124,125,126,115,119,116,121].contains(event.keyCode) {
                        return event
                    }
                    if self.intent.wantsVisible, !canvas.keyboardFocusVisible, !canvas.folderPresented, !canvas.heading.editing, event.keyCode == 125 {
                        canvas.search.moveDown?()
                        return nil
                    }
                    if event.modifierFlags.intersection([.command,.control]).isEmpty,
                       let text = event.characters, !text.isEmpty,
                       text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) }) {
                        canvas.keyboardFocusVisible = false
                        canvas.search.focus(explicit:true,initialEvent:event)
                    } else if firstKey {
                        canvas.focusSearch(explicit:false)
                        if canvas.search.activeEditor != nil { return event }
                    }
                    return nil
                }
            }
            if self.canvas?.closingFolder == true { self.canvas?.finishFolderTailForInput() }
            if find {
                self.pendingRevealFocus = false
                self.canvas?.focusSearch()
                return nil
            }
            if event.keyCode == 53 { self.escape(); return nil }
            return event
        }
        startAppRootWatcher()
        requestScan()
        if notificationBadgesEnabled { requestBadgeRefresh?() }
        onRefreshSetupAlerts?()
        if metrics.enabled {
            let timer = Timer(timeInterval: 1,repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.flushDiagnostics() } }
            diagnosticsTimer = timer; RunLoop.main.add(timer,forMode: .common)
        }
    }
    // The temporary animation envelope overlaps the opener. Keep repeated physical
    // clicks on that icon working even while this window covers the taskbar button.
    @discardableResult func handleCoveredOpener(_ event: NSEvent) -> Bool {
        guard !centeredPresentation, occupied, let panel, event.window === panel else { return false }
        let point = panel.convertPoint(toScreen:event.locationInWindow)
        guard opener.contains(point) else { return false }
        // During pinch overpull the live plate can cover the opener itself.
        // Only transparent animation padding should forward to that button.
        if let session = gestureSession, session.playback.visibility > 0,
           ShelfGestureOverpull.presentationFrame(revealFrame,progress:session.progress).contains(point) { return false }
        if event.type == .rightMouseDown, let view=panel.contentView, let menu=openerContextMenu?() {
            openerMenuPresenter.popUp(menu,with:event,for:view)
            return true
        }
        guard event.type == .leftMouseDown,
              let screen = NSScreen.screens.first(where: {
                  ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
              }) else { return false }
        toggle(at: opener,on: screen,style: currentStyle)
        return true
    }
    var visibleInteractionFrame: NSRect {
        guard let session = gestureSession else { return revealFrame }
        return revealFrame.union(ShelfGestureOverpull.presentationFrame(revealFrame,progress:session.progress))
    }
    func updatePointerLight(at screenPoint: NSPoint) {
        guard occupied, intent.wantsVisible, gestureSession == nil, let panel, panel.isVisible, let canvas else {
            canvas?.suspendPointerLight()
            return
        }
        if visibleInteractionFrame.contains(screenPoint) {
            canvas.updatePointerLight(at: panel.convertPoint(fromScreen: screenPoint))
        } else {
            canvas.clearPointerLight()
        }
    }
    func suspendPointerLight() {
        canvas?.suspendPointerLight()
    }
    private func outsideClick(_ event: NSEvent, source: String) {
        let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
        let overOpener = !centeredPresentation && opener.contains(point)
        recordEvent("outsideMouse",details: ["source":source,"windowNumber":event.windowNumber,"windowTitle":event.window?.title ?? "external","x":point.x,"y":point.y,"overOpener":overOpener,"overShelf":panel?.frame.contains(point) == true])
        guard activeDialog == nil, occupied, !overOpener, !visibleInteractionFrame.contains(point) else { return }
        dismiss(.outsideInteraction)
    }
    private func cancelVisiblePrompts() {
        suppressingPromptDrain = true
        activeDialogController?.cancel()
        suppressingPromptDrain = false
        alertPopover.dismiss(animated: false)
    }
    private func endVisibleSession() {
        let endedSession = occupied || localMonitor != nil
        pendingSaveFailurePrompt = false
        pendingCategoryFailurePrompt = nil
        pendingCategoryFailureIsReconcile = false
        cancelVisiblePrompts()
        deferredBadgeProjection = false
        deferredUsageProjection = false
        sessionMostUsedIDs = nil
        for monitor in [localMonitor,globalMonitor,keyMonitor].compactMap({ $0 }) { NSEvent.removeMonitor(monitor) }
        localMonitor = nil; globalMonitor = nil; keyMonitor = nil
        stopAppRootWatcher(); diagnosticsTimer?.invalidate(); diagnosticsTimer = nil
        cancelNavigation(); canvas?.finishSearchHeaderResize(); canvas?.endNativeListScroll(); canvas?.clearDrop(); invalidateBrowseSceneCache()
        flushDiagnostics()
        if endedSession, intent.lifecycle == .running, !intent.wantsVisible { scheduleIdleReclamation() }
    }
    private func project(animateCategoryDensity: Bool = false,prepared:ShelfContentProjection? = nil) {
        guard let canvas else { return }
        // Search/IME and pointer actions can change control geometry during an
        // opening. Finish the reveal before projecting a different optical tree.
        if currentStyle.usesLiquidGlass && genieAnimating && intent.wantsVisible {
            layerGenie.cancel(); revealHost?.windowWarpActive = false
            genieSurface?.settled(); revealProgress = 1; opacity = 1
            _ = intent.presented(epoch:intent.presentationEpoch)
            DispatchQueue.main.async { [weak self] in self?.flushDeferredPresentation() }
        }
        if intent.wantsVisible && !preparingHiddenContent {
            establishedRootGrid = (canvas.rootGridColumns,canvas.rootGridRows)
        }
        projectingView = true
        let restoreY = listScroll
        defer { projectingView = false }
        canvas.configureBrowse(mode:browsePreferences.mode,size:browsePreferences.categorySize)
        canvas.configureCategoryEditing(available:categoryControlsReady)
        let tree = browsing(mode:browsePreferences.mode)
        if let folder = intent.folder, tree.folders[folder] == nil ||
            tree.folders[folder]?.apps.isEmpty == false && tree.visibleItems(in:folder,hiding:hiddenApplications).isEmpty { intent.back() }
        let activeBadges = notificationBadgesEnabled ? notificationBadges : [:]
        if prepared == nil { contentProjectionRevision = browseSceneRevision }
        let explicitFocus = intent.focus
        contentProjection = prepared ?? ShelfContentProjection(tree:tree,applications:apps,visibleCatalogue:visibleCatalogue,
                                                   parents:browsingSnapshot?.index.parents ?? [:],mode:browsePreferences.mode,
                                                   folder:intent.folder,query:intent.query,selection:intent.focus,hidden:hiddenApplications,
                                                   sections:browsePreferences.mode == .list ? alphabetSections : [],
                                                   mostUsed:browsePreferences.mode == .list ? resolvedMostUsedApps() : [],
                                                   folderLimits:canvas.folderLimits,badges:activeBadges)
        intent.focus = contentProjection.selection
        canvas.rootPositions = contentProjection.positions
        artworkUsers.removeAll(keepingCapacity: true)
        for (index,members) in contentProjection.artworkIDs.enumerated() {
            for id in members { artworkUsers[id,default: []].insert(index) }
        }
        populateArtwork(&contentProjection)
        let leavingFolder = canvas.folderPresented
        canvas.project(contentProjection.items,scope:contentProjection.scope,title:contentProjection.title,searching:!contentProjection.query.isEmpty,selection:contentProjection.selection,animateCategoryDensity:animateCategoryDensity)
        intent.page = min(intent.page,max(0,canvas.pages-1)); intent.target = min(intent.target,max(0,canvas.pages-1)); intent.offset = min(intent.offset,Double(max(0,canvas.pages-1)))
        let preservedFocus = explicitFocus != nil && contentProjection.selection == explicitFocus
        if prepared == nil, !preservedFocus, !canvas.verticalList,
           let firstIndex = canvas.pageLayout.geometry.indices(on: intent.page).first,
           contentProjection.items.indices.contains(firstIndex) {
            let firstID = contentProjection.items[firstIndex].id
            if contentProjection.selection != firstID {
                contentProjection.selection = firstID
                intent.focus = firstID
                if intent.folder == nil && intent.query.isEmpty { intent.rootFocus = firstID }
                canvas.selected = firstID
                canvas.content.refreshTileState()
            }
        }
        syncNavigation()
        if prepared == nil {
            if canvas.verticalList { canvas.restoreListScroll(restoreY) }
            // Both folder entry and return own their viewport preparation.
            if !canvas.folderPresented && !leavingFolder {
                canvas.content.prepare()
                canvas.content.layoutSubtreeIfNeeded()
            }
        } else if canvas.verticalList && abs(canvas.listScrollY-restoreY) > 0.5 {
            canvas.restoreListScroll(restoreY)
        }
        deliverArtwork()
        scheduleAdjacentBrowseWarming()
    }
    private func deliverArtwork() {
        guard occupied, let canvas, !contentProjection.items.isEmpty, !artworkDeliveryActive else { return }
        artworkDeliveryActive = true; defer { artworkDeliveryActive = false }
        let started = ProcessInfo.processInfo.systemUptime
        let page = min(canvas.pages-1,max(0,Int(intent.offset.rounded())))
        let order = [page,page+1,page-1].filter { $0 >= 0 && $0 < canvas.pages }
        let indices: [Int]
        if canvas.verticalList {
            indices = canvas.pageLayout.indices(in:canvas.scroll.documentVisibleRect).filter { contentProjection.items.indices.contains($0) }
        } else { indices = order.flatMap { Array(canvas.pageLayout.geometry.indices(on: $0)) } }
        var updates: [Int:[CGImage]] = [:]
        for index in indices { refreshArtwork(at: index,updates: &updates) }
        canvas.applyArtwork(updates)
        let requested = indices.flatMap { contentProjection.artworkIDs[$0].compactMap { apps[$0] } }
        artwork.request(requested)
        metrics.record("preparedImageApplication",since: started)
    }
    private func images(for ids: [String]) -> [CGImage] {
        ids.map { id in apps[id].flatMap { artwork.image(artwork.key($0)) } ?? ShelfTileContent.placeholder }
    }
    private func populateArtwork(_ projection: inout ShelfContentProjection) {
        for index in projection.items.indices {
            projection.items[index].artwork = images(for:projection.artworkIDs[index])
        }
    }
    private func applyPreparedArtwork(_ keys: Set<ArtworkQueue.Key>) {
        if presentationAnimating || canvas?.categoryDensityMotionActive == true {
            if canvas?.categoryDensityMorph?.isPreviewMorph == true {
                var ready: [String:CGImage] = [:]
                for key in keys {
                    if let app = apps[key.id], let image = artwork.image(artwork.key(app)),
                       image !== ShelfTileContent.placeholder {
                        ready[key.id] = image
                    }
                }
                canvas?.categoryDensityMorph?.refreshArtwork(ready)
            }
            deferredArtwork.formUnion(keys)
            return
        }
        guard occupied, let canvas else { return }
        let started = ProcessInfo.processInfo.systemUptime
        var affected = Set<Int>(), updates: [Int:[CGImage]] = [:]
        let ids = Set(keys.map(\.id))
        for id in ids where apps[id] != nil { affected.formUnion(artworkUsers[id] ?? []) }
        for index in affected { refreshArtwork(at: index,updates: &updates) }
        canvas.applyArtwork(updates)
        if let preview = browsePreview {
            applyArtwork(ids,to:preview)
        }
        if let retiring = retiringBrowseScene, retiring !== browsePreview {
            applyArtwork(ids,to:retiring)
        }
        for scene in warmBrowseScenes.values {
            applyArtwork(ids,to:scene)
        }
        metrics.record("preparedImageApplication",since: started)
    }
    private func applyArtwork(_ ids: Set<String>, to scene: ShelfBrowseScene) {
        var prepared: [Int:[CGImage]] = [:]
        for index in scene.projection.items.indices where scene.projection.artworkIDs[index].contains(where:ids.contains) {
            let images = images(for:scene.projection.artworkIDs[index])
            scene.projection.items[index].artwork = images
            if scene.items.indices.contains(index) { scene.items[index].artwork = images }
            prepared[index] = images
        }
        scene.content.applyArtwork(prepared)
    }
    private var hasDeferredPresentation: Bool {
        deferredBadgeProjection || deferredCategoryProjection || deferredUsageProjection || deferredCatalogue != nil || !deferredArtwork.isEmpty
    }
    private func flushDeferredPresentation() {
        guard intent.lifecycle == .running, intent.drag == nil, !presentationAnimating, !projectingView,
              !horizontalMotionActive, canvas?.closingFolder != true, canvas?.categoryDensityMotionActive != true,
              !categoryBusy else { return }
        if let values = deferredCatalogue {
            deferredCatalogue = nil
            applyCatalogue(values.values,applyPreset:values.preset,confirmed:values.confirmed)
        }
        if deferredCategoryProjection, (!occupied || canProjectCategoryChanges) {
            deferredCategoryProjection = false
            if occupied { project() }
        }
        if deferredUsageProjection, canProjectBadgeChanges {
            deferredUsageProjection = false
            if browsePreferences.mode == .list && intent.query.isEmpty { project() }
        }
        if deferredBadgeProjection, canProjectBadgeChanges {
            deferredBadgeProjection = false
            // A reversal can restore a live scene without looking it up in the cache.
            if contentProjectionRevision != browseSceneRevision { project() }
        }
        let keys = deferredArtwork; deferredArtwork.removeAll(keepingCapacity:true)
        if !keys.isEmpty { applyPreparedArtwork(keys) }
        if intent.wantsVisible { scheduleAdjacentBrowseWarming() }
        drainPendingFailurePrompts()
    }
    private func refreshArtwork(at index: Int, updates: inout [Int:[CGImage]]) {
        guard contentProjection.items.indices.contains(index) else { return }
        let images = images(for:contentProjection.artworkIDs[index])
        let old = contentProjection.items[index].artwork
        guard old.count != images.count || !zip(old,images).allSatisfy({ $0 === $1 }) else { return }
        contentProjection.items[index].artwork = images; updates[index] = images
    }
    private func reflow(followingSelection: Bool = false) {
        guard let canvas else { return }
        cancelNavigation()
        let follow = followingSelection || canvas.keyboardFocusVisible
        let page = (follow ? canvas.selected.flatMap { id in contentProjection.items.firstIndex { $0.id == id }.map { canvas.pageLayout.geometry.page(for: $0) } } : nil) ?? intent.target
        intent.navigate(to: page,pages: canvas.pages,visual: Double(page)); intent.settle(epoch: intent.navigationEpoch); syncNavigation()
        if !follow, !canvas.verticalList {
            let selectedOnPage = canvas.selected
                .flatMap { id in contentProjection.items.firstIndex { $0.id == id } }
                .map { canvas.pageLayout.geometry.page(for: $0) == intent.page } ?? false
            if !selectedOnPage,
               let firstIndex = canvas.pageLayout.geometry.indices(on: intent.page).first,
               contentProjection.items.indices.contains(firstIndex) {
                canvas.select(contentProjection.items[firstIndex].id)
            }
        }
    }
    private func query(_ text: String) {
        if !text.isEmpty || canvas?.search.text.isEmpty == false { alertPopover.dismiss(animated: true) }
        if canvas?.verticalList == true, intent.query.isEmpty { listScroll = canvas?.listScrollY ?? 0 }
        queryWork?.cancel()
        cancelDrag(restore: true); cancelNavigation(); canvas?.cancelContentMotion()
        let generation = intent.generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.intent.generation == generation, self.intent.wantsVisible, self.canvas?.composing != true else { return }
            let start = ProcessInfo.processInfo.systemUptime
            self.intent.focus = self.canvas?.selected; self.intent.search(text); self.project()
            self.metrics.record("queryProjectionHandler",since: start)
            if let canvas = self.canvas { NSAccessibility.post(element: canvas.content,notification: .layoutChanged) }
        }
        queryWork = work; DispatchQueue.main.asyncAfter(deadline: .now()+0.02,execute: work)
    }
    private func resumeInterruptedPageIfNeeded() {
        guard let canvas, !canvas.verticalList, !canvas.folderPresented, browseEdge == nil, gestureToken == nil, pagePlayback == nil,
              intent.wantsVisible, !projectingView, !canvas.browseTransition.active,
              abs(intent.offset-Double(intent.target)) > 0.001 else { return }
        animatePage()
    }
    private func cancelBrowseGesture(resumePendingPage: Bool = true) {
        canvas?.cancelOuterBounce()
        outerBounce = nil
        let hadEdge = browseEdge != nil
        if hadEdge {
            canvas?.browseTransition.cancel()
            cancelledBrowseInput = true; gestureInput = nil; browseGestureOwner = nil
            pendingListEvents.removeAll()
        } else if gestureInput != nil, browseGestureOwner?.owner == .pending {
            // Geometry/state invalidation removes edge eligibility without
            // breaking an already-owned ordinary page or vertical gesture.
            browseGestureOwner = ShelfBrowseGestureOwner(origin:nil)
        }
        browseEdge = nil
        if canvas?.browseTransition.active != true {
            browsePreview = nil
            if canvas?.browseTransition.hasHandoff != true { retiringBrowseScene = nil }
        }
        if resumePendingPage && hadEdge { resumeInterruptedPageIfNeeded() }
    }
    private func isRootBrowseEdgeEligible(_ canvas: ShelfCanvas) -> Bool {
        intent.folder == nil && canvas.canAdoptBrowseScene && intent.query.isEmpty && !canvas.searching && canvas.search.text.isEmpty &&
        !canvas.editingApps && !canvas.letterIndex.scrubbing &&
        activeDialog == nil && !removingApp && !canvas.contentMotionActive && !presentationAnimating
    }
    private func requestBrowseSceneArtwork(_ scene: ShelfBrowseScene) {
        let visible = scene.mode == .list
            ? scene.pageLayout.indices(in:scene.scroll.documentVisibleRect)
            : Array(scene.pageLayout.geometry.indices(on:scene.page))
        artwork.request(visible.flatMap { scene.projection.artworkIDs[$0].compactMap { apps[$0] } })
    }
    private func buildBrowseScene(for mode: ShelfBrowseMode, entryFrom: ShelfBrowseMode?) -> ShelfBrowseScene? {
        guard let canvas else { return nil }
        let bookmark = browseBookmarks[mode]
        let listY = CGFloat(listScroll)
        let reclaimed: ShelfBrowseScene?
        if entryFrom == nil, (canvas.browseTransition.active || canvas.browseTransition.hasHandoff), !canvas.browseTransition.previewing,
           let retiring = retiringBrowseScene, retiring.mode == mode, retiring.stage.superview === canvas.rootBackdrop,
           retiring.revision == browseSceneRevision, retiring.canvasSize == canvas.bounds.size,
           retiring.scroll.appearance?.name == canvas.effectiveAppearance.name,
           mode != .categories || retiring.categorySize == browsePreferences.categorySize {
            retiringBrowseScene = nil
            if browsePreview === retiring { browsePreview = nil }
            reclaimed = retiring
        } else {
            reclaimed = nil
        }
        let candidate = reclaimed ?? warmBrowseScenes.removeValue(forKey:mode)
        if let cached = candidate,
           cached.revision == browseSceneRevision,
           cached.canvasSize == canvas.bounds.size,
           cached.scroll.appearance?.name == canvas.effectiveAppearance.name,
           mode != .categories || cached.categorySize == browsePreferences.categorySize {
            let targetPage = entryFrom.map { ShelfBrowseMode.edgeEntryPage(entering:mode,from:$0,pages:cached.pages) }
                ?? min(max(0,bookmark?.page ?? 0),max(0,cached.pages-1))
            let targetFocus = entryFrom != nil ? (bookmark?.page == targetPage ? bookmark?.focus : nil) : bookmark?.focus
            let listMoved = mode == .list && abs(cached.scroll.contentView.bounds.minY-listY) > 0.5
            let needsReposition = cached.stage.superview !== canvas.rootBackdrop
                ? (cached.page != targetPage || !cached.alignedWithPage || listMoved || cached.selected != targetFocus)
                : (cached.page != targetPage || listMoved)
            if needsReposition {
                canvas.repositionBrowseScene(cached,page:targetPage,listScrollY:listY,selection:targetFocus)
            }
            return cached
        }
        if let candidate, candidate.stage.superview === canvas.parkedBrowseHost {
            candidate.stage.removeFromSuperview()
        }
        let tree = browsing(mode:mode)
        let activeBadges = notificationBadgesEnabled ? notificationBadges : [:]
        var projection = ShelfContentProjection(tree:tree,applications:apps,visibleCatalogue:visibleCatalogue,
            parents:ShelfArrangementIndex(tree).parents,mode:mode,folder:nil,query:"",selection:bookmark?.focus,
            hidden:hiddenApplications,sections:mode == .list ? alphabetSections : [],
            mostUsed:mode == .list ? resolvedMostUsedApps() : [],
            folderLimits:canvas.folderLimits,badges:activeBadges)
        populateArtwork(&projection)
        let requestedPage = entryFrom.map { ShelfBrowseMode.edgeEntryPage(entering:mode,from:$0,pages:Int.max) } ?? (bookmark?.page ?? 0)
        let scene = canvas.makeBrowseScene(mode:mode,page:requestedPage,listScrollY:listY,
                                           categorySize:browsePreferences.categorySize,projection:projection,revision:browseSceneRevision)
        if let entryFrom {
            let entryPage = ShelfBrowseMode.edgeEntryPage(entering:mode,from:entryFrom,pages:scene.pages)
            let entryFocus = bookmark?.page == entryPage ? bookmark?.focus : nil
            if scene.page != entryPage || scene.selected != entryFocus {
                canvas.repositionBrowseScene(scene,page:entryPage,listScrollY:listY,selection:entryFocus)
            }
        }
        return scene
    }
    private var pageWarmScheduled = false
    private var warmBatchSize = 4
    private var warmDirection = 1
    private func schedulePageWarming() {
        guard !pageWarmScheduled else { return }
        pageWarmScheduled = true
        let delay = pagePlayback == nil ? 0.008 : 0.002
        DispatchQueue.main.asyncAfter(deadline:.now()+delay) { [weak self] in
            guard let self else { return }
            self.pageWarmScheduled = false
            guard self.intent.lifecycle == .running, self.intent.wantsVisible, self.intent.drag == nil,
                  !self.presentationAnimating, let canvas = self.canvas,
                  !canvas.browseTransition.active, !canvas.closingFolder,
                  !canvas.categoryDensityMotionActive, !canvas.previewDensityAnimating else { return }
            let tracking = self.gestureToken != nil
            let budget = tracking ? 0.004 : 0.006
            let count = tracking ? min(3,self.warmBatchSize) : self.warmBatchSize
            let started = CACurrentMediaTime()
            guard canvas.content.warmPageBatch(direction:self.warmDirection,tracking:tracking,count:count) else { return }
            let cost = CACurrentMediaTime()-started
            if cost > budget { self.warmBatchSize = max(1,count-1) }
            else if cost < budget*0.75 { self.warmBatchSize = min(6,count+1) }
            self.schedulePageWarming()
        }
    }
    private func scheduleAdjacentBrowseWarming(delay: TimeInterval = 0) {
        schedulePageWarming()
        guard !browseWarmScheduled else { return }
        browseWarmScheduled = true
        let generation = intent.generation
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline:.now()+delay) { [weak self] in
                self?.runAdjacentBrowseWarming(generation:generation)
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.runAdjacentBrowseWarming(generation:generation)
            }
        }
    }
    private func runAdjacentBrowseWarming(generation: UInt64) {
        browseWarmScheduled = false
        guard intent.lifecycle == .running, intent.generation == generation,
              intent.wantsVisible, let canvas, !presentationAnimating,
              !canvas.browseTransition.active, !canvas.browseTransition.hasHandoff,
              !canvas.categoryDensityMotionActive,
              !canvas.previewDensityAnimating, isRootBrowseEdgeEligible(canvas) else { return }
        let currentMode = browsePreferences.mode
        var candidates: [(mode:ShelfBrowseMode,entryFrom:ShelfBrowseMode?)] = []
        if intent.target <= 0, let previous = currentMode.neighbor(step:-1) {
            candidates.append((previous,currentMode))
        }
        if intent.target >= max(1,canvas.pages)-1, let next = currentMode.neighbor(step:1) {
            candidates.append((next,currentMode))
        }
        for mode in ShelfBrowseMode.allCases where mode != currentMode && !candidates.contains(where:{ $0.mode == mode }) {
            candidates.append((mode,nil))
        }
        @MainActor func isWarm(_ candidate:(mode:ShelfBrowseMode,entryFrom:ShelfBrowseMode?)) -> Bool {
            guard let existing = warmBrowseScenes[candidate.mode],
                  existing.revision == browseSceneRevision,
                  existing.canvasSize == canvas.bounds.size,
                  existing.scroll.appearance?.name == canvas.effectiveAppearance.name,
                  candidate.mode != .categories || existing.categorySize == browsePreferences.categorySize else {
                return false
            }
            let bookmark = browseBookmarks[candidate.mode]
            let expectedPage = candidate.entryFrom.map { ShelfBrowseMode.edgeEntryPage(entering:candidate.mode,from:$0,pages:existing.pages) }
                ?? min(max(0,bookmark?.page ?? 0),max(0,existing.pages-1))
            let expectedFocus = candidate.entryFrom != nil ? (bookmark?.page == expectedPage ? bookmark?.focus : nil) : bookmark?.focus
            let focusMatches: Bool
            if candidate.entryFrom != nil {
                focusMatches = existing.selected == expectedFocus
            } else if let expectedFocus, existing.items.contains(where:{ $0.id == expectedFocus }) {
                focusMatches = existing.selected == expectedFocus
            } else {
                focusMatches = existing.selected == nil || existing.selected == existing.items.first?.id
            }
            let maxListY = max(0,existing.content.bounds.height-existing.scroll.contentView.bounds.height)
            let expectedListY = max(0,min(CGFloat(listScroll),maxListY))
            return existing.page == expectedPage && existing.alignedWithPage && focusMatches &&
                (candidate.mode != .list || abs(existing.listScrollY-expectedListY) <= 0.5)
        }
        guard let nextIndex = candidates.firstIndex(where:{ !isWarm($0) }) else { return }
        let candidate = candidates[nextIndex]
        if let scene = buildBrowseScene(for:candidate.mode,entryFrom:candidate.entryFrom) {
            if let old = warmBrowseScenes.removeValue(forKey:candidate.mode), old.stage.superview === canvas.parkedBrowseHost {
                old.stage.removeFromSuperview()
            }
            warmBrowseScenes[candidate.mode] = scene
            canvas.parkBrowseScene(scene)
            requestBrowseSceneArtwork(scene)
        }
        if candidates[(nextIndex+1)...].contains(where:{ !isWarm($0) }) {
            scheduleAdjacentBrowseWarming(delay:0.016)
        }
    }
    private func beginBrowsePreview(_ mode:ShelfBrowseMode) {
        guard let canvas else { return }
        let currentMode = browsePreferences.mode
        guard let target = buildBrowseScene(for:mode,entryFrom:currentMode) else { return }
        browseEdge = ShelfBrowseEdgeTransition(source:currentMode,target:mode)
        browsePreview = target; retiringBrowseScene = target
        requestBrowseSceneArtwork(target)
        canvas.browseTransition.beginPreview(target:target,reduced:readGestureReduceMotion(),
                                             finished:{ [weak self] in self?.retireBrowseScene($0) },
                                             commit:makeProgrammaticTakeoverCommit())
    }
    private func retireBrowseScene(_ retired:ShelfBrowseScene?) {
        if let retired {
            if browsePreview === retired { browsePreview = nil }
            if retiringBrowseScene === retired { retiringBrowseScene = nil }
        } else if canvas?.browseTransition.active != true {
            browsePreview = nil
            if canvas?.browseTransition.hasHandoff != true { retiringBrowseScene = nil }
        }
        if let retired, let canvas, retired.revision == browseSceneRevision,
           retired.canvasSize == canvas.bounds.size, retired.stage.superview !== canvas.rootBackdrop,
           retired.mode != .categories || retired.categorySize == browsePreferences.categorySize {
            if let old = warmBrowseScenes.removeValue(forKey:retired.mode), old.scroll !== retired.scroll,
               old.stage.superview === canvas.parkedBrowseHost {
                old.stage.removeFromSuperview()
            }
            warmBrowseScenes[retired.mode] = retired
            if retired.stage.superview !== canvas.parkedBrowseHost {
                canvas.parkBrowseScene(retired)
            }
        } else if let retired, retired.stage.superview === canvas?.parkedBrowseHost {
            retired.stage.removeFromSuperview()
        }
        resumeInterruptedPageIfNeeded()
        if hasDeferredPresentation { flushDeferredPresentation() }
        scheduleAdjacentBrowseWarming()
    }
    private func makeProgrammaticTakeoverCommit() -> (ShelfBrowseScene) -> Void {
        { [weak self] prepared in
            guard let self, let canvas = self.canvas else { return }
            canvas.withPreparedBrowseChange {
                self.applyBrowseMode(prepared.mode,prepared:prepared,entryPage:prepared.page)
            }
            self.browsePreview = prepared
        }
    }
    private func finishBrowseGesture(at timestamp:TimeInterval,cancelled:Bool) {
        guard let edge = browseEdge else { return }
        var input = gestureInput
        let velocity = cancelled ? 0 : input?.releaseVelocity(timestamp:timestamp) ?? 0
        let committed = cancelled ? canvas?.browseTransition.targetIsCurrent == true :
            edge.finish(velocity:velocity) != nil
        // Clear ownership before committing, since normal navigation cleanup is
        // also used by state application. Momentum cannot start another preview.
        browseEdge = nil; browseGestureOwner = nil; gestureInput = nil; pendingListEvents.removeAll()
        suppressHorizontalMomentum = true
        canvas?.browseTransition.finishPreview(committing:committed,velocity:velocity*edge.direction)
    }
    private func navigateOrStepBrowse(by step: Int) {
        guard intent.wantsVisible, let canvas, step != 0,
              intent.drag == nil, activeDialog == nil, !removingApp, !canvas.composing else { return }
        if canvas.browseTransition.active {
            guard !canvas.browseTransition.previewing else { return }
            canvas.browseTransition.cancel()
        }
        canvas.cancelOuterBounce()
        let direction = step > 0 ? 1 : -1
        if !canvas.verticalList {
            let next = intent.target + step
            if next >= 0 && next < canvas.pages { navigate(next); return }
            if (direction > 0 && intent.target < canvas.pages - 1) || (direction < 0 && intent.target > 0) {
                navigate(direction > 0 ? canvas.pages - 1 : 0); return
            }
        }
        guard isRootBrowseEdgeEligible(canvas),
              let targetMode = browsePreferences.mode.neighbor(step:direction) else { return }
        let prepared = buildBrowseScene(for:targetMode,entryFrom:browsePreferences.mode)
        let entryPage = prepared?.page ?? ShelfBrowseMode.edgeEntryPage(entering:targetMode,from:browsePreferences.mode,pages:Int.max)
        performBrowseChange(on:canvas,to:targetMode,prepared:prepared,entryPage:entryPage)
    }
    private func cancelNavigation() {
        cancelBrowseGesture(resumePendingPage:false)
        interruptPagePlayback(); gestureToken = nil; gestureInput = nil
        browseGestureOwner = nil; pendingListEvents.removeAll()
        pageMotion = nil
        if canvas?.browseTransition.active != true {
            canvas?.pageLayout.preparedPageRange = nil
            canvas?.content.prepare()
        }
        intent.armed = nil; intent.navigate(to: intent.target,pages: canvas?.pages ?? 1,visual: intent.offset)
    }
    private func navigate(_ page: Int) {
        let start = ProcessInfo.processInfo.systemUptime; defer { metrics.record("navigationHandler",since: start) }
        guard intent.wantsVisible, let canvas, !canvas.verticalList else { return }
        canvas.cancelOuterBounce()
        canvas.cancelCategoryDensityMotion()
        if page != canvas.targetPage { canvas.finishFolderTailForInput() }
        if intent.drag != nil { recordEvent("dragPageRequested",details:["page":page]) }
        interruptPagePlayback(); gestureToken = nil; gestureInput = nil
        intent.focus = canvas.selected; intent.navigate(to: page,pages: canvas.pages,visual: intent.offset)
        pageMotion?.bounds = nil
        animatePage()
    }
    private func animatePage() {
        guard let canvas else { return }
        interruptPagePlayback()
        let epoch = intent.navigationEpoch, from = canvas.trackedOffset, to = Double(intent.target)
        if !contentProjection.items.isEmpty {
            let current = contentProjection.items.firstIndex { $0.id == canvas.selected } ?? 0
            if canvas.pageLayout.geometry.page(for: current) != intent.target {
                let indices = canvas.pageLayout.geometry.indices(on: intent.target)
                let index = canvas.pageLayout.geometry.closestItem(on: intent.target,to: current) ?? indices.first ?? 0
                canvas.select(contentProjection.items[index].id)
            }
        }
        canvas.targetPage = intent.target; canvas.updatePages()
        if abs(to-from) < 0.001 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            pageMotion = nil; intent.settle(epoch:epoch); syncNavigation()
            canvas.pageLayout.preparedPageRange = nil; canvas.content.prepare()
            deliverArtwork(); flushDeferredPresentation(); return
        }
        pageMotion = ShelfPageMotion(position: from,velocity: pageMotion?.velocity ?? 0,target: to,
                                     bounds: pageMotion?.bounds,omega: ShelfPageMotion.pagingOmega(forSpan: abs(to-from)))
        canvas.suspendPointerLight()
        deliverArtwork()
        pagePlayback = ShelfPagePlayback(canvas:canvas,motion:pageMotion!) { [weak self] in
            guard let self, self.intent.navigationEpoch == epoch else { return }
            self.pagePlayback = nil; self.pageMotion = nil
            self.intent.settle(epoch:epoch); self.syncNavigation(); self.deliverArtwork()
            self.flushDeferredPresentation()
            if let canvas = self.canvas { NSAccessibility.post(element:canvas.content,notification:.valueChanged) }
        }
        warmDirection = to > from ? 1 : -1
        schedulePageWarming()
        if intent.target <= 0 || intent.target >= max(1,canvas.pages)-1 { scheduleAdjacentBrowseWarming() }
    }
    private func interruptPagePlayback() {
        guard let playback = pagePlayback else { return }
        pagePlayback = nil
        let current = playback.cancel()
        intent.offset = current.position; pageMotion = current
    }
    private func syncNavigation() {
        canvas?.targetPage = intent.target; canvas?.settledPage = intent.page; canvas?.setOffset(intent.offset); canvas?.updatePages()
    }
    private func wheel(_ event:NSEvent) -> Bool {
        let start = ProcessInfo.processInfo.systemUptime; defer { metrics.record("wheelHandler",since:start) }
        guard intent.wantsVisible, let canvas else { return true }
        if !event.phase.contains(.mayBegin), event.momentumPhase.isEmpty,
           abs(event.scrollingDeltaX) > 0 || abs(event.scrollingDeltaY) > 0 {
            canvas.cancelCategoryDensityMotion()
        }
        let cancelled = event.phase.contains(.cancelled), ending = cancelled || event.phase.contains(.ended)
        if canvas.composing || intent.drag != nil {
            canvas.cancelBrowseTransition()
            if ending { cancelledBrowseInput = false }
            else if gestureInput != nil { cancelledBrowseInput = true }
            finishPageGesture(at:event.timestamp,cancelled:true)
            browseGestureOwner = nil; pendingListEvents.removeAll()
            return true
        }
        let list = canvas.verticalList
        let now = ProcessInfo.processInfo.systemUptime
        if !event.hasPreciseScrollingDeltas || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
            guard !canvas.browseTransition.previewing else { return true }
            let dx = Double(event.scrollingDeltaX), dy = Double(event.scrollingDeltaY)
            if list {
                guard abs(dx) > abs(dy), dx != 0 else { return false }
                if let step = wheelInput.update(dx:dx,dy:0,timestamp:now), step < 0 {
                    navigateOrStepBrowse(by:-1)
                }
                return true
            }
            if let step = wheelInput.update(dx:dx,dy:dy,timestamp:now) { navigateOrStepBrowse(by:step) }
            return true
        }
        if !event.momentumPhase.isEmpty { return !list || suppressHorizontalMomentum }
        if event.phase.contains(.began) { cancelledBrowseInput = false }
        if cancelledBrowseInput {
            if ending { cancelledBrowseInput = false }
            return true
        }
        if intent.armed != nil, !ending,
           event.phase.contains(.mayBegin) || event.phase.contains(.began) || gestureInput == nil {
            intent.armed = nil
            if pagePlayback == nil, pageMotion != nil { animatePage() }
        }
        if event.phase.contains(.mayBegin) { return !list }
        if event.phase.contains(.began) {
            if browseEdge != nil { finishBrowseGesture(at:event.timestamp,cancelled:true) }
            finishPageGesture(at:event.timestamp,cancelled:true)
            browseGestureOwner = nil; pendingListEvents.removeAll(); suppressHorizontalMomentum = false
        }
        if gestureInput == nil {
            guard !ending else { return !list }
            // The edge belongs to the fresh gesture's initial target state.
            // Neither arriving at an edge nor reversing later transfers ownership.
            let eligible = isRootBrowseEdgeEligible(canvas) && !canvas.browseTransition.previewing
            let visible = pagePlayback?.current.position ?? intent.offset
            let onFinalApproach = abs(visible-Double(intent.target)) <= 1
            let origin = eligible && onFinalApproach ? ShelfBrowseEdgeOrigin(mode:browsePreferences.mode,targetPage:intent.target,pages:canvas.pages) : nil
            browseGestureOwner = ShelfBrowseGestureOwner(origin:origin)
            gestureInput = ShelfGestureInput(timestamp:event.timestamp)
        }
        if list && browseGestureOwner?.owner == .pending { pendingListEvents.append(event) }
        let delta = cancelled ? 0 : gestureInput?.update(dx:Double(event.scrollingDeltaX),dy:Double(event.scrollingDeltaY),
            width:Double(canvas.pageLayout.geometry.width),timestamp:event.timestamp) ?? 0
        var effectiveDelta = delta
        // Replay held movement on first claim even if playback ended between events.
        let claiming = !ending && delta != 0 && gestureInput?.axis == .horizontal && browseEdge == nil
        if claiming, browseGestureOwner?.owner == .pending || canvas.browseTransition.active {
            effectiveDelta = gestureInput?.rawPosition ?? delta
        }
        if claiming, canvas.browseTransition.active {
            let total = abs(effectiveDelta)
            let eligibleReverse: (source:ShelfBrowseMode,target:ShelfBrowseMode,direction:Double,targetIsCurrent:Bool)?
            if canvas.browseTransition.canTakeOver, browsePreview != nil,
               let pair = canvas.browseTransition.activePair,
               (pair.targetIsCurrent && effectiveDelta*pair.direction < 0) || (!pair.targetIsCurrent && effectiveDelta*pair.direction > 0) {
                eligibleReverse = pair
            } else {
                eligibleReverse = nil
            }
            if let pair = eligibleReverse {
                if total >= 0.008, let taken = canvas.browseTransition.takeOver() {
                    browseEdge = ShelfBrowseEdgeTransition(source:pair.source,target:pair.target,travel:taken.travel)
                }
            } else if total >= 0.006, !canvas.browseTransition.previewing {
                let origin = isRootBrowseEdgeEligible(canvas) ? ShelfBrowseEdgeOrigin(mode:browsePreferences.mode,targetPage:intent.target,pages:canvas.pages) : nil
                var nextOwner = ShelfBrowseGestureOwner(origin:origin)
                let claimed = nextOwner.claim(axis:.horizontal,displacement:effectiveDelta)
                browseGestureOwner = nextOwner
                if case .mode(let target) = claimed {
                    beginBrowsePreview(target)
                } else {
                    canvas.browseTransition.retireForHandoff()
                }
            }
        }
        if canvas.browseTransition.active, browseEdge == nil, gestureInput?.axis == .horizontal {
            pendingListEvents.removeAll(); suppressHorizontalMomentum = true
            if ending { gestureInput = nil; browseGestureOwner = nil }
            return true
        }
        let owner = browseEdge.map { ShelfBrowseGestureOwner.Owner.mode($0.target) } ??
            browseGestureOwner?.claim(axis:gestureInput?.axis ?? .pending,displacement:effectiveDelta) ?? .pages
        switch owner {
        case .vertical:
            if list {
                let buffered = pendingListEvents; pendingListEvents.removeAll()
                if !buffered.isEmpty { for item in buffered { canvas.scroll.scrollNatively(item) } }
                else { canvas.scroll.scrollNatively(event) }
            }
        case .pending:
            if ending && list { for item in pendingListEvents { canvas.scroll.scrollNatively(item) }; pendingListEvents.removeAll() }
        case .mode(let target):
            suppressHorizontalMomentum = true; pendingListEvents.removeAll()
            if browseEdge == nil {
                canvas.cancelOuterBounce()
                if let playback = pagePlayback {
                    pagePlayback = nil; pageMotion = nil
                    let current = playback.cancel()
                    if abs(current.position-Double(intent.target)) <= 0.001 {
                        intent.settle(epoch:intent.navigationEpoch)
                        syncNavigation()
                    } else {
                        intent.offset = current.position
                        intent.page = intent.target
                    }
                }
                beginBrowsePreview(target)
            }
            browseEdge?.update(displacement:effectiveDelta)
            canvas.browseTransition.display(travel:browseEdge?.unsignedTravel ?? 0)
            if ending { finishBrowseGesture(at:event.timestamp,cancelled:cancelled); return true }
        case .pages:
            pendingListEvents.removeAll(); suppressHorizontalMomentum = true
            let allowBounce = !canvas.folderPresented && !canvas.browseTransition.active && !readGestureReduceMotion()
            if allowBounce, !ending, effectiveDelta != 0, outerBounce == nil,
               let signedOffset = canvas.takeOverOuterBounceOffset() {
                outerBounce = ShelfOuterEdgeBounce(direction:signedOffset >= 0 ? 1 : -1,initialOffset:abs(signedOffset))
            }
            var pageDelta = effectiveDelta
            if list {
                if allowBounce {
                    if !ending && outerBounce == nil && effectiveDelta > 0 { outerBounce = ShelfOuterEdgeBounce(direction:1) }
                    if outerBounce != nil { _ = updateOuterBounce(on:canvas,delta:effectiveDelta) }
                }
            } else if !canvas.browseTransition.active {
                if outerBounce != nil { pageDelta = updateOuterBounce(on:canvas,delta:pageDelta) }
                if pageDelta != 0, gestureToken == nil, let playback = pagePlayback {
                    pagePlayback = nil; pageMotion = nil
                    // A long jump may still settle near its distant destination.
                    // Preserve its existing route until this gesture chooses a new one.
                    let motion = playback.takeOver(delta:pageDelta)
                    intent.offset = motion.position
                    gestureInput?.continuePaging(from:motion,delta:pageDelta,timestamp:event.timestamp)
                }
                let origin = gestureToken == nil ? intent.target : intent.gestureStart
                if !ending, outerBounce == nil, allowBounce,
                   (origin <= 0 && pageDelta < 0) || (origin >= canvas.pages-1 && pageDelta > 0) {
                    let edge = Double(pageDelta < 0 ? 0 : max(0,canvas.pages-1))
                    let room = edge-intent.offset
                    if room*pageDelta <= 0 || abs(pageDelta) >= abs(room) || abs(room) <= 0.0001 {
                        let direction = pageDelta > 0 ? 1.0 : -1.0
                        if room*pageDelta > 0 { pageDelta -= room }
                        gestureToken = nil; pageMotion = nil
                        intent.navigate(to:Int(edge),pages:canvas.pages,visual:edge)
                        intent.settle(epoch:intent.navigationEpoch)
                        syncNavigation()
                        canvas.pageLayout.preparedPageRange = nil
                        canvas.content.prepare()
                        outerBounce = ShelfOuterEdgeBounce(direction:direction)
                        pageDelta = updateOuterBounce(on:canvas,delta:pageDelta)
                    }
                }
            }
            if pageDelta != 0 && !list && !canvas.browseTransition.active {
                let first = gestureToken == nil
                if first {
                    pageMotion = nil
                    gestureToken = intent.beginGesture(visual:intent.offset,fromPage:intent.target)
                }
                if let token = gestureToken {
                    let previous = intent.offset
                    warmDirection = pageDelta > 0 ? 1 : -1
                    intent.updateGesture(token,offset:previous+pageDelta,pages:canvas.pages)
                    if first { canvas.setOffset(intent.offset) }
                    else { canvas.trackDelta(pageDelta,intent:intent) }
                    if previous.rounded() != intent.offset.rounded() { schedulePageWarming() }
                }
            }
        }
        if ending, let bounce = outerBounce {
            var input = gestureInput
            outerBounce = nil; browseGestureOwner = nil; gestureInput = nil
            pendingListEvents.removeAll(); suppressHorizontalMomentum = true
            if cancelled || bounce.offset < 0.0005 { canvas.cancelOuterBounce() }
            else {
                let velocity = input?.releaseVelocity(timestamp:event.timestamp) ?? 0
                canvas.settleOuterBounce(motion:bounce.releaseMotion(rawVelocity:velocity))
            }
            if gestureToken != nil { finishPageGesture(at:event.timestamp,cancelled:cancelled) }
            else { flushDeferredPresentation() }
            return true
        }
        if ending {
            browseGestureOwner = nil; pendingListEvents.removeAll()
            finishPageGesture(at:event.timestamp,cancelled:cancelled)
        }
        return true
    }
    private func updateOuterBounce(on canvas:ShelfCanvas,delta:Double) -> Double {
        let leftover = outerBounce!.update(displacement:delta)
        if outerBounce!.offset > 0 {
            canvas.setOuterBounceTranslation(-CGFloat(outerBounce!.signedOffset)*canvas.pageLayout.geometry.width)
        } else {
            canvas.cancelOuterBounce()
        }
        return leftover
    }
    private func finishPageGesture(at timestamp: TimeInterval,cancelled: Bool) {
        let token = gestureToken
        var input = gestureInput
        gestureToken = nil; gestureInput = nil
        guard let token, let canvas else { return }
        let velocity = cancelled ? 0 : input?.releaseVelocity(timestamp:timestamp) ?? 0
        intent.endGesture(token,velocity:velocity,cancelled:cancelled,pages:canvas.pages)
        pageMotion = ShelfPageMotion(position:intent.offset,velocity:velocity,target:Double(intent.target),
                                     bounds:intent.gestureBounds(pages:canvas.pages))
        canvas.suspendPointerLight()
        if metrics.enabled {
            recordEvent("scrollRelease",details:["epoch":token,"velocity":velocity,"target":intent.target,"cancelled":cancelled])
        }
        animatePage()
    }

    private func activateFocused() {
        guard intent.wantsVisible, let canvas, !canvas.composing, !canvas.bodyInputBlocked else { return }
        // Return immediately after a committed edit must not launch a stale, previous result.
        if canvas.search.text != intent.query {
            queryWork?.cancel(); cancelNavigation()
            intent.focus = canvas.selected; intent.search(canvas.search.text); project()
        }
        if let id = canvas.selected { activate(id) }
    }
    private func activate(_ id: String) {
        guard activeDialog == nil else { return }
        guard intent.wantsVisible, canvas?.bodyInputBlocked != true, canvas?.search.text == intent.query else { return }
        canvas?.cancelCategoryDensityMotion()
        if id.hasPrefix("section:") { return }
        let isMostUsedRow = ShelfLibrary.isMostUsedRow(id)
        let appID = ShelfLibrary.appID(forRowID: id)
        let tree = browsing(mode:browsePreferences.mode)
        if !isMostUsedRow, tree.folders[appID] != nil {
            alertPopover.dismiss(animated: true)
            // Expanded-folder menus may ask to open their own folder before
            // renaming. Keep its original Home bookmark and current page.
            guard intent.folder != appID else { return }
            if browsePreferences.mode == .categories { canvas?.setEditingApps(false) }
            interruptPagePlayback()
            _ = canvas?.folderAnchor(appID)
            let drag = intent.drag; intent.focus = appID
            if intent.folder == nil, let index = contentProjection.items.firstIndex(where: { $0.id == appID }), let canvas { intent.page = canvas.pageLayout.geometry.page(for: index) }
            intent.openFolder(appID); intent.drag = drag
            project(); canvas?.animateScopeChange(); canvas?.window?.makeFirstResponder(canvas?.content); return
        }
        guard canvas?.editingApps != true, !removingApp else { return }
        guard let app = apps[appID], intent.beginLaunch() != nil else { return }
        let crossSpace = requiresSpaceSwitch(app.url)
        recordEvent("launchCommitted",details:["crossSpace":crossSpace])
        let epoch = intent.presentationEpoch &+ 1, generation = intent.generation
        let request: () -> Void = { [weak self] in
            guard let self, self.intent.lifecycle == .running, self.intent.generation == generation,
                  self.intent.presentationEpoch == epoch, !self.intent.wantsVisible else { return }
            self.recordEvent("launchRequested",details:["crossSpace":crossSpace,"panelVisible":self.panel?.isVisible ?? false])
            self.applicationLauncher(app.url) { [weak self] error in
                guard let self else { return }
                if let error {
                    self.recordEvent("launchFailed",details:["app":app.id,"error":error.localizedDescription])
                } else {
                    self.recordUsage(appID: app.id)
                }
            }
        }
        // Only a known cross-Space target waits: finish a 2x departure and hide
        // the panel before asking macOS to activate it and begin a Space switch.
        dismiss(.appLaunch,launchSpeed:crossSpace ? 2 : 1,afterLaunchDeparture:crossSpace ? request : nil)
        CATransaction.flush()
        if !crossSpace { request() }
    }

    private func escape() {
        guard canvas?.composing != true else { return }
        if alertPopover.isShown { alertPopover.dismiss(animated: true); return }
        if canvas?.browseTransition.previewing == true { cancelBrowseGesture(); return }
        if dragID != nil { cancelDrag(restore: true); return }
        if canvas?.editingApps == true { canvas?.setEditingApps(false); intent.armed = nil; return }
        if renameID != nil { canvas?.cancelRename(); renameID = nil; return }
        if !intent.query.isEmpty || canvas?.search.text.isEmpty == false {
            queryWork?.cancel(); cancelNavigation(); canvas?.cancelContentMotion()
            canvas?.search.text = ""; intent.search(""); project(); return
        }
        if intent.folder != nil { back(); return }; dismiss(.escape)
    }
    private func back() {
        guard let canvas, let folder = intent.folder, !canvas.closingFolder else { return }
        cancelNavigation(); intent.focus = canvas.selected
        let epoch = intent.presentationEpoch
        let latestBadge: String?
        if notificationBadgesEnabled {
            let members = browsing(mode:browsePreferences.mode).visibleItems(in:folder,hiding:hiddenApplications)
            latestBadge = AppBadgeAggregation.aggregate(members.compactMap { notificationBadges[$0] })
        } else {
            latestBadge = nil
        }
        canvas.animateFolderClose(badgeText:latestBadge) { [weak self] in
            guard let self, self.intent.wantsVisible, self.intent.presentationEpoch == epoch, self.intent.folder == folder else { return }
            self.intent.back(); self.project(); self.reflow(followingSelection:true)
            if let canvas = self.canvas { canvas.window?.makeFirstResponder(canvas.content) }
            self.flushDeferredPresentation()
        }
    }
    private func beginDrag(_ id: String) -> UUID? {
        guard canvas?.bodyInputBlocked != true else { return nil }
        canvas?.cancelCategoryDensityMotion()
        let categoryCard = browsePreferences.mode == .categories && intent.folder == nil && browsing(mode:browsePreferences.mode).folders[id] != nil
        let categoryMember = browsePreferences.mode == .categories && customCategories && apps[id] != nil && categoryControlsReady
        if browsePreferences.mode == .categories && customCategories && !categoryControlsReady { return nil }
        guard browsePreferences.mode == .custom || categoryCard || categoryMember, !hiddenApplications.contains(id), loaded, intent.query.isEmpty, dragID == nil, browsing(mode:browsePreferences.mode).root.contains(id) || browsing(mode:browsePreferences.mode).parent(of:id) != nil else { return nil }
        if let loadError { presentLoadFailure(loadError); return nil }
        if let saveError { presentSaveFailure(saveError); return nil }
        interruptPagePlayback()
        canvas?.suspendPointerLight()
        canvas?.draggingProjection = true
        let nonce = UUID(); intent.drag = nonce; intent.armed = nil
        dragID = id; dragCommitted = false; dragOrigin = (intent.folder,intent.page,intent.focus)
        recordEvent("dragStarted",details:["id":id,"mode":browsePreferences.mode.rawValue]); return nonce
    }
    @discardableResult func reorderCategories(_ inputPositions: [String:ShelfGrid.Position], columns:Int, rows:Int) -> Bool {
        guard browsePreferences.mode == .categories, intent.folder == nil, intent.query.isEmpty else { return false }
        let tree = browsing(mode:browsePreferences.mode)
        let metrics = canvas!.categoryGridMetrics
        let effective = metrics.effectiveSize(for:browsePreferences.categorySize)
        let positions: [String:ShelfGrid.Position]
        do { positions = try tree.includingHiddenPositions(inputPositions,hiding:hiddenApplications,columns:columns,rows:rows) }
        catch { categoryError = error.localizedDescription; return false }
        let footprints = tree.root.map { tree.folders[$0]?.size.footprint ?? .unit }
        guard Set(positions.keys) == Set(tree.root),
              footprints.allSatisfy({ $0.fits(columns:columns,rows:rows) }) else { return false }
        let grid = ShelfGrid(footprints:footprints,columns:columns,rows:rows,anchors:tree.root.map { positions[$0] })
        guard zip(tree.root,grid.placements).allSatisfy({ positions[$0.0] == $0.1.position }) else { return false }
        let ordered = tree.root.sorted { a,b in
            let x = positions[a]!, y = positions[b]!
            return x.page != y.page ? x.page < y.page : x.row != y.row ? x.row < y.row : x.column < y.column
        }
        let placement = effective == .eighteen ? nil
            : ShelfCategoryGridPlacement(columns:columns,rows:rows,size:effective,positions:positions)
        if customCategories {
            guard categoryControlsReady, var custom = categorySnapshot.state.custom else { return false }
            let action = placement.map(ShelfCategoryLayout.Change.place) ?? .reorderGroups(ordered)
            do {
                _ = try custom.apply(action,installed:ShelfLibrary.categoryApplications(catalogue))
                var next = categorySnapshot.state
                next.custom = custom
                return beginCategoryCommand(.edit(action),optimistic:next) != nil
            } catch { categoryError = error.localizedDescription; return false }
        }
        browsePreferences.categoryOrder = ordered
        browsePreferences.categoryPlacement = placement
        librarySnapshot = nil; invalidateBrowseSceneCache(); saveBrowsePreferences()
        if intent.drag == nil { project() }
        return true
    }
    private func dragBack() {
        guard let nonce = intent.drag else { return }
        recordEvent("dragBack",details:["id":dragID ?? "","scope":intent.folder ?? ""])
        cancelNavigation(); intent.back(); intent.drag = nonce; project()
    }
    private func cancelDrag(restore: Bool, nativeEnded: Bool = false) {
        guard dragID != nil else { return }
        interruptPagePlayback(); pageMotion = nil; gestureToken = nil; gestureInput = nil
        canvas?.pageLayout.preparedPageRange = nil
        recordEvent("dragEnded",details:["id":dragID ?? "","committed":dragCommitted,"nativeEnded":nativeEnded,"targetPage":intent.target,"offset":canvas?.offset ?? -1])
        let shouldRestore = restore && !dragCommitted
        let folderDrop = dragCommitted && intent.folder != nil
        if shouldRestore && !nativeEnded { canvas?.finishLiftImmediately() }
        if dragCommitted { intent.focus = dragID }
        canvas?.draggingProjection = false
        canvas?.clearDrop(); intent.cancelPointer(); dragID = nil; dragCommitted = false
        if shouldRestore, let origin = dragOrigin { intent.folder = origin.0; intent.page = origin.1; intent.target = origin.1; intent.offset = Double(origin.1); intent.focus = origin.2 }
        dragOrigin = nil
        flushDeferredPresentation()
        if occupied {
            project()
            // The drop can create a page or interrupt a turn. Resolve the
            // selected item's final page before the lift returns to its tile.
            if folderDrop { reflow(followingSelection:true) }
        }
        if shouldRestore, intent.folder != nil, let canvas { canvas.window?.makeFirstResponder(canvas.content) }
    }
    private func drop(_ id: String, scope: String?, index: Int, target: String?, positions: [String:ShelfGrid.Position]? = nil) -> Bool {
        guard intent.drag != nil, dragID == id, !dragCommitted else { return false }
        if browsePreferences.mode == .categories {
            guard customCategories, categoryControlsReady, var custom = categorySnapshot.state.custom,
                  apps[id] != nil, let destination = target ?? scope,
                  custom.groups.contains(where:{ $0.id == destination }) else { return false }
            let insertion = target == nil ? browsing(mode:browsePreferences.mode).insertionIndex(index,in:destination,hiding:hiddenApplications) : nil
            let action = ShelfCategoryLayout.Change.insertApps([id],to:destination,index:insertion)
            do {
                guard try custom.apply(action,installed:ShelfLibrary.categoryApplications(catalogue)) else { return false }
                var optimistic = categorySnapshot.state; optimistic.custom = custom
                let accepted = beginCategoryCommand(.edit(action),optimistic:optimistic) != nil
                if accepted { dragCommitted = true }; return accepted
            } catch { categoryError = error.localizedDescription; return false }
        }
        let tree = browsing(mode:browsePreferences.mode), action: ShelfArrangement.Change
        if let target, tree.folders[target] != nil { action = .move(id,folder: target,index: tree.folders[target]!.apps.count) }
        else if let target, tree.folders[id] == nil, scope == nil { action = .combine(id,target,folderID: "folder:"+UUID().uuidString,name: ShelfFolderNaming.name(categories: [apps[id]?.category,apps[target]?.category])) }
        else { action = .move(id,folder:scope,index:tree.insertionIndex(index,in:scope,hiding:hiddenApplications)) }
        let result = change(action,placing:positions)
        if result { dragCommitted = true }; return result
    }
    @discardableResult func change(_ action: ShelfArrangement.Change, placing: [String:ShelfGrid.Position]? = nil) -> Bool {
        guard browsePreferences.mode == .custom, loaded, loadError == nil, saveError == nil else { return false }
        do {
            let keepsPlacement: Bool
            switch action {
            case .rename, .resize: keepsPlacement = true
            case let .move(id,folder,_) where folder != nil && !layout.root.contains(id): keepsPlacement = true
            default: keepsPlacement = false
            }
            let canonical = canonicalRootGridDimensions
            var next = keepsPlacement
                ? layout.admittingApplications(catalogue.map(\.id),columns:canonical.columns,rows:canonical.rows)
                : browsing(mode:browsePreferences.mode)
            if case .resize = action, next.positions == nil {
                // Capture the implicit canonical grid before the first density
                // edit. Its old footprint is the basis for reversible projection.
                next = next.projectedGrid(columns:canonical.columns,rows:canonical.rows)
            }
            var change = action
            if let placing, let grid = establishedRootGrid {
                let complete = try next.includingHiddenPositions(placing,hiding:hiddenApplications,columns:grid.columns,rows:grid.rows)
                try next.apply(.placeRoot(complete,columns:grid.columns,rows:grid.rows))
            }
            if case let .placeRoot(positions,columns,rows) = action {
                change = .placeRoot(try next.includingHiddenPositions(positions,hiding:hiddenApplications,columns:columns,rows:rows),columns:columns,rows:rows)
            }
            if case .combine = action, let dimensions = establishedRootGrid {
                let grid = ShelfGrid(footprints:next.root.map { next.folders[$0]?.size.footprint ?? .unit },columns:dimensions.columns,rows:dimensions.rows,anchors:next.root.map { next.positions?[$0] })
                next.positions = Dictionary(uniqueKeysWithValues:zip(next.root,grid.placements.map(\.position)))
            }
            var resizedPage: Int?
            guard try next.apply(change) else { return false }
            if case let .resize(id,_) = action {
                let dimensions = rootGridDimensions
                resizedPage = next.projectedGrid(columns:dimensions.columns,rows:dimensions.rows).positions?[id]?.page
            }
            if case .placeRoot = action { /* This is an explicit new placement/context. */ }
            else if keepsPlacement { /* Labels and density retain saved anchor intent. */ }
            else { next = next.fillingRootGaps(columns:rootGridDimensions.columns,rows:rootGridDimensions.rows) }
            layout = next; sequence &+= 1
            invalidateBrowseSceneCache()
            enqueueSave(next,sequence: sequence)
            if let resizedPage {
                // Reveal the resized folder's Home footprint, whether the menu
                // was opened from its root icon or the expanded folder.
                if intent.folder != nil { intent.back() }
                intent.page = resizedPage; intent.target = resizedPage; intent.offset = Double(resizedPage)
            }
            // Finish the AppKit drag before replacing/recycling its source views.
            if intent.drag == nil { project() }
            return true
        } catch {
            recordEvent("changeRejected",details: ["error":error.localizedDescription])
            return false
        }
    }
    private func enqueueSave(_ snapshot: ShelfArrangement, sequence: UInt64) {
        let previous = saveTail, acceptedAt = ProcessInfo.processInfo.systemUptime
        recordEvent("saveAccepted",details: ["sequence":sequence])
        saveTail = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            guard self.saveError == nil else { return }
            do {
                self.durable = try await self.writer.save(snapshot,sequence: sequence)
                self.metrics.record("acceptedSaveToAcknowledgement",since: acceptedAt)
                self.recordEvent("saveDurable",details: ["sequence":sequence])
            } catch {
                self.saveError = L10n.fmt("Arrangement not saved: %@", error.localizedDescription)
                self.recordEvent("saveFailed",details: ["sequence":sequence])
                if self.intent.wantsVisible {
                    self.pendingSaveFailurePrompt = true
                    self.drainPendingFailurePrompts()
                }
            }
        }
    }
    func retrySave() {
        guard saveError != nil else { return }; saveError = nil; pendingSaveFailurePrompt = false; enqueueSave(layout,sequence: sequence)
    }
    private func drainPendingFailurePrompts() {
        guard !suppressingPromptDrain, activeDialog == nil, intent.wantsVisible, !presentationAnimating, !authorizingRemoval, !removingApp else { return }
        if pendingSaveFailurePrompt, let saveError {
            presentSaveFailure(saveError)
        } else if pendingLoadFailurePrompt, let loadError {
            presentLoadFailure(loadError)
        } else if let categoryMessage = pendingCategoryFailurePrompt {
            presentCategoryFailure(categoryMessage)
        }
    }
    @discardableResult
    private func presentDialog(_ dialog: AppDialog, completion: @escaping (AppDialogResponse) -> Void = { _ in }) -> Bool {
        guard !suppressingPromptDrain, let panel, intent.wantsVisible, activeDialog == nil, !authorizingRemoval else { return false }
        activeDialog = dialog
        let controller = AppDialogController(dialog:dialog,parent:panel) { [weak self] response in
            guard let self else { return }
            self.activeDialog = nil; self.activeDialogController = nil; self.canvas?.setModalDimmed(false)
            completion(response)
            self.drainPendingFailurePrompts()
        }
        activeDialogController = controller; canvas?.setModalDimmed(true)
        controller.present()
        return true
    }
    private func presentSaveFailure(_ message: String) {
        let dialog = AppDialog(
            title:L10n.tr("Arrangement not saved"),
            message:message,
            actions:[.init(id:0,title:L10n.tr("Retry")),.init(id:1,title:L10n.tr("Cancel"),cancel:true)]
        )
        if presentDialog(dialog,completion:{ [weak self] response in
            if response == .action(0) { self?.retrySave() }
        }) {
            pendingSaveFailurePrompt = false
        }
    }
    private func presentLoadFailure(_ message: String) {
        let dialog = AppDialog(
            title:L10n.tr("Could not load App Panel arrangement"),
            message:L10n.fmt("%@\n\nEditing is disabled until the layout can be loaded.", message),
            actions:[.init(id:0,title:L10n.tr("OK"),cancel:true)]
        )
        if presentDialog(dialog) {
            pendingLoadFailurePrompt = false
        }
    }
    private func presentCategoryFailure(_ message: String) {
        let dialog = AppDialog(
            title:L10n.tr("Categories could not be updated"),
            message:message,
            actions:[.init(id:0,title:L10n.tr("OK"),cancel:true)]
        )
        if presentDialog(dialog) {
            pendingCategoryFailurePrompt = nil
            if pendingCategoryFailureIsReconcile {
                lastPresentedReconcileError = message
                pendingCategoryFailureIsReconcile = false
            }
        }
    }
    private func presentRemovalFailure(name: String, url: URL, error: Error) {
        let dialog = AppDialog(
            title:L10n.fmt("Could not remove “%@”", name),
            message:error.localizedDescription,
            icon:NSWorkspace.shared.icon(forFile:url.path),
            details:url.path,
            actions:[.init(id:0,title:L10n.tr("OK"),cancel:true)]
        )
        presentDialog(dialog)
    }
    private func confirmRemoval(_ id: String) {
        let appID = ShelfLibrary.appID(forRowID: id)
        guard !removingApp, activeDialog == nil, intent.wantsVisible, loaded,
              intent.drag == nil, let app = apps[appID], panel != nil else { return }
        if let loadError { presentLoadFailure(loadError); return }
        if let saveError { presentSaveFailure(saveError); return }
        let target: ShelfRemovalTarget
        do { target = try ShelfRemovalTarget(url: app.url) }
        catch {
            ShelfRemovalFailure.record(error)
            presentRemovalFailure(name:app.name,url:app.url,error:error)
            requestScan()
            return
        }
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == target.url.path
        }
        let dialog = AppDialog(title:L10n.fmt("Move “%@” to the Trash?", app.name),
            message:running.isEmpty ? L10n.tr("This application will be moved to the Trash.") : L10n.tr("The application will quit and be moved to the Trash."),
            icon:NSWorkspace.shared.icon(forFile:target.url.path),
            details:target.url.path,
            actions:[.init(id:0,title:L10n.tr("Move to Trash"),destructive:true),.init(id:1,title:L10n.tr("Cancel"),cancel:true)])
        presentDialog(dialog) { [weak self] response in
            guard let self, response == .action(0) else { return }
            self.removingApp = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                var removalError: Error?
                do {
                    try target.validate()
                    for process in running where !process.isTerminated {
                        guard process.terminate() else { throw ShelfRemovalError(L10n.tr("Could not quit the application.")) }
                    }
                    let deadline = ProcessInfo.processInfo.systemUptime + 15
                    while running.contains(where: { !$0.isTerminated }), ProcessInfo.processInfo.systemUptime < deadline {
                        try await Task.sleep(nanoseconds: 100_000_000)
                    }
                    guard !NSWorkspace.shared.runningApplications.contains(where: {
                        $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == target.url.path
                    }) else { throw ShelfRemovalError(L10n.tr("Quit the application and try again.")) }
                    try await target.recycle()
                    self.requestScan()
                } catch {
                    ShelfRemovalFailure.record(error)
                    removalError = error
                }
                self.removingApp = false
                if let removalError {
                    if ShelfRemovalFailure.needsPermission(removalError) {
                        self.presentRemovalPermission(name:app.name,target:target,error:removalError)
                    } else {
                        self.presentRemovalFailure(name:app.name,url:target.url,error:removalError)
                    }
                } else {
                    self.drainPendingFailurePrompts()
                }
            }
        }
    }
    private func presentRemovalPermission(name: String, target: ShelfRemovalTarget, error: Error) {
        let dialog = ShelfRemovalFailure.dialog(name:name,target:target,error:error)
        presentDialog(dialog) { [weak self] response in
            guard let self, case .action(let id) = response else { return }
            switch ShelfRemovalRecoveryAction(rawValue:id) {
            case .authorize:
                self.authorizeRemoval(name:name,target:target)
            case .finder:
                do {
                    // Permission recovery must never reveal a replaced copy.
                    try target.validate()
                    self.dismiss(.outsideInteraction)
                    NSWorkspace.shared.activateFileViewerSelecting([target.url])
                } catch {
                    ShelfRemovalFailure.record(error)
                    self.presentRemovalFailure(name:name,url:target.url,error:error)
                }
            case .appManagement:
                self.dismiss(.settings)
                NSWorkspace.shared.open(ShelfRemovalFailure.appManagementURL)
            default: break
            }
        }
    }
    private var authorizingRemoval = false
    private func authorizeRemoval(name: String, target: ShelfRemovalTarget) {
        guard !removingApp, !authorizingRemoval else { return }
        removingApp = true; authorizingRemoval = true; canvas?.setModalDimmed(true)
        Task { @MainActor [weak self] in
            guard let self else { return }
            var failure: Error?
            do {
                try target.validate()
                guard !NSWorkspace.shared.runningApplications.contains(where: {
                    $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == target.url.path
                }) else { throw ShelfRemovalError(L10n.tr("Quit the application and try again.")) }
                try await ShelfAuthorizedTrash.recycle(target)
                self.requestScan()
            } catch is CancellationError {
            } catch {
                ShelfRemovalFailure.record(error)
                failure = error
            }
            self.removingApp = false; self.authorizingRemoval = false
            self.canvas?.setModalDimmed(false)
            if self.intent.wantsVisible { NSApp.activate(ignoringOtherApps:true); self.panel?.makeKey() }
            if let failure {
                self.presentRemovalFailure(name:name,url:target.url,error:failure)
            } else {
                self.drainPendingFailurePrompts()
            }
        }
    }
    private func contextMenu(_ id: String) -> AppMenu {
        var menu = AppMenu()
        let tree = browsing(mode:browsePreferences.mode)
        if id.hasPrefix("section:") { return menu }
        let isMostUsedRow = ShelfLibrary.isMostUsedRow(id)
        let appID = ShelfLibrary.appID(forRowID: id)
        if !isMostUsedRow, let folder = tree.folders[appID] {
            if browsePreferences.mode == .categories {
                menu.command(L10n.tr("Open Category")) { [weak self] in self?.activate(appID) }
                guard loaded, loadError == nil, saveError == nil else { return menu }
                menu.command(L10n.tr("Arrange Categories…")) { [weak self] in self?.canvas?.setEditingApps(true) }
                menu.divider()
                menu.command(L10n.tr("Manage Apps & Categories…"),symbol:"square.grid.2x2",enabled:categoryControlsReady) { [weak self] in
                    self?.onManageCategories?(appID)
                }
                return menu
            }
            menu.command(L10n.tr("Open Folder")) { [weak self] in self?.activate(appID) }
            guard loaded, loadError == nil, saveError == nil, browsePreferences.mode == .custom else { return menu }
            menu.command(L10n.tr("Rename Folder…")) { [weak self] in
                guard let self else { return }
                let epoch = self.intent.presentationEpoch
                self.recordEvent("rename",details: ["phase":"requestedAfterMenu"])
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.intent.wantsVisible, self.intent.presentationEpoch == epoch else { return }
                    self.activate(appID); self.renameID = appID; self.canvas?.beginRename(folder.name)
                }
            }
            var sizes = AppMenu()
            for size in ShelfFolderSize.homeSizes {
                let icon: String
                switch size {
                case .small: icon = "folder"
                case .four: icon = "square.grid.2x2"
                case .nine: icon = "square.grid.3x3"
                case .eighteen, .twentySeven: icon = "rectangle.grid.3x2"
                }
                sizes.command(size.title,symbol:icon,checked:folder.size == size) { [weak self] in self?.change(.resize(appID,size)) }
            }
            menu.submenu(L10n.tr("Folder Size"),symbol:"square.grid.2x2",sizes)
            menu.divider()
            menu.command(L10n.tr("Edit Apps…"),symbol:"square.and.pencil") { [weak self] in self?.canvas?.setEditingApps(true) }
            menu.command(L10n.tr("Ungroup Folder")) { [weak self] in self?.change(.dissolve(appID)) }
            return menu
        }
        menu.command(L10n.tr("Open")) { [weak self] in self?.activate(id) }
        if let app = apps[appID] {
            menu.command(L10n.tr("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([app.url]) }
        }
        if isMostUsedRow, apps[appID] != nil {
            menu.divider()
            menu.command(L10n.tr("Remove from Most used"),symbol:"star.slash") { [weak self] in
                self?.removeFromMostUsed(appID)
            }
        }
        guard loaded, loadError == nil, saveError == nil else { return menu }
        if allowTaskbarPinning && apps[appID] != nil && !appID.hasPrefix("path:") {
            menu.divider()
            let pinned = isPinnedToTaskbar?(appID) ?? false
            menu.command(pinned ? L10n.tr("Unpin from Taskbar") : L10n.tr("Pin to Taskbar"),symbol:pinned ? "pin.slash" : "pin") { [weak self] in
                self?.onTogglePinToTaskbar?(appID)
            }
        }
        if !isMostUsedRow, browsePreferences.mode == .custom, browsingSnapshot?.index.parents[appID] != nil {
            menu.command(L10n.tr("Move Out of Folder")) { [weak self] in self?.change(.move(appID,folder: nil,index: tree.root.count)) }
        }
        if !isMostUsedRow, browsePreferences.mode == .categories, customCategories, apps[appID] != nil, let custom = categorySnapshot.state.custom {
            var destinations = AppMenu()
            for group in custom.groups {
                destinations.command(group.displayName,enabled:categoryControlsReady && custom.assignments[appID] != group.id,checked:custom.assignments[appID] == group.id) { [weak self] in
                    Task { await self?.changeCategories(.edit(.moveApps([appID],to:group.id))) }
                }
            }
            menu.submenu(L10n.tr("Move to Category"),enabled:categoryControlsReady,destinations)
        }
        menu.command(L10n.tr("Edit Apps…"),symbol:"square.and.pencil") { [weak self] in self?.canvas?.setEditingApps(true) }
        if let app = apps[appID] {
            menu.divider()
            menu.command(L10n.tr("Hide from App Panel"),symbol:"eye.slash",enabled:categoryControlsReady) { [weak self] in
                Task { await self?.changeCategories(.visibility([appID],hidden:true)) }
            }
            if !ShelfRemovalKind.protectedPath(app.url), app.removalKind != .protected {
                menu.command(L10n.tr("Move to Trash…"),symbol:"trash") { [weak self] in self?.confirmRemoval(appID) }
            }
        }
        return menu
    }
    func setSetupAlerts(_ alerts: [SetupAlertItem]) {
        setupAlerts = alerts
        canvas?.setSetupAlertCount(alerts.count)
        if alertPopover.isShown {
            alertPopover.update(alerts:alerts,usesLiquidGlass:canvas?.usesLiquidGlass ?? false,appearance:canvas?.effectiveAppearance)
        }
    }
    private func toggleAlertPopover() {
        if alertPopover.isShown {
            alertPopover.dismiss(animated: true)
            return
        }
        guard let panel, let canvas, !setupAlerts.isEmpty else { return }
        alertPopover.onAction = { [weak self] id in self?.onAlertAction?(id) }
        alertPopover.onIgnore = { [weak self] id in self?.onIgnoreAlert?(id) }
        alertPopover.onIgnoreAll = { [weak self] in self?.onIgnoreAllAlerts?() }
        let anchorInPanel = canvas.actionCenterButton.convert(canvas.actionCenterButton.bounds,to:nil)
        let anchorScreen = panel.convertToScreen(anchorInPanel)
        alertPopover.show(anchoredTo:anchorScreen,in:panel,alerts:setupAlerts,usesLiquidGlass:canvas.usesLiquidGlass,appearance:canvas.effectiveAppearance)
    }
    var persistenceState: (loaded: Bool, layout: ShelfArrangement, accepted: UInt64, durable: UInt64, error: String?) {
        (loaded,layout,sequence,durable,saveError)
    }
    func drainSaves() async { await saveTail?.value; await usageSaveTask?.value }
    func stop() async throws {
        guard intent.lifecycle != .stopped else { return }
        cancelGesturePreparation()
        hiddenPreparation?.cancel(); hiddenPreparation = nil
        categoryCatalogueReady = false
        deferredCatalogue = nil; scanAgain = false
        catalogueAdmissionOrder.removeAll()
        usageSeedToken &+= 1
        usageSeedTask?.cancel(); usageSeedTask = nil
        sessionMostUsedIDs = nil; usageLoaded = false; usageLoadFailed = false; needsSpotlightUsageSeed = false; deferredUsageProjection = false
        dismiss(.hostShutdown); intent.beginStop()
        discovery?.cancel(); discovery = nil; rescanWork?.cancel(); queryWork?.cancel()
        idleReclaimWork?.cancel(); idleReclaimWork = nil
        memoryPressure?.cancel(); memoryPressure = nil
        for (center,token) in tokens { center.removeObserver(token) }; tokens.removeAll()
        artwork.stop(); stopAppRootWatcher(); cancelNewAppAICategorization(); await saveTail?.value; await browseSave?.value; await usageSaveTask?.value; _ = await categoryTask?.value
        intent.finishStop()
        if let saveError { throw ShelfDataError.invalid(saveError) }
    }
    private var horizontalMotionActive: Bool {
        pagePlayback != nil || gestureToken != nil || outerBounce != nil ||
            canvas?.outerBounceActive == true || canvas?.browseTransition.active == true ||
            canvas?.browseTransition.liveStageAnimating == true
    }
    private var canProjectCategoryChanges: Bool {
        intent.drag == nil && !presentationAnimating && !horizontalMotionActive &&
            canvas?.closingFolder != true && canvas?.contentMotionActive != true &&
            canvas?.categoryDensityMotionActive != true
    }
    private var canProjectBadgeChanges: Bool {
        occupied && !presentationAnimating && canvas?.closingFolder != true &&
            canvas?.contentMotionActive != true && canvas?.categoryDensityMotionActive != true &&
            !horizontalMotionActive && intent.drag == nil
    }
    func configureNotificationBadges(enabled: Bool, badges: [String:String]) {
        let changed = notificationBadgesEnabled != enabled || notificationBadges != badges
        notificationBadgesEnabled = enabled
        notificationBadges = badges
        if enabled && intent.wantsVisible { requestBadgeRefresh?() }
        guard changed else { return }
        projectBadgeChanges()
    }
    func updateNotificationBadges(_ badges: [String:String]) {
        guard notificationBadges != badges else { return }
        notificationBadges = badges
        guard notificationBadgesEnabled else { return }
        projectBadgeChanges()
    }
    private func projectBadgeChanges() {
        invalidateBrowseSceneCache()
        if canProjectBadgeChanges {
            deferredBadgeProjection = false
            project()
        } else if occupied {
            deferredBadgeProjection = true
        }
    }
    private func startAppRootWatcher() {
        guard appRootStream == nil else { return }
        let paths = index.watchedRoots.filter { FileManager.default.fileExists(atPath: $0.path) }.map(\.path)
        guard !paths.isEmpty else { return }
        let box = WeakShelfPortalBox(self)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passRetained(box).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<WeakShelfPortalBox>.fromOpaque(info).retain()
                return info
            },
            release: { info in
                guard let info else { return }
                Unmanaged<WeakShelfPortalBox>.fromOpaque(info).release()
            },
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let box = Unmanaged<WeakShelfPortalBox>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { box.portal?.requestScan() }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        guard let stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, flags) else {
            Unmanaged<WeakShelfPortalBox>.fromOpaque(context.info!).release()
            return
        }
        Unmanaged<WeakShelfPortalBox>.fromOpaque(context.info!).release()
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        if FSEventStreamStart(stream) {
            appRootStream = stream
        } else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
    private func stopAppRootWatcher() {
        guard let stream = appRootStream else { return }
        appRootStream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
    var gestureDiagnosticsEnabled: Bool { metrics.enabled || callbackTrace.enabled }
    func recordGestureDiagnostic(_ name: String, details: @autoclosure () -> [String:Any]) { recordEvent(name,details:details()) }
    private func measureGesturePreparation<T>(_ stage: String, active: Bool? = nil, _ work: () -> T) -> T {
        guard (active ?? preparingGesture), gestureDiagnosticsEnabled else { return work() }
        let start = CACurrentMediaTime()
        defer { recordEvent("gesturePreparationStage",details:["stage":stage,"seconds":CACurrentMediaTime()-start]) }
        return work()
    }
    private func traceCallback(_ name: String, details: @autoclosure () -> [String:Any]) {
        callbackTrace.record(name,details:details())
    }
    private func recordEvent(_ name: String, details: @autoclosure () -> [String:Any] = [:]) {
        guard gestureDiagnosticsEnabled else { return }
        let resolved = details()
        callbackTrace.record(name,details:resolved)
        guard metrics.enabled else { return }
        var value = resolved; value["event"] = name; value["uptime"] = ProcessInfo.processInfo.systemUptime
        value["keyWindow"] = panel?.isKeyWindow == true; value["hostActive"] = NSApp?.isActive == true
        value["responder"] = panel?.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
        if proofEvents.count >= 128 { proofEvents.removeFirst() }; proofEvents.append(value)
    }
    private func flushDiagnostics() {
        guard metrics.enabled else { return }
        let capacity = canvas?.capacity ?? 1, page = intent.page
        let ids = (canvas?.pageLayout.geometry.indices(on: page) ?? []).compactMap { contentProjection.items.indices.contains($0) ? contentProjection.items[$0].id : nil }
        let state: [String:Any] = ["handlers":metrics.snapshot,"events":proofEvents,
            "artwork":artwork.diagnostics,"visible":intent.wantsVisible,"occupied":occupied,"displayID":displayID as Any? ?? NSNull(),
            "scope":intent.folder ?? "root","query":intent.query,"page":page,"targetPage":intent.target,"offset":intent.offset,
            "panelFrame":panel.map { NSStringFromRect($0.frame) } ?? "","alignment":alignment.rawValue,"columns":canvas?.pageLayout.geometry.columns ?? 0,"rows":canvas?.pageLayout.geometry.rows ?? 0,"pages":canvas?.pages ?? 1,"capacity":capacity,"visibleIDs":ids,"catalogueCount":catalogue.count,
            "layoutLoaded":loaded,"rootCount":layout.root.count,"folderCount":layout.folders.count,"saveAccepted":sequence,"saveDurable":durable,
            "loadError":loadError as Any? ?? NSNull(),"saveError":saveError as Any? ?? NSNull(),"dragActive":intent.drag != nil]
        let url = directory.appendingPathComponent("shelf-diagnostics.json")
        DispatchQueue.global(qos: .utility).async { if let data = try? JSONSerialization.data(withJSONObject: state,options: [.prettyPrinted,.sortedKeys]) { try? data.write(to: url,options: .atomic) } }
    }
}


/// Opt-in bounded callback trace. File work stays off the presentation thread.
/// Submitted layer state is not a claim about the compositor's displayed frame.
@MainActor private final class ShelfCallbackTrace {
    var enabled: Bool { sink?.accepting == true }
    private let sink: ShelfCallbackTraceSink?
    init(directory: URL) {
        let normalDirectory = FileManager.default.urls(for: .applicationSupportDirectory,in: .userDomainMask)[0]
            .appendingPathComponent("MacTaskbar").resolvingSymlinksInPath().standardizedFileURL.path
        let isNormalDirectory = directory.resolvingSymlinksInPath().standardizedFileURL.path == normalDirectory
        let config = directory.appendingPathComponent("gesture-callback-trace.json")
        if !isNormalDirectory,
           let data = try? Data(contentsOf:config),
           let object = try? JSONSerialization.jsonObject(with:data) as? [String:String],
           let path = object["output"], path.hasPrefix("/"),
           !FileManager.default.fileExists(atPath:path),
           FileManager.default.createFile(atPath:path,contents:nil),
           let handle = try? FileHandle(forWritingTo:URL(fileURLWithPath:path)) {
            sink = ShelfCallbackTraceSink(handle:handle,stop:URL(fileURLWithPath:path).deletingLastPathComponent().appendingPathComponent("STOP"))
        } else { sink = nil }
        record("gestureTraceReady",details:["maximumSeconds":180])
    }
    func record(_ name: String, details: @autoclosure () -> [String:Any]) {
        guard name.hasPrefix("gesture"), let sink, sink.accepting else { return }
        var row = details(); row["event"] = name; row["callbackTime"] = CACurrentMediaTime()
        row["wallTime"] = Date().timeIntervalSince1970; row["pid"] = ProcessInfo.processInfo.processIdentifier
        sink.append(row)
    }
}

/// The lock defines the acceptance/stop boundary. The serial timer drains every
/// row accepted before that boundary before closing, including on idle stop.
private final class ShelfCallbackTraceSink: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private var pending: [[String:Any]] = []
    private var remaining = 10000
    private let deadline = CACurrentMediaTime()+180
    private let queue = DispatchQueue(label:"app.mactaskbar.gesture-callback-trace",qos:.utility)
    private var timer: DispatchSourceTimer?
    private var handle: FileHandle?
    private let stop: URL
    private var bytes = 0
    private let maximumBytes = 16*1024*1024
    var accepting: Bool {
        lock.lock(); defer { lock.unlock() }
        return active && CACurrentMediaTime() < deadline
    }
    init(handle: FileHandle, stop: URL) {
        self.handle = handle; self.stop = stop
        let timer = DispatchSource.makeTimerSource(queue:queue)
        timer.schedule(deadline:.now()+0.05,repeating:0.05)
        timer.setEventHandler { [weak self] in self?.drain() }
        self.timer = timer; timer.resume()
    }
    func append(_ row: [String:Any]) {
        lock.lock(); defer { lock.unlock() }
        guard active, CACurrentMediaTime() < deadline else { return }
        pending.append(row); remaining -= 1
        if remaining == 0 { active = false }
    }
    private func drain() {
        let stopped = FileManager.default.fileExists(atPath:stop.path)
        lock.lock()
        if stopped || CACurrentMediaTime() >= deadline { active = false }
        let rows = pending; pending.removeAll(keepingCapacity:true)
        let closing = !active
        lock.unlock()
        for row in rows {
            guard write(row) else { close(); return }
        }
        if closing {
            _ = write(["event":"gestureTraceStopped","callbackTime":CACurrentMediaTime(),
                       "reason":stopped ? "STOP" : "timeOrEventBudget"])
            close()
        }
    }
    private func write(_ row: [String:Any]) -> Bool {
        guard let handle, var data = try? JSONSerialization.data(withJSONObject:row,options:[.sortedKeys]) else { return false }
        data.append(10)
        guard bytes+data.count <= maximumBytes else { return false }
        do { try handle.write(contentsOf:data); bytes += data.count; return true }
        catch { return false }
    }
    private func close() {
        lock.lock(); active = false; lock.unlock()
        timer?.cancel(); timer = nil
        try? handle?.close(); handle = nil
    }
    deinit { timer?.cancel(); try? handle?.close() }
}
