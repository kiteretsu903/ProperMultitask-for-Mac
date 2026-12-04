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
        s.defaults.set(220,forKey:"maximumButtonWidth")
        XCTAssertEqual(s.buttonWidth,220)
        s.buttonWidth = 250
        model.binding(\Settings.itemWidthMode).wrappedValue = .adaptive
        model.binding(\Settings.keepItemWidthsStable).wrappedValue = false
        XCTAssertEqual(Settings(suite:suite).itemWidthMode,.adaptive)
        XCTAssertFalse(Settings(suite:suite).keepItemWidthsStable)
        model.binding(\Settings.itemWidthMode).wrappedValue = .fixed
        XCTAssertEqual(Settings(suite:suite).buttonWidth,250); XCTAssertFalse(s.keepItemWidthsStable)
        s.buttonWidth = 20
        XCTAssertEqual(s.buttonWidth,Settings.buttonWidthRange.lowerBound)
        s.buttonWidth = 900
        XCTAssertEqual(s.buttonWidth,Settings.buttonWidthRange.upperBound)
    }
    func testRenderedTitleUpdateRemainsStableThenLiveModeGrowsAndShrinks() throws {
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
        c.desktopPanelCache.desktops[display.geometry.id] = [100]
        c.settings.itemWidthMode = .adaptive; c.settings.buttonWidth = 300; c.settings.groupItemsByApp = false
        c.settings.alignment = .left
        let one = TrackedWindow(identity:.init(pid:42,launched:1,windowID:1),appName:"Fixture",bundleID:"test.one",title:"测试 Café",
            frame:display.geometry.frame.insetBy(dx:100,dy:100),spaces:[100],minimized:false,fullScreen:false,appHidden:false,focused:false)
        c.windows = [one]; c.panels[display.geometry.id] = c.makePanel(display:display)
        let panel = try XCTUnwrap(c.panels[display.geometry.id])
        c.render(); let first = try XCTUnwrap(panel.buttons.first).frame.width
        XCTAssertLessThan(first,300)
        let surface = try XCTUnwrap(panel.buttons.first?.subviews.compactMap { $0 as? ControlSurface }.first)
        XCTAssertGreaterThanOrEqual(surface.presentation!.geometry.title.width,TaskbarControlGeometry.textSize(surface.presentation!.text,font:.systemFont(ofSize:surface.presentation!.geometry.titleFont,weight:.medium)).width)
        c.windows[0].title = "A very long changing document title that exceeds the maximum width"
        now = 1; c.render()
        XCTAssertEqual(panel.buttons.first?.frame.width,first)
        XCTAssertEqual(panel.buttons.first?.text,c.windows[0].title)
        c.windows[0].focused = true; c.render(); XCTAssertEqual(panel.buttons.first?.frame.width,first)
        c.settings.keepItemWidthsStable = false; c.render()
        let cap = 300*c.settings.barSize.scale
        XCTAssertEqual(try XCTUnwrap(panel.buttons.first).frame.width,cap,accuracy:0.01)
        c.windows[0].title = one.title; now = 2; c.render()
        XCTAssertEqual(try XCTUnwrap(panel.buttons.first).frame.width,cap,accuracy:0.01)
        now = 2.5; c.render()
        XCTAssertEqual(try XCTUnwrap(panel.buttons.first).frame.width,first,accuracy:0.01)
        c.settings.itemWidthMode = .fixed; c.render()
        XCTAssertEqual(try XCTUnwrap(panel.buttons.first).frame.width,cap,accuracy:0.01)
    }
    func testAdaptiveMergedItemsWithoutNamesKeepIconAndCountClear() throws {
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
        c.desktopPanelCache.desktops[display.geometry.id] = [100]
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
                    XCTAssertTrue((surface.presentation!.geometry.title.width == 0)); XCTAssertTrue(surface.presentation!.selectionVisible)
                    XCTAssertGreaterThanOrEqual(surface.bounds.maxX-surface.presentation!.geometry.icon.maxX,10*size.scale-0.001)
                    XCTAssertEqual(surface.presentation!.geometry.badge.width == 0,count == 1)
                    if count > 1 {
                        XCTAssertGreaterThanOrEqual(surface.presentation!.geometry.badge.minX-surface.presentation!.geometry.icon.maxX,8*size.scale-0.001)
                    }
                }
            }
        }
    }
}
