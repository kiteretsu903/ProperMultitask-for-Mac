import AppKit
import SwiftUI
import ApplicationServices
import TaskbarCore

enum SettingsSidebarSection: String, CaseIterable {
    case basics, barAndWindows, features, controls, system

    var title: String {
        switch self {
        case .basics: return L10n.tr("Basics")
        case .barAndWindows: return L10n.tr("Bar & Windows")
        case .features: return L10n.tr("Features")
        case .controls: return L10n.tr("Controls")
        case .system: return L10n.tr("System")
        }
    }

    var pages: [SettingsPage] {
        switch self {
        case .basics: return [.general, .exclusions]
        case .barAndWindows: return [.taskbar, .windows, .previews]
        case .features: return [.launchpad, .switcher, .runningApps, .stickies]
        case .controls: return [.shortcuts, .gestures]
        case .system: return [.advanced]
        }
    }
}

enum SettingsIconStyle {
    case silverGray(symbol: String, weight: Font.Weight = .medium, size: CGFloat = 13)
    case graphite(symbol: String, weight: Font.Weight = .semibold, size: CGFloat = 13.5)
    case systemBlue(symbol: String, weight: Font.Weight = .medium, size: CGFloat = 13)
    case softIndigo(symbol: String, weight: Font.Weight = .medium, size: CGFloat = 12.5)
    case teal(symbol: String, weight: Font.Weight = .medium, size: CGFloat = 12.5)
    case whiteGlass(symbol: String, foregroundTop: Color, foregroundBottom: Color, weight: Font.Weight = .medium, size: CGFloat = 12.5)
    case stickiesNote
}

enum SettingsPage: String, CaseIterable {
    case general, exclusions, taskbar, windows, previews, launchpad, switcher, runningApps, stickies, shortcuts, gestures, advanced

    var title: String {
        switch self {
        case .general: return L10n.tr("General")
        case .taskbar: return L10n.tr("Taskbar")
        case .windows: return L10n.tr("Windows")
        case .previews: return L10n.tr("Previews")
        case .launchpad: return L10n.tr("App Panel")
        case .switcher: return L10n.tr("Window Switcher")
        case .runningApps: return L10n.tr("Running Apps")
        case .stickies: return L10n.tr("Stickies")
        case .shortcuts: return L10n.tr("Shortcuts")
        case .gestures: return L10n.tr("Gestures")
        case .exclusions: return L10n.tr("Exclusions")
        case .advanced: return L10n.tr("Advanced")
        }
    }

    var iconStyle: SettingsIconStyle {
        switch self {
        case .general:
            return .silverGray(symbol: "gearshape.fill", size: 13.5)
        case .exclusions:
            return .whiteGlass(
                symbol: "eye.slash.fill",
                foregroundTop: Color(red: 1.00, green: 0.36, blue: 0.33),
                foregroundBottom: Color(red: 0.90, green: 0.21, blue: 0.22),
                size: 12.5
            )
        case .taskbar:
            return .graphite(symbol: "dock.rectangle", weight: .semibold, size: 13.5)
        case .windows:
            return .systemBlue(symbol: "macwindow.on.rectangle", weight: .semibold, size: 12.5)
        case .previews:
            return .systemBlue(symbol: "rectangle.stack.fill", size: 12.5)
        case .launchpad:
            return .softIndigo(symbol: "square.grid.2x2.fill", size: 12.5)
        case .switcher:
            return .softIndigo(symbol: "rectangle.3.group.fill", size: 12)
        case .runningApps:
            return .teal(symbol: "square.stack.fill", size: 12.5)
        case .stickies:
            return .stickiesNote
        case .shortcuts:
            return .silverGray(symbol: "keyboard.fill", size: 12.5)
        case .gestures:
            return .silverGray(symbol: "hand.draw.fill", size: 13)
        case .advanced:
            return .silverGray(symbol: "slider.horizontal.3", size: 12.5)
        }
    }
}

@MainActor final class SettingsNSWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        if attachedSheet == nil, mods == [.command], event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return false
    }
}

@MainActor final class SettingsWindow: NSObject, NSWindowDelegate {
    unowned let controller: TaskbarController
    let window: NSWindow
    let navigation = SettingsNavigation()
    let model: SettingsPanelModel
    private(set) var categoryManager: ShelfCategoryManagerWindow?
    private(set) var aiOrganizer: ShelfAIOrganizeWindow?

    init(controller: TaskbarController) {
        self.controller = controller
        model = SettingsPanelModel(settings: controller.settings, controller: controller)
        let defaultSize = NSSize(width: 820, height: 640)
        let minContentSize = NSSize(width: 720, height: 520)
        window = SettingsNSWindow(
            contentRect: NSRect(origin: .zero, size: defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        model.owner = self
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame
        let initialSize: NSSize = if let visible {
            NSSize(
                width: min(defaultSize.width, max(minContentSize.width, visible.width - 24)),
                height: min(defaultSize.height, max(minContentSize.height, visible.height - 24))
            )
        } else {
            defaultSize
        }
        let host = NSHostingController(rootView: SettingsRootView(model: model, navigation: navigation))
        host.sizingOptions = []
        host.preferredContentSize = initialSize
        window.contentViewController = host
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentMinSize = minContentSize
        window.title = navigation.page.title
        window.setContentSize(initialSize)
        window.center()
        window.setFrameAutosaveName("MacTaskbarSettingsWindow")
        let restored = window.contentRect(forFrameRect: window.frame).size
        if restored.width < minContentSize.width || restored.height < minContentSize.height {
            window.setContentSize(NSSize(
                width: max(minContentSize.width, restored.width),
                height: max(minContentSize.height, restored.height)
            ))
        }
        navigation.changed = { [weak self] in
            guard let self else { return }
            if self.window.firstResponder is ShortcutRecordingControl { self.window.makeFirstResponder(nil) }
            self.window.title = self.navigation.page.title
            if self.navigation.page == .gestures {
                self.controller.rectangle.refreshLayoutHelper()
            }
        }
        navigation.answer = { [weak self] prompt, accepted in self?.answer(prompt, accepted: accepted) }
        updateStatus()
    }

    func show(page: SettingsPage? = nil) {
        controller.rectangle.cancelDelayedSettlement()
        if !window.isVisible && !window.isMiniaturized {
            controller.rectangle.flush(controller) { [weak self] _ in
                self?.updateStatus()
            }
        }
        if let page { navigation.select(page) }
        updateStatus()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if controller.rectangle.isSettling { controller.rectangle.focusActiveDialog() }
    }

    func updateStatus() {
        model.refresh()
    }

    func showCategoryManager(selecting group: String? = nil) {
        guard model.categoryControlsReady, window.attachedSheet == nil,
              navigation.prompt == nil, !controller.rectangle.isSettling else { return }
        controller.shelf.refreshCategoryCatalogue()
        if categoryManager == nil { categoryManager = ShelfCategoryManagerWindow(model: model) }
        categoryManager?.show(parent: window, selecting: group)
    }

    func showAIOrganizer(on parent: NSWindow? = nil) {
        let host = parent ?? window
        guard model.categoryControlsReady, model.aiAvailability.isAvailable,
              host.attachedSheet == nil, navigation.prompt == nil, !controller.rectangle.isSettling else { return }
        controller.shelf.refreshCategoryCatalogue()
        if aiOrganizer == nil { aiOrganizer = ShelfAIOrganizeWindow(model: model) }
        aiOrganizer?.show(parent: host)
    }

    func confirmCategoryReset() {
        guard model.customCategories, model.categoryControlsReady, window.attachedSheet == nil,
              navigation.prompt == nil, !controller.rectangle.isSettling else { return }
        navigation.prompt = .resetCategories
    }

    func confirmShortcutReset() {
        guard !controller.settings.shortcutSettings.hasDefaultShortcuts, window.attachedSheet == nil,
              navigation.prompt == nil, !controller.rectangle.isSettling else { return }
        navigation.prompt = .resetShortcuts
    }

    func confirmEnableAppPanelOnly() {
        guard !controller.settings.appPanelOnlyMode, window.attachedSheet == nil,
              navigation.prompt == nil, !controller.rectangle.isSettling else { return }
        navigation.prompt = .enableAppPanelOnly
    }

    private func answer(_ prompt: SettingsPrompt, accepted: Bool) {
        navigation.prompt = nil
        switch prompt {
        case .resetCategories:
            if accepted { model.changeCategories(.reset) }
        case .resetShortcuts:
            if accepted {
                controller.settings.shortcutSettings.resetShortcuts()
                updateStatus()
            }
        case .enableAppPanelOnly:
            if accepted {
                controller.settings.appPanelOnlyMode = true
                updateStatus()
            } else {
                model.objectWillChange.send()
            }
        }
    }

    static func openAX() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    static func openScreenCaptureSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    static func openTrackpadSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Trackpad-Settings.extension")!)
    }

    func openAX() { Self.openAX() }

    func openSC() {
        Task {
            // Make a real ScreenCaptureKit request first; preflight alone does not register
            // the app in the permission list on newer macOS versions.
            await controller.snapshots.requestPermission()
            Self.openScreenCaptureSettings()
            updateStatus()
        }
    }

    func windowDidChangeScreen(_ notification: Notification) { updateStatus() }

    func windowDidBecomeKey(_ notification: Notification) {
        controller.windowGesture.refreshSystemSettings()
        controller.rectangle.refreshLayoutHelper()
        updateStatus()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard window.attachedSheet == nil, navigation.prompt == nil else { return false }
        if controller.rectangle.isSettling {
            controller.rectangle.focusActiveDialog()
            return false
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let shouldClose = await self.controller.rectangle.settle(self.controller, parentWindow: self.window)
            self.updateStatus()
            if shouldClose {
                self.window.orderOut(nil)
            } else {
                let layoutPendingOrFailed = self.controller.rectangle.layoutHelperNeedsRestart || !self.controller.rectangle.layoutHelperErrorMessage.isEmpty
                self.navigation.select((layoutPendingOrFailed && !self.controller.rectangle.gapNeedsRestart) ? .gestures : .advanced)
            }
        }
        return false
    }
}
