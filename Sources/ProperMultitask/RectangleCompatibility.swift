import AppKit
import TaskbarCore

@MainActor final class RectangleCompatibility {
    private static let externalAutoRestartDelayNanoseconds: UInt64 = 800_000_000
    private let worker: RectangleGapWorker?
    private let layoutHelperPreferences = RectanglePreferences()
    private let layoutHelperJournal: RectangleLayoutHelperJournal
    private let layoutHelperQueue = DispatchQueue(label: "app.propermultitask.rectangle-layout-helper", qos: .userInitiated)
    private let allowed: Bool
    private var snapshot = RectangleGapSnapshot()
    private var requestedEnabled: Bool?
    private var enabledRequest = 0
    private(set) var layoutHelperStatus = RectangleLayoutHelperStatus()
    private(set) var layoutHelperLoaded = false
    private var layoutHelperError = ""
    private var requestedLayoutHelperUrl: Bool?
    private var layoutHelperRequest = 0
    private var layoutHelperRestartState: RectangleLayoutHelperRestartState?
    private var layoutHelperDeferredRestart: (token: String, target: Bool)?
    private var layoutHelperRefreshInFlight = false
    private var layoutHelperRefreshPending = false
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
        layoutHelperJournal = RectangleLayoutHelperJournal(url: directory.appendingPathComponent("rectangle-layout-helper.json"))
        worker = allowed ? RectangleGapWorker(preferences: RectanglePreferences(),
            journal: RectangleJournal(url: directory.appendingPathComponent("rectangle-gap.json"))) : nil
        worker?.changed = { [weak self] snapshot in self?.accept(snapshot) }
        if allowed { refreshLayoutHelper() }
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
    var gapNeedsRestart: Bool { snapshot.state?.restartToken != nil && running != nil }
    var layoutHelperUrlEnabled: Bool { requestedLayoutHelperUrl ?? layoutHelperStatus.urlEnabled }
    var layoutHelperNeedsMaster: Bool { layoutHelperLoaded && layoutHelperUrlEnabled && !layoutHelperStatus.masterEnabled }
    var layoutHelperNeedsRestart: Bool {
        guard let state = layoutHelperRestartState else { return false }
        return state.token == processToken && running != nil
    }
    static func supportsLayoutHelper(version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return (2...3).contains(parts.count) && parts.allSatisfy { $0.allSatisfy(\.isNumber) && UInt($0) != nil }
            && version.compare("2.0.7", options: .numeric) != .orderedAscending
    }
    var supportsLayoutHelper: Bool {
        guard let url = running?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: RectanglePreferences.domain),
              let version = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return false }
        return Self.supportsLayoutHelper(version: version)
    }
    var layoutHelperCanToggle: Bool { allowed && installed && !restarting && !settling }
    var layoutHelperErrorMessage: String { layoutHelperError.isEmpty ? processError : layoutHelperError }
    var needsRestart: Bool { gapNeedsRestart || layoutHelperNeedsRestart }
    var externalChange: Bool { snapshot.externalChange }
    var hasPreferenceError: Bool { !snapshot.error.isEmpty }
    var isSettling: Bool { settling || activeDialog != nil || restarting }
    var canEnable: Bool { allowed && snapshot.ready && installed && !restarting }
    private func context(_ c: TaskbarController) -> RectangleGapContext {
        let screens = c.displays.map(\.screen)
        return RectangleGapContext(barHeight: (!c.settings.taskbarEnabled || c.settings.autoHideTaskbar) ? 0 : c.settings.barStyle.metrics.barHeight,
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
        let delayed = c.settings.autoRestartRectangle
        if !delayed && (restarting || settling) {
            pendingExplicitSettlement = true
            return
        }
        let task = Task { @MainActor [weak self, weak c] in
            if delayed {
                do { try await Task.sleep(nanoseconds: Self.externalAutoRestartDelayNanoseconds) } catch { return }
            }
            guard let self, let c, !self.stopped, !self.isSettingsOpen(c) else { return }
            if delayed { self.delayedSettlement = nil }
            if self.restarting || self.settling {
                self.pendingExplicitSettlement = true
                return
            }
            let ok = await self.settle(c, parentWindow: nil)
            if !ok, !self.stopped, !self.error.isEmpty, !self.isSettingsOpen(c) {
                _ = await AppDialogController.run(AppDialog(title: L10n.tr("Rectangle could not be restarted"), message: self.error, actions: [.init(id: 0, title: L10n.tr("OK"))]))
            }
        }
        if delayed { delayedSettlement = task }
    }
    private func observeLayoutHelperProcess() {
        guard let state = layoutHelperRestartState, state.token != processToken else { return }
        layoutHelperRestartState = nil
        layoutHelperDeferredRestart = nil
        let journal = layoutHelperJournal
        layoutHelperQueue.async { try? journal.save(nil) }
        changed?()
    }
    private func applyLayoutHelperResult(
        status: RectangleLayoutHelperStatus?,
        restartState: RectangleLayoutHelperRestartState?,
        error: String
    ) -> Bool {
        var didChange = false
        if let status {
            if layoutHelperStatus != status || !layoutHelperLoaded || !layoutHelperError.isEmpty {
                layoutHelperStatus = status
                layoutHelperLoaded = true
                layoutHelperError = ""
                didChange = true
            }
        } else if layoutHelperError != error {
            layoutHelperError = error
            didChange = true
        }
        if layoutHelperRestartState != restartState {
            layoutHelperRestartState = restartState
            if restartState == nil { layoutHelperDeferredRestart = nil }
            didChange = true
        }
        observeLayoutHelperProcess()
        return didChange
    }
    nonisolated private static func readReconciledLayoutHelper(
        prefs: RectanglePreferences,
        journal: RectangleLayoutHelperJournal,
        liveToken: String?
    ) -> (status: RectangleLayoutHelperStatus?, restartState: RectangleLayoutHelperRestartState?, error: String) {
        do {
            let status = try prefs.readLayoutHelperStatus()
            var restartState = try journal.load()
            if let saved = restartState, saved.token != liveToken || status == saved.baseline {
                restartState = nil
                try journal.save(nil)
            }
            return (status, restartState, "")
        } catch {
            let fallbackRestart = try? journal.load()
            let activeRestart = (fallbackRestart?.token == liveToken) ? fallbackRestart : nil
            return (nil, activeRestart, error.localizedDescription)
        }
    }
    func refreshLayoutHelper() {
        guard allowed, !stopped, !restarting else { return }
        observeLayoutHelperProcess()
        if layoutHelperRefreshInFlight {
            layoutHelperRefreshPending = true
            return
        }
        layoutHelperRefreshInFlight = true
        let request = layoutHelperRequest
        let prefs = layoutHelperPreferences
        let journal = layoutHelperJournal
        let liveToken = processToken
        layoutHelperQueue.async { [weak self] in
            let result = Self.readReconciledLayoutHelper(prefs: prefs, journal: journal, liveToken: liveToken)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.layoutHelperRefreshInFlight = false
                let pending = self.layoutHelperRefreshPending
                self.layoutHelperRefreshPending = false
                if !self.stopped, self.layoutHelperRequest == request {
                    if self.applyLayoutHelperResult(
                        status: result.status,
                        restartState: result.restartState,
                        error: result.error
                    ) {
                        self.changed?()
                    }
                }
                if pending, !self.stopped, !self.restarting {
                    self.refreshLayoutHelper()
                }
            }
        }
    }
    func flushLayoutHelper() async {
        guard allowed, !stopped else { return }
        let prefs = layoutHelperPreferences
        let journal = layoutHelperJournal
        for _ in 0..<4 {
            let request = layoutHelperRequest
            let liveToken = processToken
            let result = await withCheckedContinuation { continuation in
                layoutHelperQueue.async {
                    continuation.resume(returning: Self.readReconciledLayoutHelper(prefs: prefs, journal: journal, liveToken: liveToken))
                }
            }
            guard !stopped else { return }
            guard layoutHelperRequest == request else { continue }
            if applyLayoutHelperResult(status: result.status, restartState: result.restartState, error: result.error) {
                changed?()
            }
            return
        }
    }
    private func drainLayoutHelper() async {
        await withCheckedContinuation { continuation in
            layoutHelperQueue.async {
                continuation.resume()
            }
        }
    }
    func setLayoutHelperUrlEnabled(_ enabled: Bool, enableMaster: Bool, controller: TaskbarController) {
        guard allowed, !stopped, !restarting, !settling, supportsLayoutHelper else { return }
        layoutHelperError = ""
        processError = ""
        layoutHelperDeferredRestart = nil
        layoutHelperRequest += 1
        let request = layoutHelperRequest
        requestedLayoutHelperUrl = enabled
        changed?()
        let prefs = layoutHelperPreferences
        let journal = layoutHelperJournal
        let liveToken = processToken
        layoutHelperQueue.async { [weak self, weak controller] in
            var activeRestart: RectangleLayoutHelperRestartState?
            var confirmedStatus: RectangleLayoutHelperStatus?
            var errorMessage = ""
            do {
                let before = try prefs.readLayoutHelperStatus()
                var existing = try journal.load()
                if existing?.token != liveToken { existing = nil }
                let baseline = existing?.baseline ?? before
                let target = RectangleLayoutHelperStatus(masterEnabled: enableMaster || before.masterEnabled, urlEnabled: enabled)
                if let liveToken, baseline != target {
                    let pending = RectangleLayoutHelperRestartState(token: liveToken, baseline: baseline)
                    try journal.save(pending)
                    activeRestart = pending
                } else {
                    activeRestart = existing
                }
                try prefs.writeLayoutHelperUrl(enabled, enableMaster: enableMaster)
                let after = try prefs.readLayoutHelperStatus()
                confirmedStatus = after
                if after == baseline || liveToken == nil {
                    activeRestart = nil
                    try journal.save(nil)
                }
                if after != target {
                    errorMessage = L10n.tr("Rectangle's Layout Helper setting could not be confirmed. Try again.")
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            Task { @MainActor [weak self, weak controller] in
                guard let self, !self.stopped else { return }
                if self.layoutHelperRequest == request {
                    self.requestedLayoutHelperUrl = nil
                }
                if let confirmedStatus {
                    self.layoutHelperStatus = confirmedStatus
                    self.layoutHelperLoaded = true
                }
                self.layoutHelperError = errorMessage
                self.layoutHelperRestartState = (activeRestart?.token == self.processToken) ? activeRestart : nil
                if self.layoutHelperRestartState == nil { self.layoutHelperDeferredRestart = nil }
                self.changed?()
                if errorMessage.isEmpty,
                   self.layoutHelperRequest == request,
                   self.layoutHelperNeedsRestart,
                   let controller,
                   controller.settings.autoRestartRectangle,
                   !self.restarting,
                   !self.settling {
                    Task { @MainActor [weak self, weak controller] in
                        guard let self, let controller else { return }
                        _ = await self.restart(controller, abortIfSettingsOpen: false)
                    }
                }
            }
        }
    }
    static func restartDialog(forLayoutHelper: Bool = false) -> AppDialog {
        let title = forLayoutHelper ? L10n.tr("Restart Rectangle to apply changes?") : L10n.tr("Restart Rectangle to apply the gap?")
        let message = forLayoutHelper
            ? L10n.tr("Your updated Rectangle settings are saved. Restart Rectangle to apply them.")
            : L10n.tr("Your updated gap is saved. Restart Rectangle to use it for new window arrangements.")
        return AppDialog(
            title: title,
            message: message,
            actions: [
                .init(id: RectangleRestartChoice.alwaysRestart.rawValue, title: L10n.tr("Always Restart")),
                .init(id: RectangleRestartChoice.restartOnce.rawValue, title: L10n.tr("Restart Once")),
                .init(id: RectangleRestartChoice.later.rawValue, title: L10n.tr("Later"), cancel: true),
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
    private func presentRestartDialog(parentWindow: NSWindow?, forLayoutHelper: Bool) async -> RectangleRestartChoice {
        let response = await withCheckedContinuation { continuation in
            let controller = AppDialogController(dialog: Self.restartDialog(forLayoutHelper: forLayoutHelper), parent: parentWindow) { [weak self] result in
                self?.activeDialog = nil
                continuation.resume(returning: result)
            }
            self.activeDialog = controller
            controller.present()
        }
        return Self.choice(for: response)
    }
    private func layoutHelperRestartSettlement(autoRestart: Bool) -> RectangleRestartSettlement {
        guard layoutHelperError.isEmpty, layoutHelperNeedsRestart, let state = layoutHelperRestartState, running != nil else {
            return .none
        }
        if autoRestart { return .restartAutomatically }
        if layoutHelperDeferredRestart?.token == state.token, layoutHelperDeferredRestart?.target == layoutHelperStatus.urlEnabled {
            return .none
        }
        return .prompt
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
            let gapSettlement = latest.restartSettlement(isRunning: running != nil, autoRestart: c.settings.autoRestartRectangle, deferred: deferredRestart)
            let layoutSettlement = layoutHelperRestartSettlement(autoRestart: c.settings.autoRestartRectangle)
            if gapSettlement == .none && layoutSettlement == .none {
                return true
            }
            if gapSettlement == .restartAutomatically || layoutSettlement == .restartAutomatically {
                guard await restart(c, abortIfSettingsOpen: abortIfSettingsOpen) else { return false }
            } else {
                switch await presentRestartDialog(
                    parentWindow: parentWindow,
                    forLayoutHelper: layoutSettlement == .prompt
                ) {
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
                    if gapSettlement == .prompt, let state = latest.state, let restartToken = state.restartToken {
                        let candidate = RectangleGapDeferredRestart(restartToken: restartToken, targetGap: state.lastApplied)
                        deferredRestart = candidate.matches(snapshot.state) ? candidate : nil
                    }
                    if layoutSettlement == .prompt, let state = layoutHelperRestartState {
                        layoutHelperDeferredRestart = (token: state.token, target: layoutHelperStatus.urlEnabled)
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
        if !processError.isEmpty, snapshot.state?.restartToken == nil, layoutHelperRestartState == nil, running != nil {
            processError = ""
            changed?()
        }
        observeLayoutHelperProcess()
        if restarting {
            pendingRefreshAfterRestart = true
            return
        }
        worker?.refresh(context(c))
        if isSettingsOpen(c) || layoutHelperRestartState != nil {
            refreshLayoutHelper()
        }
    }
    func flush(_ c: TaskbarController, completion: @escaping (RectangleGapSnapshot) -> Void) {
        refreshLayoutHelper()
        guard let worker else { completion(snapshot); return }
        worker.flush(context(c), completion: completion)
    }
    func flush(_ c: TaskbarController) async -> RectangleGapSnapshot {
        await flushLayoutHelper()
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
        await drainLayoutHelper()
    }
    func summary(_ c: TaskbarController) -> String {
        if !allowed { return L10n.tr("Unavailable") }
        if !error.isEmpty { return error }
        if restarting { return L10n.tr("Restarting Rectangle…") }
        if !snapshot.ready { return L10n.tr("Loading Rectangle settings…") }
        if !installed { return L10n.tr("Rectangle is not installed.") }
        if !enabled {
            return gapNeedsRestart ? L10n.tr("Off. Restart Rectangle to apply.") : L10n.tr("Off")
        }
        if !c.settings.taskbarEnabled {
            return gapNeedsRestart
                ? L10n.tr("0 pt bottom gap while Taskbar is off. Restart Rectangle to apply.")
                : L10n.tr("0 pt bottom gap while Taskbar is off.")
        }
        if c.settings.autoHideTaskbar {
            return gapNeedsRestart
                ? L10n.tr("0 pt bottom gap during auto-hide. Restart Rectangle to apply.")
                : L10n.tr("0 pt bottom gap during auto-hide.")
        }
        let scope = snapshot.mainScreenOnly ? L10n.tr("main display only") : L10n.tr("all displays")
        let gap = snapshot.state?.lastApplied.number ?? 0
        let gapText = gap.formatted(.number.precision(.fractionLength(0)))
        if gapNeedsRestart {
            return L10n.fmt("%1$@ pt bottom gap, %2$@. Restart Rectangle to apply.", gapText, scope)
        }
        return L10n.fmt("%1$@ pt bottom gap, %2$@.", gapText, scope)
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
        let gapPending = latest.state?.restartToken != nil
        let layoutPending = layoutHelperNeedsRestart
        if (!layoutPending && !error.isEmpty) || (layoutPending && (!layoutHelperError.isEmpty || !processError.isEmpty)) {
            finishRestart(c, succeeded: false)
            return false
        }
        if abortIfSettingsOpen && isSettingsOpen(c) {
            finishRestart(c, succeeded: true)
            return true
        }
        pendingRefreshAfterRestart = false
        pendingExplicitSettlement = false
        guard gapPending || layoutPending, let app = running else {
            deferredRestart = nil
            layoutHelperRestartState = nil
            layoutHelperDeferredRestart = nil
            let journal = layoutHelperJournal
            layoutHelperQueue.async { try? journal.save(nil) }
            finishRestart(c, succeeded: true)
            return true
        }
        guard let url = app.bundleURL,
              let bundle = Bundle(url: url),
              let executableURL = bundle.executableURL,
              FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            processError = L10n.tr("Rectangle could not be reopened because its app bundle is missing. Restart it manually.")
            finishRestart(c, succeeded: false)
            return false
        }
        cancelDelayedSettlement()
        deferredRestart = nil
        layoutHelperDeferredRestart = nil
        guard app.terminate() else {
            processError = L10n.tr("Could not quit Rectangle. Reopen it manually.")
            finishRestart(c, succeeded: false)
            return false
        }
        for _ in 0..<50 {
            if app.isTerminated { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard app.isTerminated else {
            processError = L10n.tr("Rectangle did not quit. Quit and reopen it manually.")
            finishRestart(c, succeeded: false)
            return false
        }
        do {
            let config = NSWorkspace.OpenConfiguration(); config.activates = false
            let opened = try await NSWorkspace.shared.openApplication(at: url,configuration: config)
            layoutHelperRestartState = nil
            layoutHelperDeferredRestart = nil
            let journal = layoutHelperJournal
            layoutHelperQueue.async { try? journal.save(nil) }
            if let worker { accept(await worker.observeProcess(token(for: opened))) }
            await flushLayoutHelper()
            let ok = processError.isEmpty && (!gapPending || snapshot.error.isEmpty) && (!layoutPending || layoutHelperError.isEmpty)
            finishRestart(c, succeeded: ok)
            return ok
        } catch {
            processError = L10n.fmt("Could not reopen Rectangle: %@", error.localizedDescription)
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
