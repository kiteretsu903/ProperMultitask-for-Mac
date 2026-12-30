import AppKit
import Combine
import Observation
import Sparkle

@MainActor @Observable final class ReleaseUpdates: NSObject, SPUUpdaterDelegate {
    static let releases = AboutView.repository.appending(path: "releases")
    private static let readVersionKey = "lastReadReleaseVersion"
    let version: String
    private let defaults: UserDefaults
    private(set) var hasUnreadNotes = false
    private(set) var canCheck = false
    private(set) var automaticChecks = false
    @ObservationIgnored private var observations = Set<AnyCancellable>()
    @ObservationIgnored private var menuChanged: (() -> Void)?
    @ObservationIgnored private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil
    )

    init(version: String, defaults: UserDefaults) {
        self.version = version
        self.defaults = defaults
        super.init()
        if let previous = defaults.string(forKey: Self.readVersionKey) {
            hasUnreadNotes = version.compare(previous, options: .numeric) == .orderedDescending
        } else {
            defaults.set(version, forKey: Self.readVersionKey)
        }
    }

    func start(menuChanged: @escaping () -> Void) {
        self.menuChanged = menuChanged
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates).sink { [weak self] enabled in
            self?.canCheck = enabled
            menuChanged()
        }.store(in: &observations)
        updater.publisher(for: \.automaticallyChecksForUpdates).sink { [weak self] enabled in
            self?.automaticChecks = enabled
        }.store(in: &observations)
    }

    func setAutomaticChecks(_ enabled: Bool) {
        controller.updater.automaticallyChecksForUpdates = enabled
    }

    func check() {
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    func openNotes() {
        let url = Self.releases.appending(path: "tag/v\(version)")
        if NSWorkspace.shared.open(url) { markNotesRead() }
    }

    func markNotesRead() {
        guard hasUnreadNotes else { return }
        defaults.set(version, forKey: Self.readVersionKey)
        hasUnreadNotes = false
        menuChanged?()
    }

    // Show the inline notes from our signed feed only.
    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool {
        false
    }
}
