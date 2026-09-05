import AppKit
import TaskbarCore

@MainActor final class TaskbarController {
    let service = WindowService()
    let snapshots = SnapshotService()
    let settings: Settings
    let journalURL: URL
    let stateDirectory: URL
    let preview = PreviewController()
    let animation = WindowAnimation()
    var displays: [DisplayState] = []
    var windows: [TrackedWindow] = []
    var parked: [WindowIdentity: ParkedWindow] = [:]
    var panels: [UInt32: BarPanel] = [:]
    var activeSpaces: [String: UInt64] = [:]
    var busy = false
    var notice = ""
    var statusItem: NSStatusItem!
    var settingsWindow: SettingsWindow?
    var scanInFlight = false, scanPending = false
    var debounce: DispatchWorkItem?
    var hover: DispatchWorkItem?
    var timer: Timer?
    var missing: [WindowIdentity: Int] = [:]
    var scanCount = 0
    var animationCount = 0
    var e2e: E2ERunner?
    var tokens: [NSObjectProtocol] = []
    var globalMouseMonitor: Any?
    var localMouseMonitor: Any?

    init(stateDirectory: URL, e2e: Bool) {
        self.stateDirectory = stateDirectory
        journalURL = stateDirectory.appendingPathComponent("recovery.json")
        settings = Settings(suite: e2e ? "app.mactaskbar.e2e" : nil)
        if e2e { settings.defaults.removePersistentDomain(forName: "app.mactaskbar.e2e") }
    }
    func start() {
        displays = DisplayState.read()
        if let journal = RecoveryJournal.read(journalURL) { parked = Dictionary(uniqueKeysWithValues: journal.windows.map { ($0.identity,$0) }) }
        startWatchdog()
        service.onEvent = { [weak self] in self?.scheduleRefresh() }
        settings.changed = { [weak self] in
            self?.preview.hide(); self?.render(); self?.writeStatus()
        }
        createStatusItem()
        rebuildPanels()
        let mouseEvents: NSEvent.EventTypeMask = [.mouseMoved,.leftMouseUp,.rightMouseUp]
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseEvents) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMousePassthrough() }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseEvents) { [weak self] event in
            MainActor.assumeIsolated { self?.updateMousePassthrough() }; return event
        }
        timer = Timer.scheduledTimer(withTimeInterval: 6, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        timer?.tolerance = 2
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.didUnhideApplicationNotification] {
            tokens.append(workspace.addObserver(forName: name,object: nil,queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.scheduleRefresh() } })
        }
        tokens.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,object: nil,queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
            guard let self else { return }
            self.preview.hide(); self.displays = DisplayState.read(); self.rebuildPanels()
            Task { await self.restoreWhenIdle(); self.refresh() }
            }
        })
        tokens.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification,object: nil,queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
            guard let self else { return }; Task { await self.restoreWhenIdle(); self.refresh() }
            }
        })
        refresh()
        if !parked.isEmpty { Task { await restoreAll(); refresh() } }
        if !AXIsProcessTrusted() { showSettings() }
    }
    private func startWatchdog() {
        guard let path = Bundle.main.executableURL else { return }
        let p = Process(); p.executableURL = path
        p.arguments = ["--watchdog",String(getpid()),"--state-dir",stateDirectory.path]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { notice = "Crash recovery could not start. Quit will still restore parked windows." }
    }
    func scheduleRefresh() {
        debounce?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.refresh() }
        debounce = item; DispatchQueue.main.asyncAfter(deadline: .now()+0.12,execute: item)
    }
    func refresh() {
        guard AXIsProcessTrusted() else { render(); writeStatus(); return }
        if scanInFlight { scanPending = true; return }
        scanInFlight = true
        service.scan { [weak self] result in
            guard let self else { return }
            self.scanInFlight = false; self.scanCount += 1
            let incoming = Dictionary(uniqueKeysWithValues: result.windows.map { ($0.identity,$0) })
            var next: [TrackedWindow] = []
            for old in self.windows {
                if result.confirmedClosed.contains(old.identity) { self.parked[old.identity] = nil; continue }
                if var new = incoming[old.identity] {
                    if new.spaces.isEmpty { new.spaces = old.spaces }
                    self.missing[old.identity] = nil
                    next.append(new)
                } else if result.runningPIDs.contains(old.identity.pid) {
                    if result.serverWindowIDs?.contains(old.identity.windowID) != false {
                        var retained = old; retained.focused = false
                        next.append(retained); continue
                    }
                    if result.successfulPIDs.contains(old.identity.pid) { self.missing[old.identity,default: 0] += 1 }
                    if self.parked[old.identity] != nil || self.missing[old.identity,default: 0] < 2 { next.append(old) }
                } else { self.parked[old.identity] = nil }
            }
            let seen = Set(next.map(\.identity))
            next += result.windows.filter { !seen.contains($0.identity) }
            self.windows = next
            self.activeSpaces = result.activeSpaces
            if !self.busy {
                // A user's manual move out of the corner takes precedence over the recovery record.
                for window in next {
                    if let p = self.parked[window.identity], !Geometry.approximatelyEqual(window.frame,p.parked),
                       !Geometry.isSafelyParked(window.frame,owner: p.displayID,displays: self.displays.map(\.geometry)) {
                        self.parked[window.identity] = nil
                    }
                }
                self.persistJournal()
            }
            self.snapshots.retain(Set(next.map(\.identity)).union(self.parked.keys))
            self.render(); self.writeStatus()
            if self.scanPending { self.scanPending = false; self.scheduleRefresh() }
        }
    }
    func activeSpace(for display: DisplayState) -> UInt64? {
        activeSpaces[display.uuid] ?? (display.geometry.id == CGMainDisplayID() ? activeSpaces["Main"] : nil)
    }
    func windows(on display: DisplayState) -> [TrackedWindow] {
        windows.filter { window in
            let p = parked[window.identity]
            let owner = p?.displayID ?? Geometry.owner(of: window.frame,displays: displays.map(\.geometry))?.id
            return owner == display.geometry.id && SpaceFilter.includes(windowSpaces: p?.spaces ?? window.spaces,
                activeSpace: activeSpace(for: display), allSpaces: settings.allSpaces)
        }
    }
    func rebuildPanels() {
        panels.values.forEach { $0.orderOut(nil) }; panels.removeAll()
        for display in displays {
            let p = BarPanel(display: display)
            p.gear.clicked = { [weak self] in self?.showSettings() }
            p.rescue.clicked = { [weak self] in Task { await self?.restoreAll(); self?.refresh() } }
            panels[display.geometry.id] = p
        }
        render()
    }
    func render() {
        for display in displays {
            guard let panel = panels[display.geometry.id] else { continue }
            let floating = settings.liquidGlass && settings.floatingCapsules
            panel.configureFrame(display: display,floating: floating)
            let current = windows(on: display)
            let fullscreen = windows.contains { w in
                w.fullScreen && Geometry.owner(of: w.frame,displays: displays.map(\.geometry))?.id == display.geometry.id &&
                !w.appHidden && !w.minimized && SpaceFilter.includes(windowSpaces: w.spaces,activeSpace: activeSpace(for: display),allSpaces: false)
            }
            if fullscreen { panel.orderOut(nil); continue }
            panel.background.configure(dark: settings.dark,opacity: settings.backgroundOpacity,liquidGlass: settings.liquidGlass,floating: floating)
            // Keep controls alive across inventory refreshes so a scan cannot discard
            // the button between mouse-down and mouse-up (or cancel its hover).
            let previous = panel.buttons
            let reusable = Dictionary(uniqueKeysWithValues: previous.compactMap { b -> (String,TaskButton)? in
                let key = b.accessibilityIdentifier(); return key.isEmpty ? nil : (key,b)
            })
            panel.buttons.removeAll()
            let glass = settings.liquidGlass
            let buttonY: CGFloat = floating ? BarMetrics.shadowInset : (glass ? 3 : 0)
            let buttonHeight: CGFloat = floating ? BarMetrics.glassControlHeight : (glass ? 26 : BarMetrics.standardHeight)
            let gap = floating ? BarMetrics.glassSpacing : 3
            panel.gear.frame = NSRect(x: panel.frame.width-(floating ? 40 : 35),y: buttonY,width: buttonHeight,height: buttonHeight)
            panel.rescue.frame = NSRect(x: panel.frame.width-(floating ? 80 : 69),y: buttonY,width: buttonHeight,height: buttonHeight)
            panel.gear.dark = settings.dark; panel.rescue.dark = settings.dark
            panel.rescue.isHidden = parked.isEmpty
            panel.gear.applyStyle(liquidGlass: glass); panel.rescue.applyStyle(liquidGlass: glass)
            let layout = LayoutEngine.layout(current.map { LayoutItem(app: $0.bundleID,windows: [$0.token]) },
                                             available: panel.frame.width-(floating ? (parked.isEmpty ? 56 : 96) : (parked.isEmpty ? 45 : 79)),previousGroups: panel.groups,compactWidth: glass ? 54 : 42,spacing: gap)
            panel.groups = layout.collapsedApps
            var x: CGFloat = floating ? 8 : 5
            for (i,item) in layout.items.enumerated() {
                let members = item.windows.compactMap { token in current.first { $0.token == token } }
                guard let window = members.first else { continue }
                let key = members.count == 1 ? "window-\(window.identity.windowID)" : "group-\(window.bundleID)"
                let b = reusable[key] ?? TaskButton(); b.frame = NSRect(x: x,y: buttonY,width: layout.widths[i],height: buttonHeight)
                b.icon = NSRunningApplication(processIdentifier: window.identity.pid)?.icon
                b.text = window.title.isEmpty ? window.appName : window.title; b.count = members.count
                b.selected = members.contains { $0.focused && parked[$0.identity] == nil }
                b.parked = members.allSatisfy { parked[$0.identity] != nil || $0.minimized || $0.appHidden }
                b.dark = settings.dark; b.setAccessibilityLabel(members.count > 1 ? "\(window.appName), \(members.count) windows" : "\(window.appName): \(b.text)")
                b.setAccessibilityIdentifier(members.count == 1 ? "window-\(window.identity.windowID)" : "group-\(window.bundleID)")
                b.toolTip = members.count > 1 ? "\(members.count) \(window.appName) windows" : b.text
                b.clicked = { [weak self,weak b] in
                    guard let self, let b else { return }
                    if members.count > 1 { self.showPreview(members,button: b,display: display) }
                    else { self.select(window,anchor: self.screenRect(b)) }
                }
                b.enter = { [weak self,weak b] in
                    guard let self, self.settings.previews else { return }; self.hover?.cancel()
                    let work = DispatchWorkItem { [weak self,weak b] in
                        guard let self, let b, b.window != nil else { return }; self.showPreview(members,button: b,display: display)
                    }
                    self.hover = work; DispatchQueue.main.asyncAfter(deadline: .now()+0.3,execute: work)
                }
                b.leave = { [weak self] in self?.hover?.cancel(); self?.schedulePreviewDismiss() }
                b.context = { [weak self] in self?.contextMenu(window) ?? NSMenu() }
                if b.superview == nil { panel.background.controls.addSubview(b) }
                b.needsDisplay = true; panel.buttons.append(b); x += layout.widths[i]+gap
            }
            if !layout.overflow.isEmpty {
                let b = reusable["overflow"] ?? TaskButton(); b.setAccessibilityIdentifier("overflow")
                b.frame = NSRect(x: x,y: buttonY,width: 36,height: buttonHeight)
                b.icon = NSImage(systemSymbolName: "ellipsis",accessibilityDescription: "More windows"); b.dark = settings.dark
                b.setAccessibilityLabel("More windows")
                let ids = Set(layout.overflow.flatMap(\.windows)); let overflowWindows = current.filter { ids.contains($0.token) }
                b.clicked = { [weak self,weak b] in guard let self, let b else { return }; self.showPreview(overflowWindows,button: b,display: display) }
                if b.superview == nil { panel.background.controls.addSubview(b) }; panel.buttons.append(b)
            }
            if current.isEmpty {
                let b = reusable["empty"] ?? TaskButton(); b.setAccessibilityIdentifier("empty")
                b.frame = NSRect(x: 5,y: buttonY,width: min(450,panel.frame.width-45),height: buttonHeight)
                b.icon = NSImage(systemSymbolName: AXIsProcessTrusted() ? "rectangle.3.group" : "hand.raised",accessibilityDescription: nil)
                b.text = AXIsProcessTrusted() ? "No windows on this desktop" : "Allow Accessibility to show your windows"
                b.dark = settings.dark; b.clicked = { [weak self] in self?.showSettings() }
                if b.superview == nil { panel.background.controls.addSubview(b) }; panel.buttons.append(b)
            }
            panel.buttons.forEach { $0.applyStyle(liquidGlass: glass) }
            previous.filter { old in !panel.buttons.contains { $0 === old } }.forEach { $0.removeFromSuperview() }
            panel.orderFrontRegardless()
            if floating { panel.invalidateShadow() }
        }
        updateMousePassthrough()
        settingsWindow?.updateStatus()
    }
    func updateMousePassthrough() {
        // Transparent gaps and shadow margins must not block the desktop underneath.
        // Keep an in-progress press intact until mouse-up.
        guard NSEvent.pressedMouseButtons == 0 else { return }
        let point = NSEvent.mouseLocation
        for panel in panels.values {
            panel.ignoresMouseEvents = settings.liquidGlass && settings.floatingCapsules && !panel.containsControl(at: point)
        }
    }
    func screenRect(_ view: NSView) -> NSRect { view.window?.convertToScreen(view.convert(view.bounds,to: nil)) ?? .zero }
    func anchor(for window: TrackedWindow) -> NSRect {
        for panel in panels.values {
            if let button = panel.buttons.first(where: { $0.accessibilityIdentifier() == "window-\(window.identity.windowID)" || $0.accessibilityIdentifier() == "group-\(window.bundleID)" }) { return screenRect(button) }
        }
        return panels.values.first?.frame ?? NSRect(x: 0,y: 0,width: 32,height: 32)
    }
    func showPreview(_ windows: [TrackedWindow], button: TaskButton, display: DisplayState) {
        preview.show(windows: windows,anchor: screenRect(button),screen: display.screen,snapshots: snapshots,parked: Set(parked.keys),liquidGlass: settings.liquidGlass,dark: settings.dark,
                     choose: { [weak self] w in guard let self else { return }; self.activate(w) },
                     close: { [weak self] w in self?.service.action(w.identity,"close"); self?.scheduleRefresh() })
    }
    func schedulePreviewDismiss() {
        DispatchQueue.main.asyncAfter(deadline: .now()+0.4) { [weak self] in
            guard let self else { return }
            if self.preview.containsMouse || self.panels.values.contains(where: { $0.frame.contains(NSEvent.mouseLocation) }) {
                self.schedulePreviewDismiss()
            } else { self.preview.hide() }
        }
    }
    func select(_ window: TrackedWindow, anchor: NSRect) {
        preview.hide(); guard !busy else { return }
        if parked[window.identity] != nil || window.minimized || window.appHidden || !window.focused { activate(window) }
        else { Task { await park(window,anchor: anchor) } }
    }
    func activate(_ window: TrackedWindow) {
        guard !busy else { return }
        Task {
            if parked[window.identity] != nil { await restore(window.identity,animated: true) }
            else { _ = await action(window.identity,"focus") }
            refresh()
        }
    }
    func action(_ id: WindowIdentity, _ name: String) async -> Bool {
        await withCheckedContinuation { c in service.action(id,name) { c.resume(returning: $0) } }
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
        guard settings.cornerAnimation, !window.fullScreen, snapshots.permitted,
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
        guard persistJournal() else { parked[window.identity] = nil; notice = "Could not save recovery information. Window left in place."; return }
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
            animation.remove(cover); persistJournal()
            notice = rolledBack ? "This window could not be parked safely. Its original position was restored." : "Parking failed and recovery is still needed. Use Restore all parked windows."
            return
        }
        parked[window.identity]?.parked = actual; persistJournal()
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
    func restore(_ id: WindowIdentity, animated: Bool = false) async {
        guard let record = parked[id] else { return }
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
            parked[id] = nil; persistJournal()
            if let i = windows.firstIndex(where: { $0.identity == id }) { windows[i].frame = actual }
            if animated { _ = await action(id,"focus") }
        } else { notice = "A window could not be restored yet. Recovery information has been kept." }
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
    @discardableResult func persistJournal() -> Bool {
        do { try RecoveryJournal(ownerPID: getpid(),windows: Array(parked.values)).write(journalURL); return true }
        catch { return false }
    }
    func writeStatus() {
        let json: [String: Any] = ["accessibility": AXIsProcessTrusted(),"screenRecording": snapshots.permitted,"pid": getpid(),
            "displays": displays.map { ["id":$0.geometry.id,"frame":NSStringFromRect($0.geometry.frame),"scale":$0.geometry.scale,
                "activeSpace":activeSpace(for: $0) ?? 0,"barVisible":panels[$0.geometry.id]?.isVisible ?? false,
                "windowIDs":windows(on: $0).map { $0.identity.windowID }] as [String:Any] },
            "windows": windows.map { ["id":$0.identity.windowID,"pid":$0.identity.pid,"title":$0.title,"frame":NSStringFromRect($0.frame),
                "parked":parked[$0.identity] != nil,"focused":$0.focused,"minimized":$0.minimized,"spaces":$0.spaces] as [String:Any] },
            "parkedCount": parked.count,"scans":scanCount,"animations":animationCount,"notice":notice,"allSpaces":settings.allSpaces,
            "backgroundOpacity":settings.liquidGlass ? NSNull() : NSNumber(value: settings.backgroundOpacity),
            "opacitySource":settings.liquidGlass ? "system" : "app",
            "glassLayout":settings.floatingCapsules ? "floating" : "continuous",
            "backgroundEffect":settings.liquidGlass ? "liquidGlass" : "standardBlur"]
        if let data = try? JSONSerialization.data(withJSONObject: json,options: [.prettyPrinted,.sortedKeys]) {
            try? FileManager.default.createDirectory(at: stateDirectory,withIntermediateDirectories: true)
            try? data.write(to: stateDirectory.appendingPathComponent("status.json"),options: .atomic)
        }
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
    func contextMenu(_ window: TrackedWindow) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(actionItem("Activate") { [weak self] in self?.activate(window) })
        menu.addItem(actionItem(parked[window.identity] != nil ? "Restore window" : "Hide to taskbar") { [weak self] in
            guard let self else { return }; Task {
                if self.parked[window.identity] != nil { await self.restore(window.identity,animated: true) }
                else { await self.park(window,anchor: self.anchor(for: window)) }
            }
        })
        menu.addItem(actionItem("Minimize using macOS") { [weak self] in self?.service.action(window.identity,"minimize") })
        menu.addItem(.separator())
        menu.addItem(actionItem("Close window") { [weak self] in self?.service.action(window.identity,"close") })
        return menu
    }
    func showSettings() {
        if settingsWindow == nil { settingsWindow = SettingsWindow(controller: self) }
        settingsWindow?.show()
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
