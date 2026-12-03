import AppKit
import TaskbarCore
import XCTest
@testable import MacTaskbar

final class LaunchpadButtonTrackingTests: XCTestCase {
    @MainActor func testAppsLabelLayoutPreferenceAndMenuUseTheLiveButton() throws {
        _=NSApplication.shared
        let display=try XCTUnwrap(DisplayState.read().first)
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite="app.mactaskbar.apps-label."+UUID().uuidString
        let controller=TaskbarController(stateDirectory:directory,e2e:false,settingsSuite:suite,shelfProof:true,readActiveSpaces:{ [:] })
        controller.displays=[display]
        let panel=controller.makePanel(display:display)
        controller.panels[display.geometry.id]=panel
        controller.settings.barSize = .xs
        defer {
            controller.settingsWindow?.window.orderOut(nil)
            panel.orderOut(nil)
            controller.settings.defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:directory)
        }
        controller.windows=[TrackedWindow(identity:.init(pid:42,launched:1,windowID:1),appName:"Fixture",
            bundleID:"test.fixture",title:"Fixture",frame:display.geometry.frame.insetBy(dx:100,dy:100),
            spaces:[1],minimized:false,fullScreen:false,appHidden:false,focused:true)]
        XCTAssertTrue(controller.settings.showAppsLabel)
        for showLabel in [true,false,true] {
            controller.settings.showAppsLabel=showLabel
            controller.renderPanel(panel,on:display,space:1)
            let opener=panel.shelfButton
            XCTAssertEqual(opener.text,showLabel ? "Apps" : "")
            XCTAssertEqual(opener.roundedSquare,!showLabel)
            let surface=try XCTUnwrap(opener.subviews.compactMap { $0 as? ControlSurface }.first)
            if showLabel {
                XCTAssertGreaterThan(opener.frame.width,opener.frame.height)
                XCTAssertEqual((surface.iconView.frame.minX+surface.label.frame.maxX)/2,surface.bounds.midX,accuracy:0.01)
                XCTAssertEqual(surface.iconView.frame.midY,surface.label.frame.midY,accuracy:0.01)
                XCTAssertGreaterThanOrEqual(surface.label.frame.width,try XCTUnwrap(surface.label.cell).cellSize.width)
            } else {
                XCTAssertEqual(opener.frame.width,opener.frame.height)
                XCTAssertEqual(surface.iconView.frame.midX,surface.bounds.midX,accuracy:0.01)
            }
            let item=try XCTUnwrap(panel.buttons.first)
            XCTAssertGreaterThanOrEqual(item.frame.minX,opener.frame.maxX)
            XCTAssertEqual(item.frame.height,opener.frame.height)
            XCTAssertEqual(Settings(suite:suite).showAppsLabel,showLabel)
        }
        let menu=try XCTUnwrap(panel.shelfButton.context?())
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title),["Settings…","Quit Mac Taskbar"])
        let settings=try XCTUnwrap(menu.items.first)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(settings.action),to:settings.target,from:settings))
        XCTAssertEqual(controller.settingsWindow?.selectedPage,.launchpad)
    }
}
