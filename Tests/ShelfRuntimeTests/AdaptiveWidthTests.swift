import XCTest
import AppKit
import TaskbarCore
@testable import MacTaskbar

@MainActor final class AdaptiveWidthTests: XCTestCase {
    func testWidthModeDefaultsStableOptionPersistsAndFixedKeepsSavedWidth() {
        let suite = "app.mactaskbar.adaptive-settings."+UUID().uuidString
        let s = Settings(suite:suite), model = SettingsPanelModel(settings:s)
        defer { s.defaults.removePersistentDomain(forName:suite) }
        XCTAssertEqual(s.itemWidthMode,.fixed); XCTAssertTrue(s.keepItemWidthsStable)
        s.buttonWidth = 250
        model.binding(\Settings.itemWidthMode).wrappedValue = .adaptive
        model.binding(\Settings.keepItemWidthsStable).wrappedValue = false
        XCTAssertEqual(Settings(suite:suite).itemWidthMode,.adaptive)
        XCTAssertFalse(Settings(suite:suite).keepItemWidthsStable)
        model.binding(\Settings.itemWidthMode).wrappedValue = .fixed
        XCTAssertEqual(s.buttonWidth,250); XCTAssertFalse(s.keepItemWidthsStable)
    }
    func testNativeRenderedTitleUpdateRemainsStableThenLiveModeGrowsAndShrinks() throws {
        _ = NSApplication.shared
        let display = try XCTUnwrap(DisplayState.read().first)
        let suite = "app.mactaskbar.adaptive-render."+UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let c = TaskbarController(stateDirectory:dir,e2e:false,settingsSuite:suite,shelfProof:true)
        defer {
            c.widthUpdate?.cancel(); c.panels.values.forEach { $0.stopPresentation() }
            c.desktopPanelCache.removeAll(); c.settings.defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:dir)
        }
        var now = 0.0; c.itemWidthClock = { now }
        c.displays = [display]; c.activeSpaces = [display.uuid:100]
        c.settings.itemWidthMode = .adaptive; c.settings.buttonWidth = 300; c.settings.groupItemsByApp = false
        c.settings.alignment = .left
        let one = TrackedWindow(identity:.init(pid:42,launched:1,windowID:1),appName:"Fixture",bundleID:"test.one",title:"Hi",
            frame:display.geometry.frame.insetBy(dx:100,dy:100),spaces:[100],minimized:false,fullScreen:false,appHidden:false,focused:false)
        c.windows = [one]; c.panels[display.geometry.id] = c.makePanel(display:display)
        let panel = try XCTUnwrap(c.panels[display.geometry.id])
        c.render(); let first = try XCTUnwrap(panel.buttons.first).frame.width
        XCTAssertLessThan(first,300)
        c.windows[0].title = "A very long changing document title that exceeds the maximum width"
        now = 1; c.render()
        XCTAssertEqual(panel.buttons.first?.frame.width,first)
        XCTAssertEqual(panel.buttons.first?.text,c.windows[0].title)
        c.windows[0].focused = true; c.render(); XCTAssertEqual(panel.buttons.first?.frame.width,first)
        c.settings.keepItemWidthsStable = false; c.render()
        let cap = 300*c.settings.barSize.scale
        XCTAssertEqual(try XCTUnwrap(panel.buttons.first).frame.width,cap,accuracy:0.01)
        c.windows[0].title = "Hi"; now = 2; c.render()
        XCTAssertEqual(try XCTUnwrap(panel.buttons.first).frame.width,cap,accuracy:0.01)
        now = 2.5; c.render()
        XCTAssertEqual(try XCTUnwrap(panel.buttons.first).frame.width,first,accuracy:0.01)
        c.settings.itemWidthMode = .fixed; c.render()
        XCTAssertEqual(try XCTUnwrap(panel.buttons.first).frame.width,cap,accuracy:0.01)
    }
    func testNativeMeasurementIncludesFullTextIconDotAndCount() {
        for size in TaskbarSize.allCases {
            var style = TaskbarStyle(); style.size = size
            for edge in [false,true] {
                style.edgeToEdgeAppIcons = edge
                let text = "测试中文 — Café"
                let label = NSTextField(labelWithString:text)
                label.font = .systemFont(ofSize:12*size.textCompensation,weight:.medium)
                let natural = TaskButton.naturalCapsuleWidth(text,style:style)
                let height = style.metrics.controlHeight/size.scale
                let labelRoom = natural-(edge ? height : height*0.9)-6-28
                XCTAssertGreaterThanOrEqual(labelRoom,ceil(label.cell!.cellSize.width))
                XCTAssertGreaterThan(TaskButton.naturalCapsuleWidth(text,count:12,style:style),natural)
            }
        }
    }
    func testAdaptiveMergedItemsWithoutNamesKeepFocusDotClearOfIconAndCount() throws {
        _ = NSApplication.shared
        let display = try XCTUnwrap(DisplayState.read().first)
        let suite = "app.mactaskbar.adaptive-compact."+UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let c = TaskbarController(stateDirectory:dir,e2e:false,settingsSuite:suite,shelfProof:true)
        defer {
            c.widthUpdate?.cancel(); c.panels.values.forEach { $0.stopPresentation() }
            c.desktopPanelCache.removeAll(); c.settings.defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:dir)
        }
        c.displays = [display]; c.activeSpaces = [display.uuid:100]
        c.settings.itemWidthMode = .adaptive; c.settings.mergeMode = .always
        c.settings.showMergedAppName = false; c.settings.layout = .floating
        c.settings.alignment = .left
        c.panels[display.geometry.id] = c.makePanel(display:display)
        let panel = try XCTUnwrap(c.panels[display.geometry.id])
        for size in TaskbarSize.allCases {
            c.settings.barSize = size
            for edge in [false,true] {
                c.settings.edgeToEdgeAppIcons = edge
                for count in [1,2,12] {
                    c.windows = (1...count).map { index in
                        TrackedWindow(identity:.init(pid:42,launched:1,windowID:UInt32(index)),
                            appName:"Fixture",bundleID:"test.compact",title:"Window \(index)",
                            frame:display.geometry.frame.insetBy(dx:100,dy:100),spaces:[100],
                            minimized:false,fullScreen:false,appHidden:false,focused:index == 1)
                    }
                    c.render()
                    XCTAssertEqual(panel.buttons.count,1)
                    let button = try XCTUnwrap(panel.buttons.first)
                    XCTAssertTrue(button.isMergedApp); XCTAssertTrue(button.compactContent)
                    let surface = try XCTUnwrap(button.subviews.compactMap { $0 as? ControlSurface }.first)
                    let badge = try XCTUnwrap(surface.subviews.compactMap { $0 as? WindowCountView }.first)
                    XCTAssertTrue(surface.label.isHidden); XCTAssertTrue(surface.focusDotVisible)
                    XCTAssertGreaterThanOrEqual(surface.focusDotFrame.minX,surface.iconView.frame.maxX,
                        "Focus dot overlaps the icon: \(size), edge \(edge), count \(count)")
                    XCTAssertTrue(surface.bounds.contains(surface.focusDotFrame))
                    XCTAssertEqual(badge.isHidden,count == 1)
                    if count > 1 {
                        XCTAssertGreaterThanOrEqual(badge.frame.minX-surface.focusDotFrame.maxX,7)
                    }
                }
            }
        }
    }
    func testAdaptiveSettingsNativeLightAndDark() async throws {
        guard let path = ProcessInfo.processInfo.environment["TASKBAR_ADAPTIVE_VISUAL"] else { throw XCTSkip("Opt-in native adaptive settings screenshots") }
        _ = NSApplication.shared
        let suite = "app.mactaskbar.adaptive-visual."+UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let c = TaskbarController(stateDirectory:dir,e2e:false,settingsSuite:suite,shelfProof:true)
        c.settings.itemWidthMode = .adaptive; c.settings.buttonWidth = 240
        let ui = SettingsWindow(controller:c)
        defer { ui.window.orderOut(nil); c.settings.defaults.removePersistentDomain(forName:suite); try? FileManager.default.removeItem(at:dir) }
        let evidence = URL(fileURLWithPath:path)
        try FileManager.default.createDirectory(at:evidence,withIntermediateDirectories:true)
        for (name,appearance) in [("light",NSAppearance.Name.aqua),("dark",.darkAqua)] {
            ui.window.appearance = NSAppearance(named:appearance); ui.show(page:.taskbar)
            ui.window.contentView?.layoutSubtreeIfNeeded(); ui.window.displayIfNeeded(); CATransaction.flush()
            try await Task.sleep(nanoseconds:200_000_000)
            let id = WindowIdentity(pid:getpid(),launched:try XCTUnwrap(ProcessLaunch.kernelTime(getpid())),windowID:UInt32(ui.window.windowNumber))
            let result = await SnapshotService().capture(id,fresh:true)
            let image = try XCTUnwrap(result)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(image.tiffRepresentation)))
            XCTAssertGreaterThan(bitmap.pixelsWide,500)
            try bitmap.representation(using:.png,properties:[:])?.write(to:evidence.appendingPathComponent(name+"-adaptive.png"))
            XCTAssertEqual(c.settings.itemWidthMode,.adaptive); XCTAssertTrue(c.settings.keepItemWidthsStable)
        }
    }
}
