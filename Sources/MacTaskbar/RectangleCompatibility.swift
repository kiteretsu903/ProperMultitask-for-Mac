import AppKit
import TaskbarCore

@MainActor final class RectangleCompatibility {
    private let worker: RectangleGapWorker?
    private let allowed: Bool
    private var snapshot = RectangleGapSnapshot()
    private var requestedEnabled: Bool?
    private var enabledRequest = 0
    private(set) var error = ""
    private(set) var restarting = false
    var preservedEdit: Bool { snapshot.preservedEdit }
    var changed: (() -> Void)?
    init(directory: URL, allowed: Bool) {
        self.allowed = allowed
        worker = allowed ? RectangleGapWorker(preferences: RectanglePreferences(),
            journal: RectangleJournal(url: directory.appendingPathComponent("rectangle-gap.json"))) : nil
        worker?.changed = { [weak self] snapshot in self?.accept(snapshot) }
    }
    private func accept(_ snapshot: RectangleGapSnapshot) {
        guard self.snapshot != snapshot || error != snapshot.error else { return }
        self.snapshot = snapshot; error = snapshot.error; changed?()
    }
    var enabled: Bool { requestedEnabled ?? (snapshot.state?.enabled == true) }
    var installed: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: RectanglePreferences.domain) != nil }
    var running: NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: RectanglePreferences.domain).first }
    private var processToken: String? {
        guard let app = running else { return nil }
        return "\(app.processIdentifier):\(app.launchDate?.timeIntervalSince1970 ?? 0)"
    }
    var needsRestart: Bool { snapshot.state?.restartToken != nil && running != nil }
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
        enabledRequest += 1
        let request = enabledRequest
        requestedEnabled = enabled; changed?()
        worker.setEnabled(enabled,context: context(controller)) { [weak self] snapshot in
            guard let self else { return }
            self.accept(snapshot)
            if self.enabledRequest == request { self.requestedEnabled = nil; self.changed?() }
        }
    }
    func refresh(_ c: TaskbarController) {
        guard !restarting else { return }
        worker?.refresh(context(c))
    }
    /// Queues before returning, so this captures the opening baseline before subsequent UI edits.
    func flush(_ c: TaskbarController, completion: @escaping (RectangleGapSnapshot) -> Void) {
        guard let worker else { completion(snapshot); return }
        worker.flush(context(c)) { [weak self] snapshot in
            self?.accept(snapshot); completion(snapshot)
        }
    }
    func flush(_ c: TaskbarController) async -> RectangleGapSnapshot {
        guard let worker else { return snapshot }
        let latest = await worker.flushLatest(context: { self.context(c) },revision: { self.enabledRequest })
        accept(latest)
        return latest
    }
    func drain() async { await worker?.drain() }
    func summary(_ c: TaskbarController) -> String {
        if !allowed { return "Unavailable in isolated test sessions." }
        if !error.isEmpty { return error }
        if restarting { return "Restarting Rectangle…" }
        if !snapshot.ready { return "Loading Rectangle settings…" }
        if !installed { return "Install Rectangle to enable compatibility." }
        let restart = needsRestart ? " Restart Rectangle to apply." : ""
        if !enabled { return (preservedEdit ? "Off. Your external gap edit was kept." : "Off. Existing Rectangle settings are preserved.") + restart }
        let scope = snapshot.mainScreenOnly ? "main display only (Rectangle setting)" : "all displays"
        if c.settings.autoHideTaskbar { return "Paused for auto-hide; using the original gap.\(restart)" }
        let gap = snapshot.state?.lastApplied.number ?? 0
        return "\(Int(gap)) pt bottom gap, \(scope).\(restart)"
    }
    /// Only called after the user chooses the explicitly labelled restart action.
    /// Flush again after the sheet response; pending edits must reach disk before Rectangle opens.
    @discardableResult func restart(_ c: TaskbarController) async -> Bool {
        guard !restarting else { return false }
        restarting = true; error = ""; changed?()
        defer { restarting = false; changed?() }
        _ = await flush(c)
        guard error.isEmpty else { return false }
        guard needsRestart, let app = running, let url = app.bundleURL else { return true }
        guard app.terminate() else { error = "Rectangle could not quit. Quit and reopen it manually."; return false }
        for _ in 0..<50 {
            if app.isTerminated { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard app.isTerminated else { error = "Rectangle did not quit. No force quit was used; reopen it manually after quitting."; return false }
        do {
            let config = NSWorkspace.OpenConfiguration(); config.activates = false
            _ = try await NSWorkspace.shared.openApplication(at: url,configuration: config)
            if let worker { accept(await worker.observeProcess(processToken)) }
            return error.isEmpty
        } catch {
            self.error = "Rectangle could not reopen. Open it manually. \(error.localizedDescription)"
            return false
        }
    }
}
