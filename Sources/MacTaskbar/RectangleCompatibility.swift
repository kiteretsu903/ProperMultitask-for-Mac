import AppKit
import TaskbarCore

@MainActor final class RectangleCompatibility {
    private var coordinator: RectangleGapCoordinator?
    private let allowed: Bool
    private(set) var error = ""
    private(set) var restarting = false
    private(set) var preservedEdit = false
    var changed: (() -> Void)?
    private let preferences = RectanglePreferences()
    init(directory: URL, allowed: Bool) {
        self.allowed = allowed
        guard allowed else { return }
        do { coordinator = try RectangleGapCoordinator(preferences: preferences,journal: RectangleJournal(url: directory.appendingPathComponent("rectangle-gap.json"))) }
        catch { self.error = "Rectangle backup could not be read. \(error.localizedDescription)" }
    }
    var enabled: Bool { coordinator?.state?.enabled == true }
    var installed: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: RectanglePreferences.domain) != nil }
    var running: NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: RectanglePreferences.domain).first }
    private var processToken: String? {
        guard let app = running else { return nil }
        return "\(app.processIdentifier):\(app.launchDate?.timeIntervalSince1970 ?? 0)"
    }
    var needsRestart: Bool { coordinator?.state?.restartToken != nil && running != nil }
    var currentGap: RectangleGapValue? { allowed ? try? preferences.read() : nil }
    var canEnable: Bool { allowed && coordinator != nil && installed && !restarting }
    private func requiredGap(_ c: TaskbarController) -> Double? {
        guard !c.settings.autoHideTaskbar else { return nil }
        let screens = c.displays.map(\.screen).filter { !preferences.mainScreenOnly || $0 == NSScreen.screens.first }
        return RectangleGapCoordinator.requiredGap(barHeight: c.settings.style.metrics.barHeight,
            bottomInsets: screens.map { max(0,$0.visibleFrame.minY - $0.frame.minY) })
    }
    func setEnabled(_ enabled: Bool, controller: TaskbarController) {
        guard allowed, let coordinator, !restarting else { return }
        do {
            if enabled {
                guard installed else { return }
                try coordinator.enable(requiredGap: requiredGap(controller),processToken: processToken)
                preservedEdit = false
            } else { preservedEdit = try coordinator.disable(processToken: processToken) }
            error = ""
        } catch { self.error = error.localizedDescription }
        changed?()
    }
    func refresh(_ c: TaskbarController) {
        guard allowed, let coordinator, !restarting else { return }
        do {
            try coordinator.reconcile(requiredGap: requiredGap(c),processToken: processToken)
            error = ""
        } catch { self.error = error.localizedDescription }
    }
    func summary(_ c: TaskbarController) -> String {
        if !allowed { return "Unavailable in isolated test sessions." }
        if !error.isEmpty { return error }
        if restarting { return "Restarting Rectangle…" }
        if !installed { return "Install Rectangle to enable compatibility." }
        let restart = needsRestart ? " Restart Rectangle to apply." : ""
        if !enabled { return (preservedEdit ? "Off. Your external gap edit was kept." : "Off. Existing Rectangle settings are preserved.") + restart }
        let scope = preferences.mainScreenOnly ? "main display only (Rectangle setting)" : "all displays"
        if c.settings.autoHideTaskbar { return "Paused for auto-hide; using the original gap.\(restart)" }
        let gap = coordinator?.state?.lastApplied.number ?? 0
        return "\(Int(gap)) pt bottom gap, \(scope).\(restart)"
    }
    /// Only called after the user chooses the explicitly labelled restart action.
    func restart() {
        guard !restarting, let app = running, let url = app.bundleURL else { return }
        restarting = true; error = ""; changed?()
        Task {
            defer { restarting = false; changed?() }
            guard app.terminate() else { error = "Rectangle could not quit. Quit and reopen it manually."; return }
            for _ in 0..<50 {
                if app.isTerminated { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard app.isTerminated else { error = "Rectangle did not quit. No force quit was used; reopen it manually after quitting."; return }
            do {
                let config = NSWorkspace.OpenConfiguration(); config.activates = false
                _ = try await NSWorkspace.shared.openApplication(at: url,configuration: config)
                try coordinator?.observeProcess(processToken)
            } catch { self.error = "Rectangle could not reopen. Open it manually. \(error.localizedDescription)" }
        }
    }
}
