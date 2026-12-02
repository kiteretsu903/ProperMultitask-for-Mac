import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfGestureDisplayTests: XCTestCase {
    func testPointerSelectionUsesAppKitFramesForEveryArrangement() {
        let frames: [(id:UInt32,frame:NSRect)] = [
            (2,NSRect(x:0,y:900,width:1600,height:1000)),
            (3,NSRect(x:0,y:-800,width:1600,height:800)),
            (4,NSRect(x:-1200,y:0,width:1200,height:900)),
            (5,NSRect(x:1600,y:0,width:1200,height:900)),
            (1,NSRect(x:0,y:0,width:1600,height:900))
        ]
        for display in frames {
            let point = NSPoint(x:display.frame.midX,y:display.frame.midY)
            XCTAssertEqual(ShelfGestureDisplay.pointer.displayID(pointer:point,mainDisplayID:1,frames:frames),display.id)
            XCTAssertEqual(ShelfGestureDisplay.main.displayID(pointer:point,mainDisplayID:1,frames:frames),1,
                           "Main display is the system primary ID, not the active screen or first array entry")
        }
        XCTAssertEqual(ShelfGestureDisplay.pointer.displayID(pointer:NSPoint(x:2200,y:900),mainDisplayID:1,frames:frames),5,
                       "AppKit pointer hit testing includes a display's top edge")
        XCTAssertEqual(ShelfGestureDisplay.pointer.displayID(pointer:NSPoint(x:800,y:900),mainDisplayID:1,frames:frames),1,
                       "A vertical seam belongs to the lower display's top edge")
        XCTAssertEqual(ShelfGestureDisplay.pointer.displayID(pointer:NSPoint(x:800,y:0),mainDisplayID:1,frames:frames),3)
        XCTAssertEqual(ShelfGestureDisplay.pointer.displayID(pointer:NSPoint(x:9000,y:9000),mainDisplayID:1,frames:frames),1)
        XCTAssertEqual(ShelfGestureDisplay.main.displayID(pointer:.zero,mainDisplayID:99,frames:frames),2)
        XCTAssertNil(ShelfGestureDisplay.pointer.displayID(pointer:.zero,mainDisplayID:1,frames:[]))
    }

    @MainActor func testDefaultPersistenceAndNativeBindingDoNotChangeOtherPreferences() {
        let suite = "app.mactaskbar.gesture-display."+UUID().uuidString
        let settings = Settings(suite:suite), model = SettingsPanelModel(settings:settings)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        XCTAssertEqual(settings.shelfGestureDisplay,.pointer)
        settings.defaults.set("unknown",forKey:"shelfGestureDisplay")
        XCTAssertEqual(settings.shelfGestureDisplay,.pointer)
        let configuration = settings.shelfConfiguration
        var changes = 0; settings.changed = { changes += 1 }
        model.refresh(); let revision = model.revision
        model.binding(\Settings.shelfGestureDisplay).wrappedValue = .main
        XCTAssertEqual(Settings(suite:suite).shelfGestureDisplay,.main)
        XCTAssertGreaterThan(model.revision,revision); XCTAssertEqual(changes,1)
        model.binding(\Settings.shelfGestureDisplay).wrappedValue = .pointer
        XCTAssertEqual(Settings(suite:suite).shelfGestureDisplay,.pointer)
        XCTAssertEqual(changes,2); XCTAssertEqual(settings.shelfConfiguration,configuration)
        XCTAssertFalse(settings.shelfGestureEnabled,"Choosing a display must not enable the gesture")
    }

    @MainActor func testNativeControllerRoutesOpeningAndKeepsAnActiveGestureOnItsScreen() async throws {
        _ = NSApplication.shared
        let displays = DisplayState.read()
        guard displays.count >= 2 else { throw XCTSkip("Two actual nonmirrored displays are required") }
        let primary = try XCTUnwrap(displays.first { $0.geometry.id == CGMainDisplayID() })
        guard let secondary = displays.first(where:{ $0.geometry.id != primary.geometry.id }) else {
            throw XCTSkip("Two actual nonmirrored displays are required")
        }
        for glass in [false,true] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let suite = "app.mactaskbar.gesture-routing."+UUID().uuidString
            let controller = TaskbarController(stateDirectory:dir,e2e:false,settingsSuite:suite,shelfProof:true)
            controller.displays = displays
            let style = TaskbarStyle(renderingMode:glass ? .liquidGlass : .normal)
            controller.shelf.configure(.init(),alignment:.center,animation:.scale,style:style)
            controller.shelf.start()
            // Settings.style is the actual style used by the controller entry.
            controller.settings.renderingMode = glass ? .liquidGlass : .normal
            for display in displays {
                let bar = controller.makePanel(display:display)
                bar.isReleasedWhenClosed = false
                bar.configureFrame(display:display,height:style.metrics.barHeight)
                bar.shelfButton.frame = NSRect(x:100,y:0,width:36,height:32)
                controller.panels[display.geometry.id] = bar
            }
            defer {
                controller.stopOpeningInputs(); controller.stopInventoryRefresh(); controller.workArea.stop()
                controller.panels.values.forEach { $0.orderOut(nil); $0.close() }
                controller.settings.defaults.removePersistentDomain(forName:suite)
                try? FileManager.default.removeItem(at:dir)
            }
            var pointer = NSPoint(x:secondary.screen.frame.midX,y:secondary.screen.frame.midY)
            controller.openingPointerLocation = { pointer }
            func pose(_ token:UInt, _ direction:ShelfPinchDirection, _ phase:ShelfPinchSnapshot.Phase = .tracking) {
                controller.handleShelfGestureProgress(.init(token:token,direction:direction,ownsGesture:true,amount:1,velocity:8,
                                                             phase:phase,rawAmount:1))
            }
            func waitUntilUnoccupied() async throws {
                for _ in 0..<200 {
                    if !controller.shelf.occupied { return }
                    try await Task.sleep(for:.milliseconds(5))
                }
                XCTAssertFalse(controller.shelf.occupied,"Timed out waiting for the closing shelf")
            }
            // Missing preference must route the first ordinary opening to the pointer.
            XCTAssertEqual(controller.settings.shelfGestureDisplay,.pointer)
            pose(1,.inward)
            XCTAssertEqual(controller.shelf.displayID,secondary.geometry.id)
            let panel = try XCTUnwrap(controller.shelf.panel)
            let openingFrame = panel.frame
            XCTAssertTrue(secondary.screen.frame.contains(NSPoint(x:panel.frame.midX,y:panel.frame.midY)))
            pointer = NSPoint(x:primary.screen.frame.midX,y:primary.screen.frame.midY)
            controller.settings.shelfGestureDisplay = .main
            pose(1,.inward)
            XCTAssertEqual(controller.shelf.displayID,secondary.geometry.id)
            XCTAssertEqual(panel.frame,openingFrame,"Pointer and preference changes apply to the next opening")
            pose(1,.inward,.ended)
            try await Task.sleep(for:.milliseconds(450))
            XCTAssertTrue(controller.shelf.canvas?.search.currentEditor() != nil)
            pose(2,.outward,.ended)
            try await waitUntilUnoccupied()
            XCTAssertFalse(controller.shelf.intent.wantsVisible)

            pointer = NSPoint(x:secondary.screen.frame.midX,y:secondary.screen.frame.midY)
            pose(3,.inward)
            XCTAssertEqual(controller.shelf.displayID,primary.geometry.id)
            pose(3,.inward,.ended)
            try await Task.sleep(for:.milliseconds(450))
            let mainPanel = try XCTUnwrap(controller.shelf.panel)
            XCTAssertTrue(primary.screen.frame.contains(NSPoint(x:mainPanel.frame.midX,y:mainPanel.frame.midY)))
            XCTAssertTrue(controller.shelf.canvas?.search.currentEditor() != nil)
            controller.settings.shelfGestureDisplay = .pointer
            controller.shelf.dismiss(.escape)
            XCTAssertTrue(controller.shelf.occupied)
            pose(4,.inward)
            XCTAssertEqual(controller.shelf.displayID,primary.geometry.id,
                           "A pinch during animated close must keep the still-occupied display")
            pose(4,.inward,.ended)
            try await Task.sleep(for:.milliseconds(450))
            pose(5,.outward,.ended)
            try await waitUntilUnoccupied()
            XCTAssertFalse(controller.shelf.occupied)
            pose(6,.inward)
            XCTAssertEqual(controller.shelf.displayID,secondary.geometry.id)
            pose(6,.inward,.cancelled)
            XCTAssertFalse(controller.shelf.presentationAnimating)
            try await controller.shelf.stop()
        }
    }
}
