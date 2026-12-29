import AppKit
import Carbon.HIToolbox
import TaskbarCore

@MainActor final class WindowSwitcher {
    private unowned let controller: TaskbarController
    private var input: SwitcherInput?
    private var inputSourceObserver: NSObjectProtocol?
    private var enabled = false
    private(set) var shortcut: KeyCombo = .commandTabSwitcher
    private var needsSurfaceSeed = true
    private(set) var recent: [SwitcherID] = []
    private var session: SwitcherSession?
    private var overlay: SwitcherPanel?
    private var pending: DispatchWorkItem?
    private(set) var failed = false
    var active: Bool { session != nil }

    init(controller: TaskbarController) { self.controller = controller }

    deinit {
        if let inputSourceObserver {
            DistributedNotificationCenter.default().removeObserver(inputSourceObserver)
        }
    }

    private static func actionKeyCodes() -> (close: Int, quit: Int) {
        let close = Int(KeyCombo.keyCode(forLowercaseLetter: "w", fallback: UInt32(kVK_ANSI_W)))
        let quit = Int(KeyCombo.keyCode(forLowercaseLetter: "q", fallback: UInt32(kVK_ANSI_Q)))
        return (close, quit)
    }

    private func startObservingInputSource() {
        guard inputSourceObserver == nil else { return }
        inputSourceObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let input = self.input else { return }
                let actionKeys = Self.actionKeyCodes()
                input.updateActionKeyCodes(close: actionKeys.close, quit: actionKeys.quit)
            }
        }
    }

    private func stopObservingInputSource() {
        if let observer = inputSourceObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            inputSourceObserver = nil
        }
    }

    func configure(enabled: Bool, paused: Bool, shortcut: KeyCombo) {
        let shortcutChanged = !self.shortcut.sameBinding(shortcut)
        self.enabled = enabled
        self.shortcut = shortcut
        if !enabled || paused {
            stopObservingInputSource()
            input?.stop()
            input = nil
            failed = false
            if !enabled {
                recent.removeAll()
                needsSurfaceSeed = true
            }
            if active { dismiss() }
            return
        }
        if let input {
            if shortcutChanged {
                if active { dismiss() }
                input.update(shortcut: shortcut)
            }
            return
        }
        let actionKeys = Self.actionKeyCodes()
        let tap = SwitcherInput(
            shortcut: shortcut,
            closeKeyCode: actionKeys.close,
            quitKeyCode: actionKeys.quit
        ) { [weak self] command in
            self?.handle(command)
        }
        failed = !WindowControlPermission.granted || !tap.start()
        if !failed {
            input = tap
            startObservingInputSource()
        }
    }

    private func remember(_ id: SwitcherID) {
        guard recent.first != id else { return }
        recent.removeAll { $0 == id }
        recent.insert(id,at:0)
    }

    func activated(_ app: NSRunningApplication) {
        guard enabled, app.activationPolicy == .regular else { return }
        if case .window(let id) = recent.first, id.pid == app.processIdentifier { return }
        remember(.application(app))
    }

    func updateInventory(_ windows: [TrackedWindow], frontPID: Int32?, surfaces: [FullscreenSurface]?) {
        guard enabled else { return }
        let ids = Set(windows.map(\.identity))
        recent.removeAll {
            switch $0 {
            case .window(let id): return !ids.contains(id)
            case .application(let app): return app.isTerminated
            }
        }
        // Start with WindowServer stacking order before the first focus changes.
        if (needsSurfaceSeed || recent.isEmpty), let surfaces {
            needsSurfaceSeed = false
            let prior = recent
            recent.removeAll()
            for surface in surfaces.reversed() where surface.ordinary {
                if let id = ids.first(where: { $0.windowID == surface.id && $0.pid == surface.pid }) {
                    remember(.window(id))
                }
            }
            for id in prior.reversed() {
                remember(id)
            }
        }
        if let focused = windows.first(where: { $0.focused && $0.identity.pid == frontPID }) {
            remember(.window(focused.identity))
        }
    }

    private func begin(_ direction: Int) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let workspace = NSWorkspace.shared
        let front = workspace.frontmostApplication
        let settings = controller.settings.shortcutSettings
        var current: SwitcherID?
        // Use optimistic focus only until a newer activation or AX focus arrives.
        if case .focused(let id) = controller.focusFeedback, recent.first == .window(id) {
            current = .window(id)
        } else if let focused = controller.windows.first(where: { $0.focused && $0.identity.pid == front?.processIdentifier }) {
            current = .window(focused.identity)
        } else if let front { current = .application(front) }
        if let current { remember(current) }
        let inventory = Dictionary(grouping:controller.windows,by: { $0.identity.pid })
        let displays = controller.displays
        let geometry = displays.map(\.geometry)
        controller.snapshots.beginPreviewSession()
        let permitted = controller.snapshots.permitted
        var candidates: [SwitcherItem] = []
        for app in workspace.runningApplications where app.activationPolicy == .regular && app.processIdentifier != getpid() {
            if app.isHidden && !settings.switcherHidden { continue }
            let pid = app.processIdentifier
            let bundle = app.bundleIdentifier ?? "pid.\(pid)"
            let name = app.localizedName ?? bundle
            guard let windows = inventory[pid] else {
                candidates.append(.init(id:.application(app),bundle:bundle,appName:name,title:name,
                    size:CGSize(width:1,height:1),statuses:app.isHidden ? [L10n.tr("Hidden")] : [],canPreview:false))
                continue
            }
            for window in windows {
                if window.minimized && !settings.switcherMinimized { continue }
                let owner = Geometry.owner(of:window.frame,displays:geometry)
                let space = displays.first { $0.geometry.id == owner?.id }.flatMap { controller.activeSpace(for:$0) }
                let local = SpaceFilter.includes(windowSpaces:window.spaces,activeSpace:space,allSpaces:false)
                if !local && settings.switcherCurrentDesktop { continue }
                var badges: [String] = []
                if !local && space != nil && !window.spaces.isEmpty { badges.append(L10n.tr("Other desktop")) }
                if window.minimized { badges.append(L10n.tr("Minimized")) }
                if window.appHidden { badges.append(L10n.tr("Hidden")) }
                candidates.append(.init(id:.window(window.identity),bundle:window.bundleID,appName:window.appName,
                    title:window.title.isEmpty ? window.appName : window.title,size:window.frame.size,
                    statuses:badges,
                    canPreview:permitted && controller.snapshots.canPreview(window.identity)))
            }
        }
        let ranks = Dictionary(uniqueKeysWithValues:recent.enumerated().map { ($1,$0) })
        candidates.sort { ranks[$0.id,default:Int.max] < ranks[$1.id,default:Int.max] }
        guard let start = SwitcherSession(recent:candidates,current:current,direction:direction,screen:screen.visibleFrame.size,
                                          previewHeight:controller.settings.switcherPreviewHeight) else { return }
        session = start
        controller.prepareForWindowSwitcher()
        let delay = controller.settings.switcherShowDelay
        let work = DispatchWorkItem { [weak self] in
            guard let self, let session = self.session else { return }
            self.pending = nil
            self.controller.snapshots.endSwitcherPreparation()
            self.overlay = SwitcherPanel(session:session,screen:screen,controller:self.controller)
        }
        if delay == 0 {
            work.perform()
        } else {
            if permitted { controller.snapshots.prioritizeSwitcherFrames(start.openingPreviews) }
            pending = work
            DispatchQueue.main.asyncAfter(deadline:.now()+delay/1000,execute:work)
        }
    }

    func pointer(_ event: NSEvent.EventType?) {
        guard event == .mouseMoved || event == .leftMouseDown,
              let index = overlay?.hit(at:NSEvent.mouseLocation,click:event == .leftMouseDown) else { return }
        session?.selected = index
        if event == .leftMouseDown {
            input?.cancelSelection()
            handle(.commit)
        } else { overlay?.select(index) }
    }

    private func handle(_ command: SwitcherCommand) {
        if command == .disabled {
            configure(enabled: enabled, paused: true, shortcut: shortcut)
            failed = true
            controller.refreshSetupAlerts()
            return
        }
        guard var session else {
            if case .step(let direction) = command { begin(direction) }
            return
        }
        switch command {
        case .cancel: dismiss()
        case .commit, .close, .quit:
            let id = session.items[session.selected].id
            dismiss()
            switch id {
            case .window(let identity):
                guard let window = controller.windows.first(where: { $0.identity == identity }) else { return }
                if command == .commit {
                    remember(id)
                    controller.activate(window)
                } else {
                    Task { await controller.performPreviewAction(command == .close ? .closeWindow : .quitApp,on:window) }
                }
            case .application(let app):
                guard !app.isTerminated else { return }
                if command == .quit { app.terminate() }
                if command == .commit {
                    remember(id)
                    if app.isHidden { app.unhide() }
                    app.activate(options:[])
                }
            }
        default:
            session.navigate(command)
            self.session = session
            // Show the new selection directly, without flashing the first target.
            if let pending {
                pending.perform()
                pending.cancel()
            } else {
                overlay?.select(session.selected)
            }
        }
    }

    private func dismiss() {
        controller.snapshots.endSwitcherPreparation()
        pending?.cancel()
        pending = nil
        overlay?.dismiss()
        overlay = nil
        session = nil
        controller.syncPreviewCacheActivity()
        // Pointer events went to the switcher while it was active.
        if controller.settings.taskbarEnabled && (controller.settings.autoHideTaskbar || !controller.fullscreenHiddenDisplays.isEmpty) {
            controller.updateFullscreenReveal()
        }
    }
}
