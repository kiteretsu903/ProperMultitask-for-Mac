import AppKit
import TaskbarCore

struct ShelfPresence: Equatable {
    let displayID: CGDirectDisplayID?
    let occupiesTaskbar: Bool
}
enum ShelfDismissal { case outsideInteraction, escape, settings, taskbarRebuild, displayRemoved, spaceChanged, hostShutdown }

@MainActor final class ShelfPortal {
    var onPresenceChange: ((ShelfPresence) -> Void)?
    var onSettings: (() -> Void)?
    private(set) var intent = ShelfIntent()
    private(set) var panel: ShelfPanel?
    private(set) var canvas: ShelfCanvas?
    private var presence = ShelfPresence(displayID: nil,occupiesTaskbar: false)
    private let index: ApplicationIndex
    private let writer: ShelfSnapshotWriter
    private let artwork: ArtworkQueue
    private let metrics: ShelfMetrics
    private let directory: URL
    private var catalogue: [ShelfApplication] = []
    private var apps: [String:ShelfApplication] = [:]
    private var deferredCatalogue: [ShelfApplication]?
    private var layout = ShelfArrangement()
    private var loaded = false
    private var loadError: String?
    private var saveError: String?
    private var launchError: String?
    private var sequence: UInt64 = 0
    private var durable: UInt64 = 0
    private var saveTail: Task<Void,Never>?
    private var discovery: Task<Void,Never>?
    private var queryWork: DispatchWorkItem?
    private var queryRevision: UInt64 = 0
    private var rescanWork: DispatchWorkItem?
    private var refreshTimer: Timer?
    private var diagnosticsTimer: Timer?
    private var tokens: [(NotificationCenter,NSObjectProtocol)] = []
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var keyMonitor: Any?
    private var opener = NSRect.zero
    private var currentStyle = TaskbarStyle()
    private var visibilityTimer: ShelfDisplayPulse?
    private var revealMotion: ShelfReveal.Motion?
    private var pageTimer: ShelfDisplayPulse?
    private var configuration = ShelfConfiguration()
    private var alignment: TaskbarAlignment = .center
    private var pageMotion: ShelfPageMotion?
    private var opacity = 0.0
    private(set) var revealProgress = 0.0
    private var revealFrame = NSRect.zero
    private var revealEnvelope = NSRect.zero
    private var revealHost: ShelfRevealHost?
    func configure(_ value: ShelfConfiguration, alignment: TaskbarAlignment) {
        guard value != configuration || self.alignment != alignment else { return }
        if occupied { dismiss(.settings) }
        configuration = value; self.alignment = alignment; canvas?.configuration = value
    }
    private var gestureToken: UInt64?
    private var gestureX = 0.0, gestureY = 0.0
    private var gestureLocked = false
    private var gestureRejected = false
    private var gestureSamples: [(Double,Double)] = []
    private var acceptsMomentum = false
    private var wheelLast = 0.0, wheelSum = 0.0
    private var wheelUsed = false
    private var dragID: String?
    private var dragSnapshot: ShelfArrangement?
    private var dragOrigin: (String?,Int,String?)?
    private var renameID: String?
    private var projected: [ShelfTileContent] = []
    private var tileArtworkIDs: [[String]] = []
    private var artworkUsers: [String:Set<Int>] = [:]
    private var scanAgain = false
    private var proofEvents: [[String:Any]] = []
    init(directory: URL, proof: Bool = false, catalogueProvider: ApplicationIndex? = nil, storage: ShelfSnapshotWriter? = nil) {
        self.directory = directory; artwork = ArtworkQueue(directory: directory.appendingPathComponent("shelf-icons-v1"))
        index = catalogueProvider ?? ApplicationIndex(directory: directory)
        writer = storage ?? ShelfSnapshotWriter(url: directory.appendingPathComponent("launcher-layout.json"))
        metrics = ShelfMetrics(enabled: proof)
    }
    var occupied: Bool { presence.occupiesTaskbar }
    var artworkDiagnostics: [String:Int] { artwork.diagnostics }
    var displayID: UInt32? { presence.displayID }
    func start() {
        guard intent.lifecycle == .stopped else { return }
        intent.start(); onPresenceChange?(presence)
        let generation = intent.generation
        artwork.delivered = { [weak self] keys in self?.applyPreparedArtwork(keys) }
        discovery = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            if !loaded {
                let saved = await writer.load()
                guard intent.generation == generation, intent.lifecycle == .running else { return }
                layout = saved.layout; loadError = saved.error; loaded = true
            }
            let cached = await index.cached()
            guard intent.generation == generation, intent.lifecycle == .running else { return }
            applyCatalogue(cached)
            let scanned = await index.scan()
            guard intent.generation == generation, intent.lifecycle == .running else { return }
            discovery = nil; applyCatalogue(scanned,applyPreset: true)
            if scanAgain { scanAgain = false; requestScan() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace,NSWorkspace.activeSpaceDidChangeNotification) { [weak self] in self?.dismiss(.spaceChanged) }
        observe(workspace,NSWorkspace.didActivateApplicationNotification) { [weak self] in
            guard let self else { return }
            self.recordEvent("workspaceActivation",details: ["frontPID":NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1,"frontBundle":NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"])
            guard self.occupied, NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            self.dismiss(.outsideInteraction)
        }
        for name in [NSWorkspace.didLaunchApplicationNotification,NSWorkspace.didTerminateApplicationNotification,NSWorkspace.didMountNotification,NSWorkspace.didUnmountNotification] {
            observe(workspace,name) { [weak self] in self?.requestScan() }
        }
        observe(workspace,NSWorkspace.accessibilityDisplayOptionsDidChangeNotification) { [weak self] in
            guard let self else { return }; canvas?.style(currentStyle)
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                visibilityTimer?.invalidate(); visibilityTimer = nil; revealMotion = nil; canvas?.cancelContentMotion()
                if intent.wantsVisible {
                    revealProgress = 1; settleReveal()
                    _ = intent.presented(epoch: intent.presentationEpoch)
                } else { finishClose(epoch: intent.presentationEpoch) }
                pageTimer?.invalidate(); pageTimer = nil; intent.settle(epoch: intent.navigationEpoch); syncNavigation()
            }
        }
    }
    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor () -> Void) {
        tokens.append((center,center.addObserver(forName: name,object: nil,queue: .main) { _ in MainActor.assumeIsolated { action() } }))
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
                self.discovery = nil; self.applyCatalogue(values,applyPreset: true)
                if self.scanAgain { self.scanAgain = false; self.requestScan() }
            }
        }
        rescanWork = work; DispatchQueue.main.asyncAfter(deadline: .now()+0.4,execute: work)
    }
    private func applyCatalogue(_ values: [ShelfApplication], applyPreset: Bool = false) {
        if intent.drag != nil { deferredCatalogue = values; return }
        catalogue = values
        artwork.preload(values)
        apps = Dictionary(values.map { ($0.id,$0) },uniquingKeysWith: { first,_ in first })
        if applyPreset, loaded, loadError == nil, layout.applePresetVersion == nil, !values.isEmpty {
            let preset = ShelfApplePreset.apply(to: layout.browsing(appending: values.map(\.id)),installedIDs: values.map(\.id))
            layout = preset.layout; layout.applePresetVersion = 1; layout.pageBreakBefore = nil
            sequence &+= 1; enqueueSave(layout,sequence: sequence)
            if intent.folder == nil && intent.query.isEmpty {
                intent.rootPage = 0; intent.rootFocus = nil; intent.page = 0; intent.target = 0; intent.offset = 0; intent.focus = nil
            }
        }
        if occupied { project() }
    }
    private func browsing() -> ShelfArrangement { layout.browsing(appending: catalogue.map(\.id)) }
    func toggle(at anchor: NSRect, on display: NSScreen, style: TaskbarStyle) {
        let start = ProcessInfo.processInfo.systemUptime; defer { metrics.record("toggleHandler",since: start) }
        recordEvent("toggle")
        guard intent.lifecycle == .running else { return }
        let id = (display.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        let wasOccupied = occupied, sameDisplay = displayID == id
        if dragID != nil { cancelDrag(restore: true) }
        cancelNavigation(); queryWork?.cancel(); queryRevision &+= 1
        intent.toggle(display: id); opener = anchor; currentStyle = style
        if intent.wantsVisible {
            makePanel()
            if !wasOccupied { canvas?.search.stringValue = ""; launchError = nil }
            publishPresence()
            let destination = Self.frame(anchor: anchor,visible: display.visibleFrame,configuration: configuration,alignment: alignment)
            let prepareLayout = !wasOccupied || !sameDisplay || destination != revealFrame
            revealFrame = destination
            revealHost?.logicalSize = revealFrame.size
            // Prepare one full-size layout before exposing the icon-sized surface.
            if prepareLayout {
                panel?.alphaValue = 0
                panel?.setFrame(revealFrame,display: false)
                revealHost?.present(NSRect(origin: .zero,size: revealFrame.size))
            }
            canvas?.style(style); project()
            canvas?.layoutSubtreeIfNeeded()
            if !wasOccupied || !sameDisplay { revealProgress = 0; revealMotion = nil }
            revealEnvelope = revealFrame.union(ShelfReveal.frame(progress: 0,anchor: opener,destination: revealFrame))
            applyReveal(reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            panel?.orderFrontRegardless(); panel?.makeKey(); canvas?.focusSearch(explicit: false)
            installVisibleSession()
        }
        animateVisibility()
    }
    func updateAnchor(_ anchor: NSRect, on display: UInt32) {
        if occupied && displayID == display { opener = anchor }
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
        return NSRect(x: min(max(safe.minX,x),safe.maxX-width),y: min(max(safe.minY,y),safe.maxY-height),width: width,height: min(height,safe.height))
    }
    private func makePanel() {
        guard panel == nil else { return }
        let p = ShelfPanel(contentRect: NSRect(x: 0,y: 0,width: 760,height: 570),styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        p.title = "App Shelf"; p.identifier = .init("app-shelf")
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false; p.isFloatingPanel = true; p.becomesKeyOnlyIfNeeded = false
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue+2); p.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        p.animationBehavior = .none; p.isMovable = false
        let c = ShelfCanvas(frame: NSRect(origin: .zero,size: p.frame.size)); c.autoresizingMask = [.width,.height]
        c.configuration = configuration
        let host = ShelfRevealHost(canvas: c); host.autoresizingMask = [.width,.height]
        p.contentView = host; p.setAccessibilityLabel("App Shelf"); panel = p; canvas = c; revealHost = host
        c.activate = { [weak self] in self?.activate($0) }
        c.openSettings = { [weak self] in self?.onSettings?() }
        c.activateFocused = { [weak self] in self?.activateFocused() }
        c.queryChanged = { [weak self] in self?.query($0) }
        c.navigate = { [weak self] in self?.navigate($0) }
        c.escape = { [weak self] in self?.escape() }
        c.goBack = { [weak self] in self?.back() }
        c.wheelInput = { [weak self] in self?.wheel($0) }
        c.selectionChanged = { [weak self] id in
            guard let self else { return }; self.intent.focus = id
            if self.intent.folder == nil && self.intent.query.isEmpty { self.intent.rootFocus = id }
        }
        c.armInput = { [weak self] id in
            guard let self else { return }; self.pageTimer?.invalidate(); self.pageTimer = nil
            self.intent.armed = id; self.intent.focus = id
        }
        c.releaseInput = { [weak self] id,inside in
            guard let self, self.intent.armed == id else { return }
            self.intent.armed = nil
            if inside { self.activate(id) } else { self.navigate(self.intent.target) }
        }
        c.beginDrag = { [weak self] in self?.beginDrag($0) }
        c.endDrag = { [weak self] in self?.cancelDrag(restore: true) }
        c.dragBackAction = { [weak self] in self?.dragBack() }
        c.dragValid = { [weak self] id,nonce in self?.dragID == id && self?.intent.drag == nonce }
        c.commitDrop = { [weak self] id,scope,index,target in self?.drop(id,scope: scope,index: index,target: target) == true }
        c.contextMenuForItem = { [weak self] in self?.contextMenu($0) ?? NSMenu() }
        c.renameEvent = { [weak self] event in self?.recordEvent("rename",details: ["phase":event]) }
        c.renameFolder = { [weak self] in
            guard let self, let id = self.intent.folder, let folder = self.browsing().folders[id],
                  self.loaded, self.loadError == nil, self.saveError == nil else { return }
            self.renameID = id; self.canvas?.beginRename(folder.name)
        }
        c.renameCommit = { [weak self] name in guard let self, let id = self.renameID else { return }; self.renameID = nil; self.change(.rename(id,name)) }
        c.retryAction = { [weak self] in self?.retrySave() }
        c.geometryChanged = { [weak self] in self?.reflow() }
    }
    private func publishPresence() {
        let value = ShelfPresence(displayID: intent.display,occupiesTaskbar: intent.occupied)
        guard value != presence else { return }; presence = value; onPresenceChange?(value)
    }
    func dismiss(_ reason: ShelfDismissal) {
        recordEvent("dismiss",details: ["reason":String(describing: reason)])
        guard intent.lifecycle == .running else { return }
        let immediate: Bool
        switch reason { case .outsideInteraction,.escape: immediate = false; default: immediate = true }
        cancelDrag(restore: true); cancelNavigation(); queryWork?.cancel()
        canvas?.cancelRename(); renameID = nil
        queryWork?.cancel(); queryRevision &+= 1
        intent.dismiss(immediate: immediate)
        if immediate { visibilityTimer?.invalidate(); visibilityTimer = nil; panel?.orderOut(nil); opacity = 0; revealProgress = 0; endVisibleSession(); publishPresence() }
        else { animateVisibility() }
    }
    private func animateVisibility() {
        visibilityTimer?.invalidate(); visibilityTimer = nil
        guard let panel else { return }
        let epoch = intent.presentationEpoch, from = revealProgress, to = intent.wantsVisible ? 1.0 : 0.0
        let start = ProcessInfo.processInfo.systemUptime
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        revealEnvelope = revealFrame.union(ShelfReveal.frame(progress: 0,anchor: opener,destination: revealFrame))
        applyReveal(reduced: reduced)
        revealMotion = reduced ? nil : ShelfReveal.Motion(position: from,velocity: revealMotion?.velocity ?? 0,target: to)
        var lastTick = start
        var previousCallback: TimeInterval?
        let timer = ShelfDisplayPulse(window: panel) { [weak self] _ in
            guard let self, self.intent.presentationEpoch == epoch else { return }
            let callbackStart = ProcessInfo.processInfo.systemUptime
            if self.metrics.enabled {
                if let previousCallback { self.metrics.record("visibilityDisplayLinkCallbackGap",since: previousCallback) }
                previousCallback = callbackStart
            }
            defer { self.metrics.record("visibilityFrameWork",since: callbackStart) }
            let finished: Bool
            if reduced {
                let fraction = min(1,(callbackStart-start)/0.06)
                self.revealProgress = from+(to-from)*fraction
                finished = fraction == 1
            } else {
                self.revealMotion?.advance(seconds: callbackStart-lastTick)
                guard let motion = self.revealMotion else { return }
                self.revealProgress = motion.position
                finished = motion.settled
            }
            lastTick = callbackStart
            if finished { self.revealProgress = to; self.revealMotion = nil }
            self.applyReveal(reduced: reduced)
            if finished {
                self.visibilityTimer?.invalidate(); self.visibilityTimer = nil
                if to == 0 { self.finishClose(epoch: epoch) } else {
                    self.settleReveal(); _ = self.intent.presented(epoch: epoch)
                }
            }
        }
        visibilityTimer = timer
    }
    private func applyReveal(reduced: Bool) {
        guard let panel else { return }
        let frame = reduced ? revealFrame : ShelfReveal.frame(progress: revealProgress,anchor: opener,destination: revealFrame)
        let envelope = reduced ? revealFrame : revealEnvelope
        if panel.frame != envelope { panel.setFrame(envelope,display: false) }
        revealHost?.present(NSRect(x: frame.minX-envelope.minX,y: envelope.maxY-frame.maxY,width: frame.width,height: frame.height))
        opacity = reduced ? revealProgress : ShelfReveal.opacity(progress: revealProgress)
        panel.alphaValue = opacity
    }
    private func settleReveal() {
        // Once settled, restore exact native hit testing and the normal window bounds.
        panel?.setFrame(revealFrame,display: false)
        revealHost?.present(NSRect(origin: .zero,size: revealFrame.size))
        opacity = 1; panel?.alphaValue = 1
    }
    private func finishClose(epoch: UInt64) {
        guard intent.presented(epoch: epoch), !intent.wantsVisible else { return }
        panel?.orderOut(nil); opacity = 0; revealProgress = 0; endVisibleSession(); publishPresence()
    }
    private func installVisibleSession() {
        guard localMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown,.rightMouseDown,.otherMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self else { return false }
                if self.handleCoveredOpener(event) { return true }
                if event.window === self.panel || event.window?.parent === self.panel { return false }
                if event.window?.level.rawValue ?? 0 >= NSWindow.Level.popUpMenu.rawValue { return false }
                self.outsideClick(event,source: "local")
                return false
            }; return consumed ? nil : event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in MainActor.assumeIsolated { self?.outsideClick(event,source: "global") } }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.recordEvent("keyDown",details: ["keyCode":Int(event.keyCode),"modifiers":event.modifierFlags.rawValue,"eventWindow":event.windowNumber,"shelfWindow":self?.panel?.windowNumber ?? -1,"composing":self?.canvas?.composing == true])
            guard let self, event.window === self.panel, self.canvas?.composing != true else { return event }
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "f" { self.canvas?.focusSearch(); return nil }
            if event.keyCode == 53 { self.escape(); return nil }
            return event
        }
        let timer = Timer(timeInterval: 60,repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.requestScan() } }
        refreshTimer = timer; timer.tolerance = 10; RunLoop.main.add(timer,forMode: .common)
        if metrics.enabled {
            let timer = Timer(timeInterval: 1,repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.flushDiagnostics() } }
            diagnosticsTimer = timer; RunLoop.main.add(timer,forMode: .common)
        }
    }
    // The temporary animation envelope overlaps the opener. Keep repeated physical
    // clicks on that icon working even while this window covers the taskbar button.
    @discardableResult func handleCoveredOpener(_ event: NSEvent) -> Bool {
        guard occupied, event.type == .leftMouseDown, let panel, event.window === panel,
              opener.contains(panel.convertPoint(toScreen: event.locationInWindow)),
              let screen = NSScreen.screens.first(where: {
                  ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
              }) else { return false }
        toggle(at: opener,on: screen,style: currentStyle)
        return true
    }
    private func outsideClick(_ event: NSEvent, source: String) {
        let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
        recordEvent("outsideMouse",details: ["source":source,"windowNumber":event.windowNumber,"windowTitle":event.window?.title ?? "external","x":point.x,"y":point.y,"overOpener":opener.contains(point),"overShelf":panel?.frame.contains(point) == true])
        guard occupied, !opener.contains(point), panel?.frame.contains(point) != true else { return }
        dismiss(.outsideInteraction)
    }
    private func endVisibleSession() {
        revealMotion = nil
        for monitor in [localMonitor,globalMonitor,keyMonitor].compactMap({ $0 }) { NSEvent.removeMonitor(monitor) }
        localMonitor = nil; globalMonitor = nil; keyMonitor = nil
        refreshTimer?.invalidate(); refreshTimer = nil; diagnosticsTimer?.invalidate(); diagnosticsTimer = nil
        cancelNavigation(); canvas?.clearDrop(); artwork.hide()
        flushDiagnostics()
    }
    private func project() {
        guard let canvas else { return }
        let tree = browsing()
        if let folder = intent.folder, tree.folders[folder] == nil { intent.back() }
        var ids = tree.items(in: intent.folder)
        if !intent.query.isEmpty {
            ids = catalogue.compactMap { app -> (String,Int)? in ShelfSearch.rank(query: intent.query,keys: app.keys).map { (app.id,$0) } }
                .sorted { a,b in a.1 == b.1 ? (apps[a.0]?.name ?? a.0).localizedStandardCompare(apps[b.0]?.name ?? b.0) == .orderedAscending : a.1 < b.1 }.map { $0.0 }
        }
        if intent.focus == nil || !ids.contains(intent.focus!) { intent.focus = ids.first }
        projected = ids.map { id in
            if let folder = tree.folders[id] { return ShelfTileContent(id: id,name: folder.name,detail: "Folder, \(folder.apps.count) applications",folder: true,available: true) }
            let app = apps[id], parent = tree.parent(of: id).flatMap { tree.folders[$0]?.name }
            return ShelfTileContent(id: id,name: app?.name ?? id,detail: app == nil ? "Application unavailable" : parent.map { "In folder \($0)" } ?? "Application",folder: false,available: app != nil)
        }
        tileArtworkIDs = ids.map { tree.folders[$0]?.apps.prefix(4).map { $0 } ?? [$0] }
        artworkUsers.removeAll(keepingCapacity: true)
        for (index,members) in tileArtworkIDs.enumerated() {
            for id in members { artworkUsers[id,default: []].insert(index) }
        }
        let scale = panel?.backingScaleFactor ?? 2
        for index in projected.indices {
            projected[index].artwork = tileArtworkIDs[index].compactMap { id in
                apps[id].flatMap { artwork.image(artwork.key($0,scale: scale)) }
            }
        }
        canvas.project(projected,scope: intent.folder,title: intent.folder.flatMap { tree.folders[$0]?.name } ?? "",searching: !intent.query.isEmpty,selection: intent.focus)
        intent.page = min(intent.page,max(0,canvas.pages-1)); intent.target = min(intent.target,max(0,canvas.pages-1)); intent.offset = min(intent.offset,Double(max(0,canvas.pages-1)))
        syncNavigation(); deliverArtwork(); updateError()
    }
    private func deliverArtwork() {
        guard occupied, let canvas, !projected.isEmpty else { return }
        let started = ProcessInfo.processInfo.systemUptime, scale = panel?.backingScaleFactor ?? 2
        let page = min(canvas.pages-1,max(0,Int(intent.offset.rounded())))
        let order = [page,page+1,page-1].filter { $0 >= 0 && $0 < canvas.pages }
        let indices = order.flatMap { Array(canvas.pageLayout.range(for: $0)) }
        var updates: [Int:[CGImage]] = [:]
        for index in indices { refreshArtwork(at: index,scale: scale,updates: &updates) }
        canvas.applyArtwork(updates)
        let requested = indices.flatMap { tileArtworkIDs[$0].compactMap { apps[$0] } }
        artwork.request(requested,scale: scale)
        metrics.record("preparedImageApplication",since: started)
    }
    private func applyPreparedArtwork(_ keys: Set<ArtworkQueue.Key>) {
        guard occupied, let canvas else { return }
        let started = ProcessInfo.processInfo.systemUptime, scale = panel?.backingScaleFactor ?? 2
        var affected = Set<Int>(), updates: [Int:[CGImage]] = [:]
        for key in keys {
            guard apps[key.id] != nil else { continue }
            affected.formUnion(artworkUsers[key.id] ?? [])
        }
        for index in affected { refreshArtwork(at: index,scale: scale,updates: &updates) }
        canvas.applyArtwork(updates)
        metrics.record("preparedImageApplication",since: started)
    }
    private func refreshArtwork(at index: Int, scale: CGFloat, updates: inout [Int:[CGImage]]) {
        guard projected.indices.contains(index), tileArtworkIDs.indices.contains(index) else { return }
        let images = tileArtworkIDs[index].compactMap { id -> CGImage? in
            guard let app = apps[id] else { return nil }; return artwork.image(artwork.key(app,scale: scale))
        }
        let old = projected[index].artwork
        guard old.count != images.count || !zip(old,images).allSatisfy({ $0 === $1 }) else { return }
        projected[index].artwork = images; updates[index] = images
    }
    private func reflow() {
        guard let canvas else { return }
        cancelNavigation()
        let page = canvas.selected.flatMap { id in projected.firstIndex { $0.id == id }.map { canvas.pageLayout.page(for: $0) } } ?? intent.page
        intent.navigate(to: page,pages: canvas.pages,visual: Double(page)); intent.settle(epoch: intent.navigationEpoch); syncNavigation()
    }
    private func query(_ text: String) {
        queryWork?.cancel(); queryRevision &+= 1
        cancelDrag(restore: true); cancelNavigation(); canvas?.cancelContentMotion()
        let generation = intent.generation, revision = queryRevision
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.intent.generation == generation, self.queryRevision == revision, self.intent.wantsVisible, self.canvas?.composing != true else { return }
            let start = ProcessInfo.processInfo.systemUptime
            self.intent.focus = self.canvas?.selected; self.intent.search(text); self.project()
            self.metrics.record("queryProjectionHandler",since: start)
            if let canvas = self.canvas { NSAccessibility.post(element: canvas.collection,notification: .layoutChanged) }
        }
        queryWork = work; DispatchQueue.main.asyncAfter(deadline: .now()+0.02,execute: work)
    }
    private func cancelNavigation() {
        pageTimer?.invalidate(); pageTimer = nil; gestureToken = nil; acceptsMomentum = false
        pageMotion = nil
        intent.armed = nil; intent.navigate(to: intent.target,pages: canvas?.pages ?? 1,visual: intent.offset)
    }
    private func navigate(_ page: Int) {
        let start = ProcessInfo.processInfo.systemUptime; defer { metrics.record("navigationHandler",since: start) }
        guard intent.wantsVisible, let canvas else { return }
        pageTimer?.invalidate(); pageTimer = nil; gestureToken = nil; acceptsMomentum = false
        intent.focus = canvas.selected; intent.navigate(to: page,pages: canvas.pages,visual: intent.offset)
        animatePage()
    }
    private func animatePage() {
        guard let canvas else { return }
        pageTimer?.invalidate(); pageTimer = nil
        let epoch = intent.navigationEpoch, from = intent.offset, to = Double(intent.target)
        if !projected.isEmpty {
            let current = projected.firstIndex { $0.id == canvas.selected } ?? 0
            if canvas.pageLayout.page(for: current) != intent.target {
                let range = canvas.pageLayout.range(for: intent.target)
                let index = min(range.upperBound-1,range.lowerBound+canvas.pageLayout.slot(for: current)%canvas.capacity)
                canvas.select(projected[index].id)
            }
        }
        canvas.targetPage = intent.target; canvas.updatePages()
        if abs(to-from) < 0.001 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            pageMotion = nil; intent.settle(epoch: epoch); syncNavigation(); deliverArtwork(); return
        }
        pageMotion = ShelfPageMotion(position: from,velocity: pageMotion?.velocity ?? 0,target: to)
        var lastTick = ProcessInfo.processInfo.systemUptime
        var previousCallback: TimeInterval?
        let timer = ShelfDisplayPulse(window: panel!) { [weak self] _ in
            guard let self, self.intent.navigationEpoch == epoch else { return }
            let callbackStart = ProcessInfo.processInfo.systemUptime
            if self.metrics.enabled {
                if let previousCallback { self.metrics.record("pageDisplayLinkCallbackGap",since: previousCallback) }
                previousCallback = callbackStart
            }
            defer { self.metrics.record("pageFrameWork",since: callbackStart) }
            self.pageMotion?.advance(seconds: callbackStart-lastTick); lastTick = callbackStart
            guard let motion = self.pageMotion else { return }
            self.intent.offset = min(Double(canvas.pages-1),max(0,motion.position)); self.canvas?.setOffset(self.intent.offset)
            if motion.settled {
                self.pageTimer?.invalidate(); self.pageTimer = nil; self.pageMotion = nil; self.intent.settle(epoch: epoch)
                self.syncNavigation(); self.deliverArtwork()
                if let canvas = self.canvas { NSAccessibility.post(element: canvas.collection,notification: .valueChanged) }
            }
        }
        pageTimer = timer; deliverArtwork()
    }
    private func syncNavigation() {
        canvas?.targetPage = intent.target; canvas?.settledPage = intent.page; canvas?.setOffset(intent.offset); canvas?.updatePages()
    }
    private func wheel(_ event: NSEvent) {
        let start = ProcessInfo.processInfo.systemUptime; defer { metrics.record("wheelHandler",since: start) }
        guard intent.wantsVisible, let canvas, canvas.composing == false, intent.drag == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if event.phase.isEmpty && event.momentumPhase.isEmpty {
            if now-wheelLast > 0.22 { wheelSum = 0; wheelUsed = false }
            wheelLast = now
            let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
            wheelSum -= Double(delta)
            if !wheelUsed && abs(wheelSum) >= 3 { wheelUsed = true; navigate(intent.target+(wheelSum > 0 ? 1 : -1)) }
            return
        }
        if !event.momentumPhase.isEmpty { return } // One committed gesture owns its settle; late momentum never takes it back.
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) || gestureToken == nil {
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) { return }
            pageTimer?.invalidate(); pageTimer = nil
            pageMotion = nil
            gestureToken = intent.beginGesture(visual: intent.offset)
            gestureX = 0; gestureY = 0; gestureLocked = false; gestureRejected = false; gestureSamples = [(now,intent.offset)]
        }
        guard let token = gestureToken else { return }
        gestureX += abs(Double(event.scrollingDeltaX)); gestureY += abs(Double(event.scrollingDeltaY))
        if !gestureLocked && !gestureRejected && max(gestureX,gestureY) > 4 {
            gestureLocked = gestureX > gestureY*1.2; gestureRejected = !gestureLocked
        }
        if gestureLocked {
            intent.updateGesture(token,offset: intent.offset-Double(event.scrollingDeltaX/canvas.pageLayout.width),pages: canvas.pages)
            canvas.setOffset(intent.offset); gestureSamples.append((now,intent.offset)); gestureSamples.removeAll { now-$0.0 > 0.08 }
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            let first = gestureSamples.first ?? (now,intent.offset)
            let velocity = now-first.0 > 0.005 ? (intent.offset-first.1)/(now-first.0) : 0
            intent.endGesture(token,velocity: gestureLocked ? velocity : 0,cancelled: event.phase.contains(.cancelled) || !gestureLocked,pages: canvas.pages)
            pageMotion = ShelfPageMotion(position: intent.offset,velocity: gestureLocked && !event.phase.contains(.cancelled) ? min(6,max(-6,velocity)) : 0,target: Double(intent.target))
            gestureToken = nil; animatePage()
        }
    }
    private func activateFocused() {
        guard intent.wantsVisible, let canvas, !canvas.composing else { return }
        // Return immediately after a committed edit must not launch a stale, previous result.
        if canvas.search.stringValue != intent.query {
            queryWork?.cancel(); queryRevision &+= 1; cancelNavigation()
            intent.focus = canvas.selected; intent.search(canvas.search.stringValue); project()
        }
        if let id = canvas.selected { activate(id) }
    }
    private func activate(_ id: String) {
        guard intent.wantsVisible, canvas?.search.stringValue == intent.query else { return }
        let tree = browsing()
        if tree.folders[id] != nil {
            pageTimer?.invalidate(); pageTimer = nil
            let drag = intent.drag; intent.focus = id
            if intent.folder == nil, let index = projected.firstIndex(where: { $0.id == id }), let canvas { intent.page = canvas.pageLayout.page(for: index) }
            intent.openFolder(id); intent.drag = drag
            project(); canvas?.animateScopeChange(); canvas?.window?.makeFirstResponder(canvas?.collection); return
        }
        guard let app = apps[id], let token = intent.beginLaunch() else { return }
        let generation = intent.generation
        let configuration = NSWorkspace.OpenConfiguration(); configuration.activates = true
        NSWorkspace.shared.openApplication(at: app.url,configuration: configuration) { [weak self] _,error in
            Task { @MainActor in
                guard let self, self.intent.generation == generation, self.intent.finishLaunch(token) else { return }
                if let error { self.launchError = "Could not open \(app.name): \(error.localizedDescription)"; self.updateError() }
                else { self.dismiss(.outsideInteraction) }
            }
        }
    }
    private func escape() {
        guard canvas?.composing != true else { return }
        if dragID != nil { cancelDrag(restore: true); return }
        if renameID != nil { canvas?.cancelRename(); renameID = nil; return }
        if !intent.query.isEmpty || canvas?.search.stringValue.isEmpty == false {
            queryWork?.cancel(); cancelNavigation(); canvas?.cancelContentMotion()
            canvas?.search.stringValue = ""; intent.search(""); project(); return
        }
        if intent.folder != nil { back(); return }; dismiss(.escape)
    }
    private func back() { cancelNavigation(); intent.focus = canvas?.selected; intent.back(); project(); canvas?.animateScopeChange() }
    private func beginDrag(_ id: String) -> UUID? {
        guard loaded, loadError == nil, saveError == nil, intent.query.isEmpty else { return nil }
        pageTimer?.invalidate(); pageTimer = nil
        canvas?.draggingProjection = true
        let nonce = UUID(); intent.drag = nonce; intent.armed = nil
        dragID = id; dragSnapshot = layout; dragOrigin = (intent.folder,intent.page,intent.focus); return nonce
    }
    private func dragBack() {
        guard let nonce = intent.drag else { return }; cancelNavigation(); intent.back(); intent.drag = nonce; project()
    }
    private func cancelDrag(restore: Bool) {
        guard dragID != nil else { return }
        pageTimer?.invalidate(); pageTimer = nil; gestureToken = nil
        canvas?.draggingProjection = false
        canvas?.clearDrop(); intent.cancelPointer(); dragID = nil; dragSnapshot = nil
        if restore, let origin = dragOrigin { intent.folder = origin.0; intent.page = origin.1; intent.target = origin.1; intent.offset = Double(origin.1); intent.focus = origin.2 }
        dragOrigin = nil
        if let values = deferredCatalogue { deferredCatalogue = nil; applyCatalogue(values) }
        if occupied { project() }
    }
    private func drop(_ id: String, scope: String?, index: Int, target: String?) -> Bool {
        guard intent.drag != nil, dragID == id else { return false }
        let tree = browsing(), action: ShelfArrangement.Change
        if let target, tree.folders[target] != nil { action = .move(id,folder: target,index: tree.folders[target]!.apps.count) }
        else if let target, tree.folders[id] == nil, scope == nil { action = .combine(id,target,folderID: "folder:"+UUID().uuidString,name: "New Folder") }
        else { action = .move(id,folder: scope,index: index) }
        let result = change(action)
        if result { cancelDrag(restore: false) }; return result
    }
    @discardableResult func change(_ action: ShelfArrangement.Change) -> Bool {
        guard loaded, loadError == nil, saveError == nil else { return false }
        do {
            var next = browsing(); guard try next.apply(action) else { return false }
            layout = next; sequence &+= 1
            enqueueSave(next,sequence: sequence); project(); return true
        } catch { launchError = error.localizedDescription; updateError(); return false }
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
                self.saveError = "Arrangement not saved: \(error.localizedDescription)"
                self.recordEvent("saveFailed",details: ["sequence":sequence])
            }
            self.updateError()
        }
        updateError()
    }
    func retrySave() {
        guard saveError != nil else { return }; saveError = nil; enqueueSave(layout,sequence: sequence)
    }
    private func updateError() { canvas?.showError(loadError ?? saveError ?? launchError ?? (sequence > durable ? "Saving arrangement…" : nil),retryable: saveError != nil) }
    private func contextMenu(_ id: String) -> NSMenu {
        let menu = NSMenu(), tree = browsing()
        menu.addItem(shelfAction(tree.folders[id] == nil ? "Open" : "Open Folder") { [weak self] in self?.activate(id) })
        guard loaded, loadError == nil, saveError == nil else { return menu }
        menu.addItem(.separator())
        if let folder = tree.folders[id] {
            menu.addItem(shelfAction("Rename Folder…") { [weak self] in
                guard let self else { return }
                let epoch = self.intent.presentationEpoch
                self.recordEvent("rename",details: ["phase":"requestedAfterMenu"])
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.intent.wantsVisible, self.intent.presentationEpoch == epoch else { return }
                    self.activate(id); self.renameID = id; self.canvas?.beginRename(folder.name)
                }
            })
            menu.addItem(shelfAction("Dissolve Folder") { [weak self] in self?.change(.dissolve(id)) })
        } else {
            if tree.parent(of: id) != nil { menu.addItem(shelfAction("Move to Root") { [weak self] in self?.change(.move(id,folder: nil,index: tree.root.count)) }) }
            let foldersMenu = NSMenu()
            for folder in tree.root.filter({ tree.folders[$0] != nil && $0 != tree.parent(of: id) }) {
                foldersMenu.addItem(shelfAction(tree.folders[folder]!.name) { [weak self] in self?.change(.move(id,folder: folder,index: tree.folders[folder]!.apps.count)) })
            }
            if !foldersMenu.items.isEmpty { let item = NSMenuItem(title: "Move to Folder",action: nil,keyEquivalent: ""); item.submenu = foldersMenu; menu.addItem(item) }
            let create = NSMenu()
            for target in tree.root.filter({ $0 != id && tree.folders[$0] == nil }) {
                create.addItem(shelfAction(apps[target]?.name ?? target) { [weak self] in self?.change(.combine(id,target,folderID: "folder:"+UUID().uuidString,name: "New Folder")) })
            }
            if !create.items.isEmpty { let item = NSMenuItem(title: "Create Folder with App",action: nil,keyEquivalent: ""); item.submenu = create; menu.addItem(item) }
        }
        let parent = tree.parent(of: id), siblings = tree.items(in: parent)
        for after in [false,true] {
            let submenu = NSMenu()
            for (index,target) in siblings.enumerated() where target != id {
                submenu.addItem(shelfAction(tree.folders[target]?.name ?? apps[target]?.name ?? target) { [weak self] in self?.change(.move(id,folder: parent,index: index+(after ? 1 : 0))) })
            }
            if !submenu.items.isEmpty { let item = NSMenuItem(title: after ? "Move After" : "Move Before",action: nil,keyEquivalent: ""); item.submenu = submenu; menu.addItem(item) }
        }
        return menu
    }
    var persistenceState: (loaded: Bool, layout: ShelfArrangement, accepted: UInt64, durable: UInt64, error: String?) {
        (loaded,layout,sequence,durable,saveError)
    }
    func drainSaves() async { await saveTail?.value }
    func stop() async throws {
        guard intent.lifecycle != .stopped else { return }
        dismiss(.hostShutdown); intent.beginStop()
        discovery?.cancel(); discovery = nil; rescanWork?.cancel(); queryWork?.cancel()
        for (center,token) in tokens { center.removeObserver(token) }; tokens.removeAll()
        artwork.stop(); await saveTail?.value
        intent.finishStop()
        if let saveError { throw ShelfDataError.invalid(saveError) }
    }
    func showProof(on display: NSScreen, anchor: NSRect, style: TaskbarStyle) { toggle(at: anchor,on: display,style: style) }
    private func recordEvent(_ name: String, details: [String:Any] = [:]) {
        guard metrics.enabled else { return }
        var value = details; value["event"] = name; value["uptime"] = ProcessInfo.processInfo.systemUptime
        value["keyWindow"] = panel?.isKeyWindow == true; value["hostActive"] = NSApp?.isActive == true
        value["responder"] = panel?.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
        if proofEvents.count >= 128 { proofEvents.removeFirst() }; proofEvents.append(value)
    }
    private func flushDiagnostics() {
        guard metrics.enabled else { return }
        let capacity = canvas?.capacity ?? 1, page = intent.page
        let ids = (canvas?.pageLayout.range(for: page) ?? 0..<0).compactMap { projected.indices.contains($0) ? projected[$0].id : nil }
        let state: [String:Any] = ["measurement":"Synchronous handlers/display-link callback work and actual callback gaps only. Deferred AppKit layout/drawing is not included. No rendered FPS or first-visible claim.", "handlers":metrics.snapshot,"events":proofEvents,
            "artwork":artwork.diagnostics,"visible":intent.wantsVisible,"occupied":occupied,"displayID":displayID as Any? ?? NSNull(),
            "scope":intent.folder ?? "root","query":intent.query,"page":page,"targetPage":intent.target,"offset":intent.offset,
            "panelFrame":panel.map { NSStringFromRect($0.frame) } ?? "","alignment":alignment.rawValue,"columns":canvas?.pageLayout.columns ?? 0,"rows":canvas?.pageLayout.rows ?? 0,"pages":canvas?.pages ?? 1,"capacity":capacity,"visibleIDs":ids,"catalogueCount":catalogue.count,
            "layoutLoaded":loaded,"rootCount":layout.root.count,"folderCount":layout.folders.count,"saveAccepted":sequence,"saveDurable":durable,
            "loadError":loadError as Any? ?? NSNull(),"saveError":saveError as Any? ?? NSNull(),"dragActive":intent.drag != nil]
        let url = directory.appendingPathComponent("shelf-diagnostics.json")
        DispatchQueue.global(qos: .utility).async { if let data = try? JSONSerialization.data(withJSONObject: state,options: [.prettyPrinted,.sortedKeys]) { try? data.write(to: url,options: .atomic) } }
    }
}

private final class ShelfMenuAction: NSObject {
    let body: () -> Void
    init(_ body: @escaping () -> Void) { self.body = body }
    @objc func invoke() { body() }
}
@MainActor private func shelfAction(_ title: String, _ body: @escaping () -> Void) -> NSMenuItem {
    let target = ShelfMenuAction(body)
    let item = NSMenuItem(title: title,action: #selector(ShelfMenuAction.invoke),keyEquivalent: "")
    item.target = target; item.representedObject = target; return item
}
