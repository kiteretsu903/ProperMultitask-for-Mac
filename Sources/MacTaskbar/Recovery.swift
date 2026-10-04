import AppKit
import Darwin
import TaskbarCore

/// The application and standalone recovery share ownership of the entire state
/// directory. Keep this alive across recovery's read, window moves and write.
final class TaskbarInstanceLock {
    private let descriptor: Int32
    init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory,withIntermediateDirectories: true)
        let fd = Darwin.open(directory.appendingPathComponent("instance.lock").path,O_CREAT | O_RDWR | O_CLOEXEC,0o600)
        guard fd >= 0 else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno)) }
        guard flock(fd,LOCK_EX | LOCK_NB) == 0 else {
            let error = NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
            Darwin.close(fd); throw error
        }
        descriptor = fd
    }
    deinit { Darwin.close(descriptor) }
}

struct RecoveryJournal: Codable, Equatable {
    var version = 1
    var ownerPID: Int32
    var windows: [ParkedWindow]
    static func read(_ url: URL) -> RecoveryJournal? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    func write(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(self)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

enum Recovery {
    static func run(journalURL: URL, expectedOwner: Int32? = nil) -> Bool {
        guard let ownership = try? TaskbarInstanceLock(directory: journalURL.deletingLastPathComponent()) else { return false }
        return withExtendedLifetime(ownership) { recoverLocked(journalURL: journalURL,expectedOwner: expectedOwner) }
    }
    private static func recoverLocked(journalURL: URL, expectedOwner: Int32?) -> Bool {
        let inputRecovered = ShelfSystemHotKeyLease(directory:journalURL.deletingLastPathComponent()).release(expectedOwner:expectedOwner)
        guard var journal = RecoveryJournal.read(journalURL) else { return inputRecovered }
        // Check ownership only after acquiring the same lock as a successor app.
        if let expectedOwner, journal.ownerPID != expectedOwner { return inputRecovered }
        let displays = DisplayState.read().map(\.geometry)
        journal.windows = journal.windows.filter { record in
            guard let app = NSRunningApplication(processIdentifier: record.identity.pid), !app.isTerminated else { return false }
            // Keep legacy provisional records or unavailable process evidence
            // for recovery; neither guessing a PID nor silently deleting is safe.
            guard record.identity.launched > 0, ProcessLaunch.kernelTime(record.identity.pid) != nil else { return true }
            guard ProcessLaunch.matches(record.identity,app: app) else { return app.launchDate == nil }
            let application = AXUIElementCreateApplication(record.identity.pid)
            AXUIElementSetMessagingTimeout(application, 0.3)
            guard let windows = AX.windows(application) else { return true }
            guard let e = windows.first(where: { PrivateWindowAPI.shared.id($0) == record.identity.windowID }) else { return true }
            AXUIElementSetMessagingTimeout(e, 0.3)
            let target = Geometry.restoredFrame(record.original, preferredID: record.displayID, displays: displays)
            // If the user already moved the window to a usable location, respect that move.
            if let frame = AX.frame(e), !Geometry.approximatelyEqual(frame, record.parked),
               Geometry.owner(of: frame, displays: displays) != nil,
               !Geometry.isSafelyParked(frame, owner: record.displayID, displays: displays) { return false }
            guard AX.setFrame(e, target), let frame = AX.frame(e), Geometry.approximatelyEqual(frame, target) else { return true }
            return false
        }
        try? journal.write(journalURL)
        return journal.windows.isEmpty && inputRecovered
    }
    static func watchdog(parent: Int32, journalURL: URL) {
        while kill(parent, 0) == 0 { usleep(500_000) }
        // Run on the initial thread so NSScreen is read on the main thread.
        for _ in 0..<5 {
            // A new taskbar process may already have taken responsibility for recovery.
            guard RecoveryJournal.read(journalURL)?.ownerPID == parent ||
                ShelfSystemHotKeyLease(directory:journalURL.deletingLastPathComponent()).owned(by:parent) else { return }
            if run(journalURL: journalURL,expectedOwner: parent) { return }
            usleep(500_000)
        }
    }
}

final class Settings {
    // Do not reuse the historical `liquidGlass` key used by tint migration.
    var renderingMode: SurfaceRenderingMode {
        get { defaults.string(forKey:"surfaceRenderingMode").flatMap(SurfaceRenderingMode.init(rawValue:)) ?? .normal }
        set { defaults.set(newValue.rawValue,forKey:"surfaceRenderingMode"); changed?() }
    }
    var liquidGlassEnabled: Bool {
        get { renderingMode.resolved == .liquidGlass }
        set { renderingMode = newValue ? .liquidGlass : .normal }
    }
    var shelfAnimation: ShelfAnimation {
        get {
            if renderingMode.resolved == .liquidGlass {
                let saved = defaults.string(forKey:"glassShelfAnimation").flatMap(ShelfAnimation.init(rawValue:))
                return saved == .scale || saved?.usesSoftFocus == true ? saved! : .softFocusFast
            }
            return defaults.string(forKey: "shelfAnimation").flatMap(ShelfAnimation.init(rawValue:)) ?? .softFocusFast
        }
        set {
            defaults.set(newValue.rawValue,forKey:liquidGlassEnabled ? "glassShelfAnimation" : "shelfAnimation")
            changed?()
        }
    }
    var shelfAppearance: ShelfAppearance {
        get { defaults.string(forKey: "shelfAppearance").flatMap(ShelfAppearance.init(rawValue:)) ?? .dark }
        set { defaults.set(newValue.rawValue,forKey: "shelfAppearance"); changed?() }
    }
    var shelfConfiguration: ShelfConfiguration {
        get { ShelfConfiguration(columns: defaults.object(forKey: "shelfColumns") as? Int ?? 8,
                                 rows: defaults.object(forKey: "shelfRows") as? Int ?? 5,
                                 width: defaults.object(forKey: "shelfWidth") as? Double ?? 1000,
                                 height: defaults.object(forKey: "shelfHeight") as? Double ?? 720) }
        set {
            defaults.set(newValue.columns,forKey: "shelfColumns"); defaults.set(newValue.rows,forKey: "shelfRows")
            defaults.set(newValue.width,forKey: "shelfWidth"); defaults.set(newValue.height,forKey: "shelfHeight"); changed?()
        }
    }
    var alignment: TaskbarAlignment {
        get { defaults.string(forKey: "alignment").flatMap(TaskbarAlignment.init(rawValue:)) ?? .center }
        set { defaults.set(newValue.rawValue,forKey: "alignment"); changed?() }
    }
    var barSize: TaskbarSize {
        get { TaskbarSize(rawValue: defaults.object(forKey: "barSize") as? Int ?? TaskbarSize.s.rawValue) ?? .s }
        set { defaults.set(newValue.rawValue,forKey: "barSize"); changed?() }
    }
    let defaults: UserDefaults
    var changed: (() -> Void)?
    init(suite: String? = nil) { defaults = suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }
    var allSpaces: Bool { get { defaults.bool(forKey: "allSpaces") } set { defaults.set(newValue, forKey: "allSpaces"); changed?() } }
    var theme: String { get { defaults.string(forKey: "theme") ?? "black" } set { defaults.set(newValue, forKey: "theme"); changed?() } }
    // Preserve visible legacy tint, but do not reveal a dormant Frosted tint.
    var backgroundOpacity: Double {
        get {
            let legacyFrosted = defaults.object(forKey: "frosted") as? Bool ?? defaults.object(forKey: "liquidGlass") as? Bool ?? true
            let legacy = legacyFrosted ? 0 : defaults.double(forKey: "backgroundOpacity")
            return min(1,max(0,defaults.object(forKey: "overlayOpacity") as? Double ?? legacy))
        }
        set { defaults.set(min(1,max(0,newValue)),forKey: "overlayOpacity"); changed?() }
    }
    var floatingCapsules: Bool { get { defaults.bool(forKey: "floatingCapsules") } set { defaults.set(newValue,forKey: "floatingCapsules"); changed?() } }
    // Reuse the saved width preference from the former content-fitting layout.
    static let buttonWidthRange = 80.0...400.0
    var buttonWidth: Double {
        get { min(Self.buttonWidthRange.upperBound,max(Self.buttonWidthRange.lowerBound,defaults.object(forKey: "maximumButtonWidth") as? Double ?? 164)) }
        set { defaults.set(min(Self.buttonWidthRange.upperBound,max(Self.buttonWidthRange.lowerBound,newValue)),forKey: "maximumButtonWidth"); changed?() }
    }
    var autoHideTaskbar: Bool {
        get { defaults.bool(forKey: "autoHideTaskbar") }
        set { defaults.set(newValue,forKey: "autoHideTaskbar"); changed?() }
    }
    private func previewDelay(_ key: String) -> Double {
        let value = defaults.object(forKey: key) as? Double ?? 100
        return value.isFinite ? min(1500,max(0,value)) : 100
    }
    var previewShowDelay: Double {
        get { previewDelay("previewShowDelay") }
        set { defaults.set(newValue.isFinite ? min(1500,max(0,newValue)) : 100,forKey: "previewShowDelay"); changed?() }
    }
    var previewHideDelay: Double {
        get { previewDelay("previewHideDelay") }
        set { defaults.set(newValue.isFinite ? min(1500,max(0,newValue)) : 100,forKey: "previewHideDelay"); changed?() }
    }
    var edgeToEdgeAppIcons: Bool {
        get { defaults.bool(forKey: "edgeToEdgeAppIcons") }
        set { defaults.set(newValue,forKey: "edgeToEdgeAppIcons"); changed?() }
    }
    var previewHeight: Double {
        get { PreviewLayout.normalizedHeight(defaults.object(forKey: "previewHeight") as? Double ?? PreviewLayout.defaultHeight) }
        set { defaults.set(PreviewLayout.normalizedHeight(newValue),forKey: "previewHeight"); changed?() }
    }
    var floatingCapsuleGap: Double {
        get {
            let value = defaults.object(forKey: "floatingCapsuleGap") as? Double ?? TaskbarSpacing.defaultCapsuleGap
            return value.isFinite ? min(TaskbarSpacing.maximumCapsuleGap,max(0,value)).rounded() : TaskbarSpacing.defaultCapsuleGap
        }
        set {
            let value = newValue.isFinite ? min(TaskbarSpacing.maximumCapsuleGap,max(0,newValue)).rounded() : TaskbarSpacing.defaultCapsuleGap
            defaults.set(value,forKey: "floatingCapsuleGap"); changed?()
        }
    }
    var floatingGap: Double {
        get { let value = defaults.object(forKey: "floatingGap") as? Double ?? TaskbarSpacing.defaultGap; return value.isFinite ? min(24,max(0,value)) : TaskbarSpacing.defaultGap }
        set { defaults.set(newValue.isFinite ? min(24,max(0,newValue)) : TaskbarSpacing.defaultGap,forKey: "floatingGap"); changed?() }
    }
    var keepTaskbarSpaceClear: Bool {
        get { defaults.bool(forKey: "keepTaskbarSpaceClear") }
        set { defaults.set(newValue,forKey: "keepTaskbarSpaceClear"); changed?() }
    }
    var fullscreenRevealDelay: Double {
        get { FullscreenReveal.boundedDelay(defaults.object(forKey: "fullscreenRevealDelay") as? Double ?? FullscreenReveal.defaultDelay) }
        set { defaults.set(FullscreenReveal.boundedDelay(newValue),forKey: "fullscreenRevealDelay"); changed?() }
    }
    var cornerAnimation: Bool { get { defaults.object(forKey: "cornerAnimation") as? Bool ?? true } set { defaults.set(newValue, forKey: "cornerAnimation"); changed?() } }
    var previews: Bool { get { defaults.object(forKey: "previews") as? Bool ?? true } set { defaults.set(newValue, forKey: "previews"); changed?() } }
    var groupItemsByApp: Bool { get { defaults.object(forKey: "groupItemsByApp") as? Bool ?? true } set { defaults.set(newValue,forKey: "groupItemsByApp"); changed?() } }
    var mergeMode: AppMergeMode {
        get { defaults.string(forKey: "mergeMode").flatMap(AppMergeMode.init(rawValue:)) ?? .whenFull }
        set { defaults.set(newValue.rawValue,forKey: "mergeMode"); changed?() }
    }
    var showMergedAppName: Bool {
        get { defaults.object(forKey: "showMergedAppName") as? Bool ?? true }
        set { defaults.set(newValue,forKey: "showMergedAppName"); changed?() }
    }
    var dark: Bool {
        theme == "black" || (theme == "system" && NSApp.effectiveAppearance.bestMatch(from: [.darkAqua,.aqua]) == .darkAqua)
    }
}
