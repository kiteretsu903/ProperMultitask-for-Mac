import AppKit
import Darwin
import TaskbarCore

/// The app and shortcut watchdog use the same lock to serialize state access.
final class TaskbarInstanceLock {
    private let descriptor: Int32
    init(directory: URL, waitForPreviousInstance: Bool = false) throws {
        try FileManager.default.createDirectory(at: directory,withIntermediateDirectories: true)
        let fd = Darwin.open(directory.appendingPathComponent("instance.lock").path,O_CREAT | O_RDWR | O_CLOEXEC,0o600)
        guard fd >= 0 else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno)) }
        // A language relaunch starts before the previous app finishes flushing its state.
        guard flock(fd, waitForPreviousInstance ? LOCK_EX : LOCK_EX | LOCK_NB) == 0 else {
            let error = NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
            Darwin.close(fd); throw error
        }
        descriptor = fd
    }
    deinit { Darwin.close(descriptor) }
}

enum ShortcutRecovery {
    static func run(directory: URL, expectedOwner: Int32,
                    control: any ShelfSystemHotKeyControlling = ShelfSystemHotKey.shared) -> Bool {
        guard let ownership = try? TaskbarInstanceLock(directory: directory) else { return false }
        return withExtendedLifetime(ownership) {
            ShelfSystemHotKeyLease(directory:directory,control:control).release(expectedOwner:expectedOwner)
        }
    }

    static func watchdog(parent: Int32, directory: URL) {
        waitForProcessExit(parent)
        let lease = ShelfSystemHotKeyLease(directory:directory)
        for _ in 0..<5 {
            // A successor might already own the shortcut. run() also checks
            // ownership under the state-directory lock before restoring it.
            guard lease.owned(by:parent) else { return }
            if run(directory:directory,expectedOwner:parent) { return }
            usleep(500_000)
        }
    }

    private static func waitForProcessExit(_ pid: Int32) {
        guard pid > 0, kill(pid, 0) == 0 || errno != ESRCH else { return }
        let kq = kqueue()
        guard kq >= 0 else {
            while kill(pid, 0) == 0 || errno != ESRCH { usleep(500_000) }
            return
        }
        defer { close(kq) }
        var event = kevent(
            ident: UInt(pid),
            filter: Int16(EVFILT_PROC),
            flags: UInt16(EV_ADD | EV_ONESHOT),
            fflags: UInt32(NOTE_EXIT),
            data: 0,
            udata: nil
        )
        if kevent(kq, &event, 1, nil, 0, nil) < 0 {
            if errno == ESRCH { return }
            while kill(pid, 0) == 0 || errno != ESRCH { usleep(500_000) }
            return
        }
        if kill(pid, 0) != 0 && errno == ESRCH { return }
        while true {
            var out = kevent()
            let count = kevent(kq, nil, 0, &out, 1, nil)
            if count > 0 { break }
            if count < 0 && errno == EINTR { continue }
            if kill(pid, 0) != 0 && errno == ESRCH { break }
            usleep(500_000)
        }
    }
}

final class Settings {
    var renderingMode: SurfaceRenderingMode {
        get { defaults.string(forKey:"surfaceRenderingMode").flatMap(SurfaceRenderingMode.init(rawValue:)) ?? (SurfaceRenderingMode.supportsLiquidGlass ? .liquidGlass : .normal) }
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
                return saved ?? .softFocus
            }
            return defaults.string(forKey: "shelfAnimation").flatMap(ShelfAnimation.init(rawValue:)) ?? .softFocus
        }
        set {
            defaults.set(newValue.rawValue,forKey:liquidGlassEnabled ? "glassShelfAnimation" : "shelfAnimation")
            changed?()
        }
    }
    var shelfAnimationType: ShelfAnimationType {
        get { shelfAnimation.type }
        set { shelfAnimation = shelfAnimation.with(type: newValue) }
    }
    var shelfAnimationSpeed: ShelfAnimationSpeed {
        get { shelfAnimation.speed }
        set { shelfAnimation = shelfAnimation.with(speed: newValue) }
    }
    var shelfAppearance: ShelfAppearance {
        get { defaults.string(forKey: "shelfAppearance").flatMap(ShelfAppearance.init(rawValue:)) ?? (onboardingComplete ? .system : .dark) }
        set { defaults.set(newValue.rawValue,forKey: "shelfAppearance"); changed?() }
    }
    var shelfConfiguration: ShelfConfiguration {
        get { ShelfConfiguration(density: defaults.string(forKey: "shelfDensity").flatMap(ShelfDensity.init(rawValue:)) ?? .standard,
                                 width: defaults.object(forKey: "shelfWidth") as? Double ?? 1000,
                                 height: defaults.object(forKey: "shelfHeight") as? Double ?? 720) }
        set {
            defaults.set(newValue.density.rawValue,forKey: "shelfDensity")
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
    private let defaultsDomain: String
    var changed: (() -> Void)?
    init(suite: String? = nil) {
        defaults = suite.map { UserDefaults(suiteName: $0)! } ?? .standard
        defaultsDomain = suite ?? Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    }
    var language: String? {
        get {
            // A normal defaults lookup also returns the inherited macOS languages.
            guard let languages = defaults.persistentDomain(forName: defaultsDomain)?["AppleLanguages"] as? [String],
                  !languages.isEmpty else { return nil }
            return Bundle.preferredLocalizations(from: L10n.bundle.localizations, forPreferences: languages).first
        }
        set {
            if let newValue { defaults.set([newValue], forKey: "AppleLanguages") }
            else { defaults.removeObject(forKey: "AppleLanguages") }
        }
    }
    var allSpaces: Bool { get { defaults.bool(forKey: "allSpaces") } set { defaults.set(newValue, forKey: "allSpaces"); changed?() } }
    var onboardingComplete: Bool {
        get { defaults.bool(forKey: "onboardingComplete") }
        set {
            if newValue && !onboardingComplete {
                defaults.set(theme, forKey: "theme")
                defaults.set(shelfAppearance.rawValue, forKey: "shelfAppearance")
            }
            defaults.set(newValue, forKey: "onboardingComplete")
        }
    }
    var requestedPreviews: Bool {
        get { defaults.bool(forKey: "requestedPreviews") }
        set { defaults.set(newValue, forKey: "requestedPreviews") }
    }
    var resumePermissions: Bool {
        get { defaults.bool(forKey: "resumePermissions") }
        set { defaults.set(newValue, forKey: "resumePermissions") }
    }
    var previousDock: Data? {
        get { defaults.data(forKey: "previousDock") }
        set { defaults.set(newValue, forKey: "previousDock") }
    }
    var theme: String { get { defaults.string(forKey: "theme") ?? (onboardingComplete ? "system" : "black") } set { defaults.set(newValue, forKey: "theme"); changed?() } }
    func bounded(_ key: String, in range: ClosedRange<Double>, fallback: Double) -> Double {
        let value = defaults.object(forKey: key) as? Double ?? fallback
        return value.isFinite ? min(range.upperBound,max(range.lowerBound,value)) : fallback
    }
    var backgroundOpacity: Double {
        get { bounded("overlayOpacity",in: 0...1,fallback: 0) }
        set { defaults.set(newValue,forKey: "overlayOpacity"); changed?() }
    }
    var vistaAero: Bool {
        get { SurfaceRenderingMode.supportsLiquidGlass && defaults.bool(forKey:"vistaAero") }
        set { defaults.set(newValue,forKey:"vistaAero"); changed?() }
    }
    var vistaEdition: VistaEdition {
        get { defaults.string(forKey:"vistaEdition").flatMap(VistaEdition.init(rawValue:)) ?? .modern }
        set { defaults.set(newValue.rawValue,forKey:"vistaEdition"); changed?() }
    }
    func chooseVistaEdition(_ edition: VistaEdition) {
        defaults.set(true,forKey:"vistaAero")
        vistaEdition = edition
    }
    private(set) lazy var vistaImage: NSImage? = {
        guard let data = defaults.data(forKey:"vistaButtonPNG"), let image = NSImage(data:data),
              image.isValid, image.size == NSSize(width:128,height:128) else { return nil }
        return image
    }()
    var vistaMark: VistaMark {
        get {
            guard let mark = defaults.string(forKey:"vistaMark").flatMap(VistaMark.init(rawValue:)),
                  mark != .custom || vistaImage != nil else { return .petals }
            return mark
        }
        set { defaults.set(newValue.rawValue,forKey:"vistaMark"); changed?() }
    }
    func importVistaImage(_ source: NSImage) -> Bool {
        guard source.isValid, source.size.width > 0, source.size.height > 0,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:128,pixelsHigh:128,bitsPerSample:8,
                samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
              let context = NSGraphicsContext(bitmapImageRep:bitmap) else { return false }
        let scale = 128/max(source.size.width,source.size.height)
        let w = source.size.width*scale, h = source.size.height*scale
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        source.draw(in:NSRect(x:(128-w)/2,y:(128-h)/2,width:w,height:h),from:.zero,operation:.copy,fraction:1)
        NSGraphicsContext.restoreGraphicsState()
        guard let data = bitmap.representation(using:.png,properties:[:]), let image = NSImage(data:data) else { return false }
        defaults.set(data,forKey:"vistaButtonPNG")
        vistaImage = image
        vistaMark = .custom
        return true
    }
    func removeVistaImage() {
        let custom = vistaMark == .custom
        defaults.removeObject(forKey:"vistaButtonPNG")
        vistaImage = nil
        if custom { vistaMark = .petals } else { changed?() }
    }
    func chooseStandardLayout(_ layout: TaskbarLayout) {
        defaults.set(false,forKey:"vistaAero")
        self.layout = layout
    }
    var floatingCapsules: Bool {
        get { defaults.object(forKey: "floatingCapsules") as? Bool ?? true }
        set { defaults.set(newValue,forKey: "floatingCapsules"); changed?() }
    }
    var runningAppsWidth: CGFloat? {
        get {
            let width = defaults.double(forKey: "runningAppsWidth")
            return width.isFinite && width >= RunningAppsLayout.singleColumnPlateWidth ? width : nil
        }
        set { defaults.set(newValue, forKey: "runningAppsWidth") }
    }
    var runningAppsMaximumHeight: CGFloat? {
        get {
            let height = defaults.double(forKey: "runningAppsMaximumHeight")
            return height.isFinite && height >= RunningAppsLayout.minimumResizeHeight ? height : nil
        }
        set { defaults.set(newValue, forKey: "runningAppsMaximumHeight") }
    }
    var runningAppsEnabled: Bool {
        get { defaults.object(forKey: "runningAppsEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "runningAppsEnabled"); changed?() }
    }
    var runningAppsOpenTrigger: PopoverOpenTrigger {
        get { defaults.string(forKey: "runningAppsOpenTrigger").flatMap(PopoverOpenTrigger.init(rawValue:)) ?? .click }
        set { defaults.set(newValue.rawValue, forKey: "runningAppsOpenTrigger"); changed?() }
    }
    var runningAppsShowCountBadge: Bool {
        get { defaults.object(forKey: "runningAppsShowCountBadge") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "runningAppsShowCountBadge"); changed?() }
    }
    var stopBackgroundOnQuit: Bool {
        get { defaults.object(forKey: "stopBackgroundOnQuit") as? Bool ?? false }
        set {
            guard newValue != stopBackgroundOnQuit else { return }
            defaults.set(newValue, forKey: "stopBackgroundOnQuit"); changed?()
        }
    }
    var excludedQuitAllApps: [String] {
        get {
            let raw = defaults.stringArray(forKey: "excludedQuitAllApps") ?? []
            return Array(Set(raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
        }
        set {
            let normalized = Array(Set(newValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
            guard normalized != excludedQuitAllApps else { return }
            defaults.set(normalized, forKey: "excludedQuitAllApps"); changed?()
        }
    }
    var clipboardOptions: Data? {
        get { defaults.data(forKey:"clipboardOptions") }
        set { defaults.set(newValue,forKey:"clipboardOptions") }
    }
    var clipboardActivated: Bool {
        get { defaults.bool(forKey:"clipboardActivated") }
        set { defaults.set(newValue,forKey:"clipboardActivated") }
    }
    var stickiesEnabled: Bool {
        get { defaults.object(forKey: "stickiesEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "stickiesEnabled"); changed?() }
    }
    var stickiesOpenTrigger: PopoverOpenTrigger {
        get { defaults.string(forKey: "stickiesOpenTrigger").flatMap(PopoverOpenTrigger.init(rawValue:)) ?? .click }
        set { defaults.set(newValue.rawValue, forKey: "stickiesOpenTrigger"); changed?() }
    }
    var stickiesCardSize: StickyCardSize {
        get { defaults.string(forKey: "stickiesCardSize").flatMap(StickyCardSize.init(rawValue:)) ?? .standard }
        set {
            if newValue != stickiesCardSize {
                defaults.removeObject(forKey: "stickiesCardHeight")
            }
            defaults.set(newValue.rawValue, forKey: "stickiesCardSize")
            changed?()
        }
    }
    var stickiesCardHeight: Double? {
        get { StickyStripLayout.normalizedCustomCardHeight(defaults.object(forKey: "stickiesCardHeight") as? Double) }
        set {
            if let normalized = StickyStripLayout.normalizedCustomCardHeight(newValue) {
                defaults.set(normalized, forKey: "stickiesCardHeight")
            } else {
                defaults.removeObject(forKey: "stickiesCardHeight")
            }
        }
    }
    var showAppsLabel: Bool {
        get { defaults.object(forKey:"showAppsLabel") as? Bool ?? true }
        set { defaults.set(newValue,forKey:"showAppsLabel"); changed?() }
    }
    static let buttonWidthRange = 80.0...400.0
    var buttonWidth: Double {
        get { bounded("maximumButtonWidth",in: Self.buttonWidthRange,fallback: 188) }
        set { defaults.set(newValue,forKey: "maximumButtonWidth"); changed?() }
    }
    var autoHideTaskbar: Bool {
        get { defaults.bool(forKey: "autoHideTaskbar") }
        set { defaults.set(newValue,forKey: "autoHideTaskbar"); changed?() }
    }
    static let hoverDelayRange = 0.0...500.0
    var hoverDelay: Double {
        get { bounded("hoverDelay",in: Self.hoverDelayRange,fallback: 100) }
        set { defaults.set(newValue,forKey: "hoverDelay"); changed?() }
    }
    var edgeToEdgeAppIcons: Bool {
        get { defaults.bool(forKey: "edgeToEdgeAppIcons") }
        set { defaults.set(newValue,forKey: "edgeToEdgeAppIcons"); changed?() }
    }
    static let switcherDelayRange = 0.0...400.0
    static let defaultSwitcherDelay = 180.0
    var switcherShowDelay: Double {
        get { bounded("switcherShowDelay",in: Self.switcherDelayRange,fallback: Self.defaultSwitcherDelay) }
        set { defaults.set(newValue,forKey: "switcherShowDelay") }
    }
    static let switcherHeightRange = 140.0...300.0
    static let defaultSwitcherHeight = 170.0
    var switcherPreviewHeight: Double {
        get { bounded("switcherPreviewHeight",in: Self.switcherHeightRange,fallback: Self.defaultSwitcherHeight) }
        set { defaults.set(newValue,forKey: "switcherPreviewHeight") }
    }
    var previewHeight: Double {
        get { PreviewLayout.normalizedHeight(defaults.object(forKey: "previewHeight") as? Double ?? PreviewLayout.defaultHeight) }
        set { defaults.set(newValue,forKey: "previewHeight"); changed?() }
    }
    private var spacingPrefix: String { floatingCapsules ? "floating" : "continuous" }
    var capsuleGap: Double {
        get { bounded("\(spacingPrefix).capsuleGap",in: 0...TaskbarSpacing.maximumCapsuleGap,fallback: TaskbarSpacing.defaultCapsuleGap).rounded() }
        set { defaults.set(newValue,forKey: "\(spacingPrefix).capsuleGap"); changed?() }
    }
    var outerMargin: Double {
        get { bounded("\(spacingPrefix).outerMargin",in: 0...24,fallback: layout.defaultOuterMargin) }
        set { defaults.set(newValue,forKey: "\(spacingPrefix).outerMargin"); changed?() }
    }
    var keepTaskbarSpaceClear: Bool {
        get { defaults.object(forKey: "keepTaskbarSpaceClear") as? Bool ?? true }
        set { defaults.set(newValue,forKey: "keepTaskbarSpaceClear"); changed?() }
    }
    var autoRestartRectangle: Bool {
        get { defaults.bool(forKey: "autoRestartRectangle") }
        set { defaults.set(newValue, forKey: "autoRestartRectangle"); changed?() }
    }
    var fullscreenRevealDelay: Double {
        get { FullscreenReveal.boundedDelay(defaults.object(forKey: "fullscreenRevealDelay") as? Double ?? FullscreenReveal.defaultDelay) }
        set { defaults.set(newValue,forKey: "fullscreenRevealDelay"); changed?() }
    }
    var dismissedPreviewPermissionHint: Bool {
        get { defaults.bool(forKey: "dismissedPreviewPermissionHint") }
        set { defaults.set(newValue, forKey: "dismissedPreviewPermissionHint") }
    }
    var previews: Bool { get { defaults.object(forKey: "previews") as? Bool ?? true } set { defaults.set(newValue, forKey: "previews"); changed?() } }
    var pointerLight: Bool { get { defaults.object(forKey: "pointerLight") as? Bool ?? true } set { defaults.set(newValue, forKey: "pointerLight"); changed?() } }
    var groupItemsByApp: Bool { get { defaults.object(forKey: "groupItemsByApp") as? Bool ?? true } set { defaults.set(newValue,forKey: "groupItemsByApp"); changed?() } }
    var mergeMode: AppMergeMode {
        get { defaults.string(forKey: "mergeMode").flatMap(AppMergeMode.init(rawValue:)) ?? .whenFull }
        set { defaults.set(newValue.rawValue,forKey: "mergeMode"); changed?() }
    }
    var showMergedAppName: Bool {
        get { defaults.object(forKey: "showMergedAppName") as? Bool ?? true }
        set { defaults.set(newValue,forKey: "showMergedAppName"); changed?() }
    }
    var shelfNotificationBadges: Bool {
        get { defaults.object(forKey: "shelfNotificationBadges") as? Bool ?? false }
        set { defaults.set(newValue,forKey: "shelfNotificationBadges"); changed?() }
    }
    var shelfShowMostUsed: Bool {
        get { defaults.object(forKey: "shelfShowMostUsed") as? Bool ?? true }
        set { defaults.set(newValue,forKey: "shelfShowMostUsed"); changed?() }
    }
    #if EXPERIMENTAL_DIAGNOSTICS
    var logWindowServerFallback: Bool {
        get { defaults.object(forKey: "logWindowServerFallback") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "logWindowServerFallback") }
    }
    #endif
    var taskbarNotificationBadges: Bool {
        get { defaults.object(forKey: "taskbarNotificationBadges") as? Bool ?? false }
        set { defaults.set(newValue,forKey: "taskbarNotificationBadges"); changed?() }
    }
    var taskbarEnabled: Bool {
        get { defaults.object(forKey: "taskbarEnabled") as? Bool ?? true }
        set {
            guard newValue != taskbarEnabled else { return }
            defaults.set(newValue, forKey: "taskbarEnabled"); changed?()
        }
    }
    var appPanelEnabled: Bool {
        get { defaults.object(forKey: "appPanelEnabled") as? Bool ?? true }
        set {
            guard newValue != appPanelEnabled else { return }
            defaults.set(newValue, forKey: "appPanelEnabled"); changed?()
        }
    }
    var windowSwitcherEnabled: Bool {
        get { defaults.object(forKey: "windowSwitcherEnabled") as? Bool ?? true }
        set {
            guard newValue != windowSwitcherEnabled else { return }
            defaults.set(newValue, forKey: "windowSwitcherEnabled"); changed?()
        }
    }
    var windowGesturesEnabled: Bool {
        get { windowGestureSettings.enabled }
        set {
            guard newValue != windowGestureSettings.enabled else { return }
            var updated = windowGestureSettings
            updated.enabled = newValue
            windowGestureSettings = updated
        }
    }
    var showMenuBarIcon: Bool {
        get { defaults.object(forKey: "showMenuBarIcon") as? Bool ?? true }
        set { defaults.set(newValue,forKey: "showMenuBarIcon"); changed?() }
    }
    var middleClickClosesWindow: Bool {
        get { defaults.object(forKey: "middleClickClosesWindow") as? Bool ?? false }
        set { defaults.set(newValue,forKey: "middleClickClosesWindow"); changed?() }
    }
    var showDisplayStyleMenu: Bool {
        get { defaults.object(forKey: "showDisplayStyleMenu") as? Bool ?? true }
        set { defaults.set(newValue,forKey: "showDisplayStyleMenu"); changed?() }
    }
    var taskbarAppDisplayOverrides: [String:TaskbarAppDisplayOverride] {
        get {
            guard let raw = defaults.dictionary(forKey: "taskbarAppDisplayOverrides") as? [String:String] else { return [:] }
            var result: [String:TaskbarAppDisplayOverride] = [:]
            for (key,value) in raw where !key.isEmpty {
                if let mode = TaskbarAppDisplayOverride(rawValue: value) { result[key] = mode }
            }
            return result
        }
        set {
            let encoded = Dictionary(uniqueKeysWithValues: newValue.compactMap { key,mode -> (String,String)? in
                key.isEmpty ? nil : (key,mode.rawValue)
            })
            guard encoded != (defaults.dictionary(forKey: "taskbarAppDisplayOverrides") as? [String:String] ?? [:]) else { return }
            defaults.set(encoded,forKey: "taskbarAppDisplayOverrides"); changed?()
        }
    }
    var pinnedTaskbarApps: [String] {
        get {
            var seen = Set<String>()
            return (defaults.stringArray(forKey: "pinnedTaskbarApps") ?? []).filter { !$0.isEmpty && seen.insert($0).inserted }
        }
        set {
            var seen = Set<String>()
            let normalized = newValue.filter { !$0.isEmpty && seen.insert($0).inserted }
            guard normalized != pinnedTaskbarApps else { return }
            defaults.set(normalized,forKey: "pinnedTaskbarApps"); changed?()
        }
    }
    var unifyExclusions: Bool {
        get { defaults.object(forKey: "unifyExclusions") as? Bool ?? false }
        set { defaults.set(newValue,forKey: "unifyExclusions"); changed?() }
    }
    var dismissedAICategoryBanner: Bool {
        get { defaults.object(forKey: "dismissedAICategoryBanner") as? Bool ?? false }
        set {
            guard newValue != dismissedAICategoryBanner else { return }
            defaults.set(newValue, forKey: "dismissedAICategoryBanner"); changed?()
        }
    }
    var dismissedSetupAlerts: Set<String> {
        get { Set((defaults.stringArray(forKey: "dismissedSetupAlerts") ?? []).filter { !$0.isEmpty }) }
        set {
            let sorted = newValue.filter { !$0.isEmpty }.sorted()
            guard sorted != dismissedSetupAlerts.sorted() else { return }
            defaults.set(sorted,forKey: "dismissedSetupAlerts"); changed?()
        }
    }
    var windowGestureSettings: WindowGestureSettings {
        get {
            guard let data = defaults.data(forKey: "windowGestureSettings") else { return WindowGestureSettings() }
            do {
                return try JSONDecoder().decode(WindowGestureSettings.self, from: data).normalized
            } catch {
                return WindowGestureSettings()
            }
        }
        set {
            let normalized = newValue.normalized
            if let existingData = defaults.data(forKey: "windowGestureSettings") {
                do {
                    let existing = try JSONDecoder().decode(WindowGestureSettings.self, from: existingData).normalized
                    if existing == normalized { return }
                } catch {
                    // Replace invalid persisted data with the new valid configuration.
                }
            }
            do {
                let data = try JSONEncoder().encode(normalized)
                defaults.set(data, forKey: "windowGestureSettings")
                changed?()
            } catch {
                assertionFailure("Failed to encode WindowGestureSettings: \(error)")
            }
        }
    }
    var shortcutSettings: ShortcutSettings {
        get {
            guard let data = defaults.data(forKey: "shortcutSettings") else { return ShortcutSettings() }
            do {
                return try JSONDecoder().decode(ShortcutSettings.self, from: data).normalized
            } catch {
                return ShortcutSettings()
            }
        }
        set {
            let normalized = newValue.normalized
            if let existingData = defaults.data(forKey: "shortcutSettings") {
                do {
                    let existing = try JSONDecoder().decode(ShortcutSettings.self, from: existingData).normalized
                    if existing == normalized { return }
                } catch {
                    // Replace invalid persisted data with the new valid configuration.
                }
            }
            do {
                let data = try JSONEncoder().encode(normalized)
                defaults.set(data, forKey: "shortcutSettings")
                changed?()
            } catch {
                assertionFailure("Failed to encode ShortcutSettings: \(error)")
            }
        }
    }
    var dark: Bool {
        theme == "black" || (theme == "system" && NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua,.aqua]) == .darkAqua)
    }
}
