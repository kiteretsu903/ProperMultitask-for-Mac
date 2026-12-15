import AppKit
import TaskbarCore

@MainActor final class RectangleCompatibility {
    private static let externalAutoRestartDelayNanoseconds: UInt64 = 800_000_000
    private let worker: RectangleGapWorker?
    private let allowed: Bool
    private var snapshot = RectangleGapSnapshot()
    private var requestedEnabled: Bool?
    private var enabledRequest = 0
    private var settling = false
    private var stopped = false
    private var pendingRefreshAfterRestart = false
    private var pendingExplicitSettlement = false
    private var restartTask: Task<Bool, Never>?
    private var activeDialog: AppDialogController?
    private var delayedSettlement: Task<Void, Never>?
    private(set) var deferredRestart: RectangleGapDeferredRestart?
    private var processError = ""
    var error: String { snapshot.error.isEmpty ? processError : snapshot.error }
    private(set) var restarting = false
    var changed: (() -> Void)?
    init(directory: URL, allowed: Bool) {
        self.allowed = allowed
        worker = allowed ? RectangleGapWorker(preferences: RectanglePreferences(),
            journal: RectangleJournal(url: directory.appendingPathComponent("rectangle-gap.json"))) : nil
        worker?.changed = { [weak self] snapshot in self?.accept(snapshot) }
    }
    private func accept(_ snapshot: RectangleGapSnapshot) {
        if let deferred = deferredRestart, !deferred.matches(snapshot.state) {
            deferredRestart = nil
        }
        let clearedProcessError = !processError.isEmpty && snapshot.state?.restartToken == nil && running != nil
        if clearedProcessError { processError = "" }
        guard self.snapshot != snapshot || clearedProcessError else { return }
        self.snapshot = snapshot; changed?()
    }
    var enabled: Bool { requestedEnabled ?? (snapshot.state?.enabled == true) }
    var installed: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: RectanglePreferences.domain) != nil }
    var running: NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: RectanglePreferences.domain).first }
    private func token(for app: NSRunningApplication) -> String {
        "\(app.processIdentifier):\(app.launchDate?.timeIntervalSince1970 ?? 0)"
    }
    private var processToken: String? { running.map(token(for:)) }
    var needsRestart: Bool { snapshot.state?.restartToken != nil && running != nil }
    var externalChange: Bool { snapshot.externalChange }
    var hasPreferenceError: Bool { !snapshot.error.isEmpty }
    var isSettling: Bool { settling || activeDialog != nil || restarting }
    var shouldAutoExpand: Bool { enabled || needsRestart || !error.isEmpty }
    var canEnable: Bool { allowed && snapshot.ready && installed && !restarting }
    private func context(_ c: TaskbarController) -> RectangleGapContext {
        let screens = c.displays.map(\.screen)
        return RectangleGapContext(barHeight: c.settings.autoHideTaskbar ? nil : c.settings.style.metrics.barHeight,
            bottomInsets: screens.map { max(0,$0.visibleFrame.minY - $0.frame.minY) },
            mainScreenBottomInsets: screens.filter { $0 == NSScreen.screens.first }.map { max(0,$0.visibleFrame.minY - $0.frame.minY) },
            processToken: processToken)
    }
    func setEnabled(_ enabled: Bool, controller: TaskbarController) {
        guard let worker, !restarting, !enabled || installed else { return }
        processError = ""
        enabledRequest += 1
        let request = enabledRequest
        requestedEnabled = enabled; changed?()
        worker.setEnabled(enabled,context: context(controller)) { [weak self] _ in
            guard let self else { return }
            if self.enabledRequest == request { self.requestedEnabled = nil; self.changed?() }
        }
    }
    func reapply(_ controller: TaskbarController) {
        guard let worker, !restarting, installed else { return }
        deferredRestart = nil
        processError = ""
        enabledRequest += 1
        let request = enabledRequest
        requestedEnabled = true; changed?()
        worker.reapply(context(controller)) { [weak self] _ in
            guard let self else { return }
            if self.enabledRequest == request { self.requestedEnabled = nil; self.changed?() }
        }
    }
    private func isSettingsOpen(_ c: TaskbarController) -> Bool {
        guard let window = c.settingsWindow?.window else { return false }
        return window.isVisible || window.isMiniaturized
    }
    func handleExplicitHeightChange(_ c: TaskbarController) {
        guard allowed, !stopped else { return }
        if isSettingsOpen(c) {
            if restarting || settling {
                pendingExplicitSettlement = true
            }
            refresh(c)
        } else {
            refresh(c)
            scheduleExternalSettlement(c)
        }
    }
    func cancelDelayedSettlement() {
        delayedSettlement?.cancel()
        delayedSettlement = nil
    }
    func focusActiveDialog() {
        activeDialog?.window.makeKeyAndOrderFront(nil)
    }
    func scheduleExternalSettlement(_ c: TaskbarController) {
        guard allowed, !stopped else { return }
        cancelDelayedSettlement()
        if c.settings.autoRestartRectangle {
            delayedSettlement = Task { @MainActor [weak self, weak c] in
                do { try await Task.sleep(nanoseconds: Self.externalAutoRestartDelayNanoseconds) } catch { return }
                guard let self, let c, !self.stopped, !self.isSettingsOpen(c) else { return }
                self.delayedSettlement = nil
                if self.restarting || self.settling {
                    self.pendingExplicitSettlement = true
                    return
                }
                let ok = await self.settle(c, parentWindow: nil)
                if !ok, !self.stopped, !self.error.isEmpty, !self.isSettingsOpen(c) {
                    _ = await AppDialogController.run(AppDialog(title: "Rectangle could not be restarted", message: self.error, actions: [.init(id: 0, title: "OK")]))
                }
            }
        } else {
            if restarting || settling {
                pendingExplicitSettlement = true
                return
            }
            Task { @MainActor [weak self, weak c] in
                guard let self, let c, !self.stopped, !self.isSettingsOpen(c) else { return }
                if self.restarting || self.settling {
                    self.pendingExplicitSettlement = true
                    return
                }
                let ok = await self.settle(c, parentWindow: nil)
                if !ok, !self.stopped, !self.error.isEmpty, !self.isSettingsOpen(c) {
                    _ = await AppDialogController.run(AppDialog(title: "Rectangle could not be restarted", message: self.error, actions: [.init(id: 0, title: "OK")]))
                }
            }
        }
    }
    static func restartDialog() -> AppDialog {
        AppDialog(
            title: "Restart Rectangle to apply the gap?",
            message: "Your updated gap is saved. Restart Rectangle to use it for new window arrangements.",
            actions: [
                .init(id: RectangleRestartChoice.alwaysRestart.rawValue, title: "Always Restart"),
                .init(id: RectangleRestartChoice.restartOnce.rawValue, title: "Restart Once"),
                .init(id: RectangleRestartChoice.later.rawValue, title: "Later", cancel: true),
            ]
        )
    }
    static func choice(for response: AppDialogResponse) -> RectangleRestartChoice {
        switch response {
        case .action(let id):
            return RectangleRestartChoice(rawValue: id) ?? .later
        case .cancel:
            return .later
        }
    }
    private func presentRestartDialog(parentWindow: NSWindow?) async -> RectangleRestartChoice {
        let response = await withCheckedContinuation { continuation in
            let controller = AppDialogController(dialog: Self.restartDialog(), parent: parentWindow) { [weak self] result in
                self?.activeDialog = nil
                continuation.resume(returning: result)
            }
            self.activeDialog = controller
            controller.present()
        }
        return Self.choice(for: response)
    }
    @discardableResult
    func settle(_ c: TaskbarController, parentWindow: NSWindow?) async -> Bool {
        guard allowed, !stopped else { return true }
        cancelDelayedSettlement()
        if let activeDialog {
            activeDialog.window.makeKeyAndOrderFront(nil)
            return false
        }
        if settling || restarting {
            if parentWindow == nil { pendingExplicitSettlement = true }
            return false
        }
        settling = true
        defer {
            let flushRefresh = pendingRefreshAfterRestart
            pendingRefreshAfterRestart = false
            pendingExplicitSettlement = false
            settling = false
            changed?()
            if flushRefresh, !stopped { refresh(c) }
        }
        for _ in 0..<4 {
            guard !stopped else { return true }
            let latest = await flush(c)
            guard !stopped else { return true }
            if parentWindow == nil, isSettingsOpen(c) { return true }
            let abortIfSettingsOpen = (parentWindow == nil)
            switch latest.restartSettlement(isRunning: running != nil, autoRestart: c.settings.autoRestartRectangle, deferred: deferredRestart) {
            case .none:
                return true
            case .restartAutomatically:
                guard await restart(c, abortIfSettingsOpen: abortIfSettingsOpen) else { return false }
            case .prompt:
                switch await presentRestartDialog(parentWindow: parentWindow) {
                case .alwaysRestart:
                    guard !stopped else { return true }
                    c.settings.autoRestartRectangle = true
                    guard await restart(c, abortIfSettingsOpen: abortIfSettingsOpen) else { return false }
                case .restartOnce:
                    guard !stopped else { return true }
                    guard await restart(c, abortIfSettingsOpen: abortIfSettingsOpen) else { return false }
                case .later:
                    pendingRefreshAfterRestart = false
                    pendingExplicitSettlement = false
                    if let state = latest.state, let restartToken = state.restartToken {
                        let candidate = RectangleGapDeferredRestart(restartToken: restartToken, targetGap: state.lastApplied)
                        deferredRestart = candidate.matches(snapshot.state) ? candidate : nil
                    }
                    return true
                }
            }
            let needsFollowup = pendingExplicitSettlement
            let needsPassiveRefresh = !needsFollowup && pendingRefreshAfterRestart
            pendingRefreshAfterRestart = false
            pendingExplicitSettlement = false
            if needsPassiveRefresh { refresh(c) }
            guard needsFollowup else { return true }
            if parentWindow == nil, c.settings.autoRestartRectangle, !stopped, !isSettingsOpen(c) {
                refresh(c)
                scheduleExternalSettlement(c)
                return true
            }
        }
        pendingRefreshAfterRestart = true
        return false
    }
    func refresh(_ c: TaskbarController) {
        guard !stopped else { return }
        if !processError.isEmpty, snapshot.state?.restartToken == nil, running != nil {
            processError = ""
            changed?()
        }
        if restarting {
            pendingRefreshAfterRestart = true
            return
        }
        worker?.refresh(context(c))
    }
    func flush(_ c: TaskbarController, completion: @escaping (RectangleGapSnapshot) -> Void) {
        guard let worker else { completion(snapshot); return }
        worker.flush(context(c), completion: completion)
    }
    func flush(_ c: TaskbarController) async -> RectangleGapSnapshot {
        guard let worker else { return snapshot }
        let latest = await worker.flushLatest(context: { self.context(c) },revision: { self.enabledRequest })
        accept(latest)
        return latest
    }
    func stopAndDrain(_ c: TaskbarController) async {
        stopped = true
        cancelDelayedSettlement()
        activeDialog?.cancel()
        if let existing = restartTask {
            _ = await existing.value
        }
        pendingRefreshAfterRestart = false
        pendingExplicitSettlement = false
        _ = await flush(c)
        await worker?.drain()
    }
    func summary(_ c: TaskbarController) -> String {
        if !allowed { return "Unavailable" }
        if !error.isEmpty { return error }
        if restarting { return "Restarting Rectangle…" }
        if !snapshot.ready { return "Loading Rectangle settings…" }
        if !installed { return "Rectangle is not installed." }
        let restart = needsRestart ? " Restart Rectangle to apply." : ""
        if !enabled { return "Off" + restart }
        let scope = snapshot.mainScreenOnly ? "main display only" : "all displays"
        if c.settings.autoHideTaskbar { return "Paused during auto-hide.\(restart)" }
        let gap = snapshot.state?.lastApplied.number ?? 0
        let gapText = gap.formatted(.number.precision(.fractionLength(0)))
        return "\(gapText) pt bottom gap, \(scope).\(restart)"
    }
    @discardableResult func restart(_ c: TaskbarController, abortIfSettingsOpen: Bool) async -> Bool {
        if let existing = restartTask {
            return await existing.value
        }
        guard !stopped else { return false }
        let task = Task { @MainActor [weak self, weak c] () -> Bool in
            guard let self, let c else { return false }
            return await self.performRestart(c, abortIfSettingsOpen: abortIfSettingsOpen)
        }
        restartTask = task
        let result = await task.value
        restartTask = nil
        return result
    }
    private func performRestart(_ c: TaskbarController, abortIfSettingsOpen: Bool) async -> Bool {
        restarting = true; processError = ""; changed?()
        let latest = await flush(c)
        guard error.isEmpty else {
            finishRestart(c, succeeded: false)
            return false
        }
        if abortIfSettingsOpen && isSettingsOpen(c) {
            finishRestart(c, succeeded: true)
            return true
        }
        pendingRefreshAfterRestart = false
        pendingExplicitSettlement = false
        guard latest.state?.restartToken != nil, let app = running else {
            deferredRestart = nil
            finishRestart(c, succeeded: true)
            return true
        }
        guard let url = app.bundleURL,
              let bundle = Bundle(url: url),
              let executableURL = bundle.executableURL,
              FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            processError = "Rectangle could not be reopened because its app bundle is missing. Restart it manually."
            finishRestart(c, succeeded: false)
            return false
        }
        cancelDelayedSettlement()
        deferredRestart = nil
        guard app.terminate() else {
            processError = "Could not quit Rectangle. Reopen it manually."
            finishRestart(c, succeeded: false)
            return false
        }
        for _ in 0..<50 {
            if app.isTerminated { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard app.isTerminated else {
            processError = "Rectangle did not quit. Quit and reopen it manually."
            finishRestart(c, succeeded: false)
            return false
        }
        do {
            let config = NSWorkspace.OpenConfiguration(); config.activates = false
            let opened = try await NSWorkspace.shared.openApplication(at: url,configuration: config)
            if let worker { accept(await worker.observeProcess(token(for: opened))) }
            let ok = error.isEmpty
            finishRestart(c, succeeded: ok)
            return ok
        } catch {
            processError = "Could not reopen Rectangle: \(error.localizedDescription)"
            finishRestart(c, succeeded: false)
            return false
        }
    }
    private func finishRestart(_ c: TaskbarController, succeeded: Bool) {
        restarting = false
        changed?()
        guard !stopped, !settling else { return }
        let needsRefresh = pendingRefreshAfterRestart
        let needsExplicitSettle = pendingExplicitSettlement
        pendingRefreshAfterRestart = false
        pendingExplicitSettlement = false
        if succeeded, needsExplicitSettle, !isSettingsOpen(c) {
            scheduleExternalSettlement(c)
        } else if needsRefresh {
            refresh(c)
        }
    }
}
