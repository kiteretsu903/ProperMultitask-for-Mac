import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

@MainActor final class ModernSettingsTests: XCTestCase {
    func testNativePagesPreservePreferencesAndLaunchpadEntryReusesWindow() async throws {
        _ = NSApplication.shared
        let suite = "app.mactaskbar.modern-settings."+UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let c = TaskbarController(stateDirectory:dir,e2e:false,settingsSuite:suite,shelfProof:true)
        c.settings.theme = "white"; c.settings.shelfAppearance = .dark; c.settings.shelfAnimation = .scale
        c.settings.previewShowDelay = 270
        let before = c.settings.defaults.persistentDomain(forName:suite)! as NSDictionary
        let ui = SettingsWindow(controller:c); c.settingsWindow = ui
        defer { ui.window.orderOut(nil); c.settings.defaults.removePersistentDomain(forName:suite); try? FileManager.default.removeItem(at:dir) }
        XCTAssertEqual(ui.tabs.tabStyle,.toolbar); XCTAssertEqual(ui.tabs.tabViewItems.count,5)
        var heights: [SettingsPage:CGFloat] = [:]
        for page in SettingsPage.allCases {
            ui.show(page:page); ui.window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(ui.selectedPage,page)
            XCTAssertTrue(ui.window.isVisible)
            XCTAssertEqual(ui.window.title,page.title)
            XCTAssertEqual(ui.window.frame.width,580,accuracy:1)
            heights[page] = ui.window.frame.height
        }
        XCTAssertLessThan(heights[.previews]!,heights[.taskbar]!)
        for _ in 0..<3 {
            for page in SettingsPage.allCases {
                ui.show(page:page)
                XCTAssertEqual(ui.window.frame.height,heights[page]!,accuracy:1,"Tab switching must not accumulate toolbar height")
            }
        }
        ui.show(page:.previews)
        let collapsed = ui.window.frame.height
        ui.setExpansionHeight(page:.previews,key:"timing",height:100)
        try await Task.sleep(nanoseconds:250_000_000)
        XCTAssertEqual(ui.window.frame.height,collapsed+100,accuracy:1)
        ui.setExpansionHeight(page:.previews,key:"timing",height:100)
        XCTAssertEqual(ui.window.frame.height,collapsed+100,accuracy:1,"Repeated sizing callbacks must be idempotent")
        ui.show(page:.taskbar); ui.show(page:.previews)
        XCTAssertEqual(ui.window.frame.height,collapsed+100,accuracy:1)
        ui.setExpansionHeight(page:.previews,key:"timing",height:0)
        XCTAssertEqual(ui.window.frame.height,collapsed,accuracy:1)
        XCTAssertEqual(c.settings.defaults.persistentDomain(forName:suite)! as NSDictionary,before)
        c.showSettings(page:.launchpad)
        XCTAssertTrue(c.settingsWindow === ui); XCTAssertEqual(ui.selectedPage,.launchpad)
        XCTAssertNil(ui.window.appearance,"Settings follow system appearance independently of the taskbar")
        ui.model.refresh(); let version = ui.model.revision
        ui.model.refresh(); XCTAssertEqual(ui.model.revision,version,"Inventory polling must not redraw unchanged forms")
    }
    func testBindingsPreserveUnitsAndUnrelatedPreferences() {
        let suite = "app.mactaskbar.modern-bindings."+UUID().uuidString
        let s = Settings(suite:suite), model = SettingsPanelModel(settings:Settings(suite:suite))
        defer { s.defaults.removePersistentDomain(forName:suite) }
        s.shelfAppearance = .light; s.shelfAnimation = .scale
        model.overlay.wrappedValue = 37; XCTAssertEqual(s.backgroundOpacity,0.37)
        model.revealDelay.wrappedValue = 700; XCTAssertEqual(s.fullscreenRevealDelay,0.7)
        model.grid(\ShelfConfiguration.columns).wrappedValue = 10
        model.grid(\ShelfConfiguration.rows).wrappedValue = 6
        model.dimension(\ShelfConfiguration.width).wrappedValue = 1176
        model.dimension(\ShelfConfiguration.height).wrappedValue = 803
        XCTAssertEqual(s.shelfConfiguration,.init(columns:10,rows:6,width:1180,height:800))
        XCTAssertEqual(s.shelfAppearance,.light); XCTAssertEqual(s.shelfAnimation,.scale)
        model.binding(\Settings.previews).wrappedValue = false
        model.binding(\Settings.previewShowDelay).wrappedValue = 350
        XCTAssertFalse(s.previews); XCTAssertEqual(s.previewShowDelay,350)
        model.resetGrid()
        XCTAssertEqual(s.shelfConfiguration,.init()); XCTAssertEqual(s.shelfAppearance,.light)
    }
    func testScreenClampedExpansionReturnsToBaseHeightAfterTabRoundTrips() throws {
        _ = NSApplication.shared
        let suite = "app.mactaskbar.clamped-settings."+UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let c = TaskbarController(stateDirectory:dir,e2e:false,settingsSuite:suite,shelfProof:true)
        let ui = SettingsWindow(controller:c)
        defer {
            ui.window.orderOut(nil); c.settings.defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:dir)
        }
        ui.show(page:.taskbar)
        let baseline = ui.window.frame.size
        let screen = try XCTUnwrap(ui.window.screen ?? NSScreen.main)
        // Exceed the actual screen budget independently of the test display's
        // resolution, just as multiple expanded sections do on a small display.
        let expansion = screen.visibleFrame.height
        for _ in 0..<3 {
            ui.setExpansionHeight(page:.taskbar,key:"clamped-disclosure",height:expansion)
            let expanded = ui.window.frame.size
            XCTAssertLessThan(expanded.height,baseline.height+expansion)
            ui.show(page:.windows); ui.show(page:.taskbar)
            XCTAssertEqual(ui.window.frame.height,expanded.height,accuracy:1)
            ui.setExpansionHeight(page:.taskbar,key:"clamped-disclosure",height:0)
            XCTAssertEqual(ui.window.frame.height,baseline.height,accuracy:1,
                "A screen clamp must not become the stored expanded height")
            XCTAssertEqual(ui.window.frame.width,baseline.width,accuracy:1)
        }
    }
    func testRectangleClosingComparesActualFinalGapIncludingNormalizedStorage() throws {
        let xs = try RectangleGapValue(number:32), medium = try RectangleGapValue(number:48)
        XCTAssertFalse(SettingsWindow.shouldPromptForRectangleRestart(opening:xs,current:xs))
        XCTAssertTrue(SettingsWindow.shouldPromptForRectangleRestart(opening:xs,current:medium))
        let integerXS = RectangleGapValue(data:try PropertyListSerialization.data(fromPropertyList:["value":32],format:.binary,options:0))
        XCTAssertFalse(SettingsWindow.shouldPromptForRectangleRestart(opening:xs,current:integerXS))
        XCTAssertFalse(SettingsWindow.shouldPromptForRectangleRestart(opening:nil,current:xs))
        XCTAssertTrue(SettingsWindow.shouldPromptForRectangleRestart(opening:RectangleGapValue(),current:xs))
    }
    func testSmoothPreviewTransitionDefaultsOnAndPersistsThroughNativeBinding() {
        let suite = "app.mactaskbar.preview-transition-settings."+UUID().uuidString
        let settings = Settings(suite:suite), model = SettingsPanelModel(settings:settings)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        XCTAssertTrue(settings.previewSmoothTransition)
        var changes = 0; settings.changed = { changes += 1 }
        model.refresh(); let revision = model.revision
        model.binding(\Settings.previewSmoothTransition).wrappedValue = false
        XCTAssertFalse(Settings(suite:suite).previewSmoothTransition)
        XCTAssertGreaterThan(model.revision,revision); XCTAssertEqual(changes,1)
        model.binding(\Settings.previewSmoothTransition).wrappedValue = true
        XCTAssertTrue(Settings(suite:suite).previewSmoothTransition); XCTAssertEqual(changes,2)
    }
    func testNativeLightAndDarkPages() async throws {
        guard let path = ProcessInfo.processInfo.environment["TASKBAR_SETTINGS_VISUAL"] else { throw XCTSkip("Opt-in native settings screenshots") }
        _ = NSApplication.shared
        let suite = "app.mactaskbar.modern-visual."+UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let c = TaskbarController(stateDirectory:dir,e2e:false,settingsSuite:suite,shelfProof:true)
        let ui = SettingsWindow(controller:c)
        defer { ui.window.orderOut(nil); c.settings.defaults.removePersistentDomain(forName:suite); try? FileManager.default.removeItem(at:dir) }
        let evidence = URL(fileURLWithPath:path)
        try FileManager.default.createDirectory(at:evidence,withIntermediateDirectories:true)
        for (name,appearance) in [("light",NSAppearance.Name.aqua),("dark",.darkAqua)] {
            ui.window.appearance = NSAppearance(named:appearance)
            for page in SettingsPage.allCases {
                ui.show(page:page); ui.window.displayIfNeeded(); CATransaction.flush()
                try await Task.sleep(nanoseconds:160_000_000)
                let identity = WindowIdentity(pid:getpid(),launched:try XCTUnwrap(ProcessLaunch.kernelTime(getpid())),windowID:UInt32(ui.window.windowNumber))
                let result = await SnapshotService().capture(identity,fresh:true)
                let image = try XCTUnwrap(result)
                let bitmap = try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(image.tiffRepresentation)))
                try bitmap.representation(using:.png,properties:[:])?.write(to:evidence.appendingPathComponent(name+"-"+page.rawValue+".png"))
                XCTAssertGreaterThan(bitmap.pixelsWide,530)
                XCTAssertEqual(ui.selectedPage,page)
            }
        }
    }
}
