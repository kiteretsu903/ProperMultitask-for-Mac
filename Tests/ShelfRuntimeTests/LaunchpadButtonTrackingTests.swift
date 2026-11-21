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
    @MainActor func testLaunchpadPressReturnsWithoutWaitingForRelease() throws {
        _ = NSApplication.shared
        let panel = NSPanel(contentRect:NSRect(x:40,y:40,width:80,height:80),
                            styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        let button = TaskButton()
        var activations = 0
        button.clicked = { activations += 1 }
        button.isLaunchpadGrid = true
        button.frame = NSRect(x:0,y:0,width:40,height:40)
        panel.contentView?.addSubview(button)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        let down = try XCTUnwrap(NSEvent.mouseEvent(with:.leftMouseDown,location:NSPoint(x:20,y:20),
            modifierFlags:[],timestamp:0,windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1))
        let up = try XCTUnwrap(NSEvent.mouseEvent(with:.leftMouseUp,location:NSPoint(x:20,y:20),
            modifierFlags:[],timestamp:0.18,windowNumber:panel.windowNumber,context:nil,eventNumber:2,clickCount:1,pressure:0))
        // Fixture-only release: bound the legacy nested tracking loop so a
        // regression fails instead of hanging the test process.
        DispatchQueue.global().asyncAfter(deadline:.now()+0.18) { NSApplication.shared.postEvent(up,atStart:false) }
        let start = ProcessInfo.processInfo.systemUptime
        button.mouseDown(with:down)
        let elapsed = ProcessInfo.processInfo.systemUptime-start
        XCTAssertLessThan(elapsed,0.06,"A held Launchpad press must not enter NSButton's nested tracking loop")
        XCTAssertEqual(activations,0)
        button.mouseUp(with:up)
        XCTAssertEqual(activations,1)
        RunLoop.current.run(until:Date(timeIntervalSinceNow:0.22))
    }
    @MainActor func testReleaseOutsideCancelsAndDragBackInsideActivatesOnce() throws {
        _ = NSApplication.shared
        let panel = NSPanel(contentRect:NSRect(x:40,y:40,width:100,height:80),styleMask:[.borderless],backing:.buffered,defer:false)
        let button = TaskButton(); button.isLaunchpadGrid = true
        button.frame = NSRect(x:0,y:0,width:40,height:40)
        panel.contentView?.addSubview(button)
        var actions = 0; button.clicked = { actions += 1 }
        func event(_ type:NSEvent.EventType,_ x:CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with:type,location:NSPoint(x:x,y:20),modifierFlags:[],timestamp:0,
                windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
        }
        button.mouseDown(with:event(.leftMouseDown,20))
        XCTAssertTrue(button.isHighlighted)
        button.mouseDragged(with:event(.leftMouseDragged,60))
        XCTAssertFalse(button.isHighlighted)
        button.mouseUp(with:event(.leftMouseUp,60))
        XCTAssertEqual(actions,0)
        button.mouseDown(with:event(.leftMouseDown,20))
        button.mouseDragged(with:event(.leftMouseDragged,60))
        button.mouseDragged(with:event(.leftMouseDragged,20))
        XCTAssertTrue(button.isHighlighted)
        button.mouseUp(with:event(.leftMouseUp,20))
        button.mouseUp(with:event(.leftMouseUp,20))
        XCTAssertEqual(actions,1); XCTAssertFalse(button.isHighlighted)
        button.performClick(nil)
        XCTAssertEqual(actions,2,"Keyboard/accessibility activation remains available")
    }
    @MainActor func testDisabledOrDetachedButtonCannotActivateOnLateRelease() throws {
        _ = NSApplication.shared
        let panel = NSPanel(contentRect:NSRect(x:40,y:40,width:80,height:80),styleMask:[.borderless],backing:.buffered,defer:false)
        let button = TaskButton(); button.isLaunchpadGrid = true
        button.frame = NSRect(x:0,y:0,width:40,height:40)
        panel.contentView?.addSubview(button)
        var actions = 0; button.clicked = { actions += 1 }
        let down = NSEvent.mouseEvent(with:.leftMouseDown,location:NSPoint(x:20,y:20),modifierFlags:[],timestamp:0,
            windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
        let up = NSEvent.mouseEvent(with:.leftMouseUp,location:NSPoint(x:20,y:20),modifierFlags:[],timestamp:0,
            windowNumber:panel.windowNumber,context:nil,eventNumber:2,clickCount:1,pressure:0)!
        button.isEnabled = false; button.mouseDown(with:down); button.mouseUp(with:up)
        XCTAssertEqual(actions,0)
        button.isEnabled = true; button.mouseDown(with:down); button.isEnabled = false; button.mouseUp(with:up)
        XCTAssertEqual(actions,0); XCTAssertFalse(button.isHighlighted)
        button.isEnabled = true; button.mouseDown(with:down); button.removeFromSuperview(); button.mouseUp(with:up)
        XCTAssertEqual(actions,0); XCTAssertFalse(button.isHighlighted)
    }
}
