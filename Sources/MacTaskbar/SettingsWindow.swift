import AppKit
import SwiftUI
import ApplicationServices
import TaskbarCore

enum SettingsPage: String, CaseIterable {
    case general, taskbar, windows, previews, launchpad, advanced
    var title: String {
        switch self {
        case .general: return "General"
        case .taskbar: return "Taskbar"
        case .windows: return "Windows"
        case .previews: return "Previews"
        case .launchpad: return "App Panel"
        case .advanced: return "Advanced"
        }
    }
    var contentHeight: CGFloat {
        switch self {
        case .general: return 580
        case .taskbar: return 655
        case .windows: return 340
        case .previews: return 560
        case .launchpad: return 640
        case .advanced: return 350
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .taskbar: return "dock.rectangle"
        case .windows: return "macwindow.on.rectangle"
        case .previews: return "rectangle.on.rectangle"
        case .launchpad: return "square.grid.3x3"
        case .advanced: return "gearshape"
        }
    }
}

@MainActor final class SettingsWindow: NSObject, NSWindowDelegate {
    weak var controller: TaskbarController?
    let window: NSWindow
    let navigation = SettingsNavigation()
    let model: SettingsPanelModel
    private var presentingRectangleRestart = false
    private var openingRectangleGap: RectangleGapValue?
    private var rectangleOpeningSession = 0
    private var pageSizes: [SettingsPage:NSSize] = [:]
    private var expansionHeights: [SettingsPage:[String:CGFloat]] = [:]
    private var sizedPage: SettingsPage?
    private var resizingPage = false
    private(set) var categoryManager: ShelfCategoryManagerWindow?
    var selectedPage: SettingsPage { navigation.page }
    init(controller: TaskbarController) {
        self.controller = controller
        model = SettingsPanelModel(settings:controller.settings,controller:controller)
        let height = SettingsPage.general.contentHeight
        window = NSWindow(contentRect:NSRect(x:0,y:0,width:580,height:height),
                          styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        super.init()
        model.owner = self
        let host = NSHostingController(rootView:SettingsRootView(model:model,navigation:navigation))
        host.sizingOptions = []
        window.contentViewController = host
        window.title = SettingsPage.general.title
        window.delegate = self; window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width:540,height:220)
        window.setContentSize(NSSize(width:580,height:height)); window.center()
        navigation.changed = { [weak self] in
            guard let self else { return }
            if self.window.firstResponder is ShelfShortcutRecordingControl { self.window.makeFirstResponder(nil) }
            self.resizeForPage()
        }
        navigation.answer = { [weak self] prompt,accepted in self?.answer(prompt,accepted:accepted) }
        resizeForPage()
        updateStatus()
    }
    func setExpansionHeight(page: SettingsPage, key: String, height: CGFloat) {
        let previous = expansionHeights[page]?[key] ?? 0
        guard previous != height else { return }
        expansionHeights[page,default:[:]][key] = height
        var requested = pageSizes[page] ?? NSSize(width:580,height:page.contentHeight)
        requested.height += height-previous
        pageSizes[page] = requested
        if sizedPage == page { resizeForPage(force:true) }
    }
    private func resizeForPage(force: Bool = false) {
        let page = selectedPage
        window.title = page.title
        guard sizedPage != page || force else { return }
        // User resizes are saved by windowDidResize. Keep the requested height
        // here: the displayed height may have been clamped to the screen, and
        // collapsing a disclosure must still remove its full requested height.
        sizedPage = page
        let requested = pageSizes[page] ?? NSSize(width:580,height:page.contentHeight)
        let top = window.frame.maxY
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let chrome = window.frame.height-window.contentLayoutRect.height
        let size = NSSize(width:max(540,requested.width),height:max(220,min(requested.height,visible.height-chrome-24)))
        resizingPage = true
        window.setContentSize(size)
        var frame = window.frame
        frame.origin.y = min(visible.maxY,top)-frame.height
        frame.origin.y = max(visible.minY,frame.origin.y)
        window.setFrame(frame,display:true)
        resizingPage = false
    }
    func windowDidResize(_ notification: Notification) {
        guard !resizingPage, let page = sizedPage else { return }
        pageSizes[page] = window.contentLayoutRect.size
    }
    func show(page: SettingsPage? = nil) {
        if !window.isVisible {
            rectangleOpeningSession += 1
            let session = rectangleOpeningSession
            openingRectangleGap = nil
            if let c = controller {
                c.rectangle.flush(c) { [weak self] snapshot in
                    guard let self, self.rectangleOpeningSession == session else { return }
                    self.openingRectangleGap = snapshot.currentGap
                }
            }
        }
        if let page { navigation.select(page) }
        updateStatus(); NSApp.activate(ignoringOtherApps:true); window.makeKeyAndOrderFront(nil)
    }
    func updateStatus() {
        model.refresh()
        setExpansionHeight(page:.launchpad,key:"custom-categories",height:model.customCategories ? 135 : 0)
    }
    func showCategoryManager(selecting group: String? = nil) {
        guard model.categoryControlsReady, window.attachedSheet == nil,
              navigation.prompt == nil, !presentingRectangleRestart else { return }
        controller?.shelf.refreshCategoryCatalogue()
        if categoryManager == nil { categoryManager = ShelfCategoryManagerWindow(model:model) }
        categoryManager?.show(parent:window,selecting:group)
    }
    func confirmCategoryReset() {
        guard model.customCategories, model.categoryControlsReady, window.attachedSheet == nil,
              navigation.prompt == nil, !presentingRectangleRestart else { return }
        navigation.prompt = .resetCategories
    }
    private func answer(_ prompt:SettingsPrompt,accepted:Bool) {
        navigation.prompt = nil
        switch prompt {
        case .resetCategories:
            if accepted { model.changeCategories(.reset) }
        case .restartRectangle(let closeAfter):
            guard let controller else { presentingRectangleRestart = false; return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.presentingRectangleRestart = false; self.updateStatus() }
                if accepted {
                    guard await controller.rectangle.restart(controller) else { return }
                }
                if closeAfter { self.window.orderOut(nil) }
            }
        }
    }
    @objc func openAX() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc func openSC() {
        Task {
            // Make a real ScreenCaptureKit request first; preflight alone does not register
            // the app in the permission list on newer macOS versions.
            await controller?.snapshots.requestPermission()
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
            updateStatus()
        }
    }
    @objc func restartRectangle() {
        confirmRectangleRestart(closeAfter: false)
    }
    private func confirmRectangleRestart(closeAfter: Bool) {
        guard !presentingRectangleRestart, window.attachedSheet == nil, navigation.prompt == nil,
              let c = controller, !c.rectangle.restarting else { return }
        presentingRectangleRestart = true
        Task { [weak self] in
            guard let self else { return }
            let snapshot = await c.rectangle.flush(c)
            self.updateStatus()
            guard snapshot.error.isEmpty else {
                self.presentingRectangleRestart = false
                if closeAfter { self.window.orderOut(nil) }
                return
            }
            guard c.rectangle.needsRestart,
                  !closeAfter || Self.shouldPromptForRectangleRestart(opening:self.openingRectangleGap,current:snapshot.currentGap) else {
                self.presentingRectangleRestart = false
                if closeAfter { self.window.orderOut(nil) }
                return
            }
            navigation.prompt = .restartRectangle(closeAfter:closeAfter)
        }
    }
    static func shouldPromptForRectangleRestart(opening: RectangleGapValue?, current: RectangleGapValue?) -> Bool {
        guard let opening, let current else { return false }
        return opening != current
    }
    @objc func close() { confirmRectangleRestart(closeAfter:true) }
    func windowShouldClose(_ sender: NSWindow) -> Bool { close(); return false }
}
