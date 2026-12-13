import AppKit
import SwiftUI
import ApplicationServices
import TaskbarCore

enum SettingsPage: String, CaseIterable {
    case general, taskbar, windows, previews, launchpad, stickies, exclusions

    var title: String {
        switch self {
        case .general: return "General"
        case .taskbar: return "Taskbar"
        case .windows: return "Windows"
        case .previews: return "Previews"
        case .launchpad: return "App Panel"
        case .stickies: return "Stickies"
        case .exclusions: return "Exclusions"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .taskbar: return "dock.rectangle"
        case .windows: return "macwindow.on.rectangle"
        case .previews: return "rectangle.on.rectangle"
        case .launchpad: return "square.grid.3x3"
        case .stickies: return "note.text"
        case .exclusions: return "eye.slash"
        }
    }

    var tint: Color {
        switch self {
        case .general: return Color(nsColor: .systemGray)
        case .taskbar: return Color(nsColor: .systemBlue)
        case .windows: return Color(nsColor: .systemTeal)
        case .previews: return Color(nsColor: .systemOrange)
        case .launchpad: return Color(nsColor: .systemPurple)
        case .stickies: return Color(nsColor: .systemYellow)
        case .exclusions: return Color(nsColor: .systemRed)
        }
    }
}

@MainActor final class SettingsWindow: NSObject, NSWindowDelegate {
    unowned let controller: TaskbarController
    let window: NSWindow
    let navigation = SettingsNavigation()
    let model: SettingsPanelModel
    private var presentingRectangleRestart = false
    private var openingRectangleGap: RectangleGapValue?
    private var rectangleOpeningSession = 0
    private(set) var categoryManager: ShelfCategoryManagerWindow?

    init(controller: TaskbarController) {
        self.controller = controller
        model = SettingsPanelModel(settings: controller.settings, controller: controller)
        let defaultSize = NSSize(width: 820, height: 640)
        let minContentSize = NSSize(width: 720, height: 520)
        window = NSWindow(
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
            if self.window.firstResponder is ShelfShortcutRecordingControl { self.window.makeFirstResponder(nil) }
            self.window.title = self.navigation.page.title
        }
        navigation.answer = { [weak self] prompt, accepted in self?.answer(prompt, accepted: accepted) }
        updateStatus()
    }

    func show(page: SettingsPage? = nil) {
        if !window.isVisible {
            rectangleOpeningSession += 1
            let session = rectangleOpeningSession
            openingRectangleGap = nil
            controller.rectangle.flush(controller) { [weak self] snapshot in
                guard let self, self.rectangleOpeningSession == session else { return }
                self.openingRectangleGap = snapshot.currentGap
            }
        }
        if let page { navigation.select(page) }
        updateStatus()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func updateStatus() {
        model.refresh()
    }

    func showCategoryManager(selecting group: String? = nil) {
        guard model.categoryControlsReady, window.attachedSheet == nil,
              navigation.prompt == nil, !presentingRectangleRestart else { return }
        controller.shelf.refreshCategoryCatalogue()
        if categoryManager == nil { categoryManager = ShelfCategoryManagerWindow(model: model) }
        categoryManager?.show(parent: window, selecting: group)
    }

    func confirmCategoryReset() {
        guard model.customCategories, model.categoryControlsReady, window.attachedSheet == nil,
              navigation.prompt == nil, !presentingRectangleRestart else { return }
        navigation.prompt = .resetCategories
    }

    private func answer(_ prompt: SettingsPrompt, accepted: Bool) {
        navigation.prompt = nil
        switch prompt {
        case .resetCategories:
            if accepted { model.changeCategories(.reset) }
        case .restartRectangle(let closeAfter):
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.presentingRectangleRestart = false; self.updateStatus() }
                if accepted {
                    guard await self.controller.rectangle.restart(self.controller) else { return }
                }
                if closeAfter { self.window.orderOut(nil) }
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

    func confirmRectangleRestart(closeAfter: Bool) {
        guard !presentingRectangleRestart, window.attachedSheet == nil, navigation.prompt == nil,
              !controller.rectangle.restarting else { return }
        presentingRectangleRestart = true
        Task { [weak self] in
            guard let self else { return }
            let snapshot = await self.controller.rectangle.flush(self.controller)
            self.updateStatus()
            guard snapshot.error.isEmpty else {
                self.presentingRectangleRestart = false
                if closeAfter { self.window.orderOut(nil) }
                return
            }
            guard self.controller.rectangle.needsRestart,
                  !closeAfter || Self.shouldPromptForRectangleRestart(opening: self.openingRectangleGap, current: snapshot.currentGap) else {
                self.presentingRectangleRestart = false
                if closeAfter { self.window.orderOut(nil) }
                return
            }
            navigation.prompt = .restartRectangle(closeAfter: closeAfter)
        }
    }

    static func shouldPromptForRectangleRestart(opening: RectangleGapValue?, current: RectangleGapValue?) -> Bool {
        guard let opening, let current else { return false }
        return opening != current
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        confirmRectangleRestart(closeAfter: true)
        return false
    }
}
