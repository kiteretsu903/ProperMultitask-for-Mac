import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

final class DisplaySpaceLookupTests: XCTestCase {
    func testSharedMainRowAppliesToPrimaryAndSecondaryDisplays() {
        let values = ["Main":ActiveSpace(id: 12,kind: .desktop)]
        for main in [false,true] {
            let value = DisplaySpaceLookup.resolve(displayUUID: "display",mainDisplay: main,separateSpaces: false) { values[$0] }
            XCTAssertEqual(value,values["Main"])
        }
        let catalogs: [String:Set<UInt64>] = ["Main":[12,13]]
        XCTAssertEqual(DisplaySpaceLookup.resolve(displayUUID: "secondary",mainDisplay: false,separateSpaces: false) {
            catalogs[$0]
        },[12,13])
    }

    func testSeparateSpacesNeverBorrowPrimaryRowForMissingSecondaryDisplay() {
        let values = ["Main":12]
        XCTAssertNil(DisplaySpaceLookup.resolve(displayUUID: "secondary",mainDisplay: false,separateSpaces: true) { values[$0] })
        XCTAssertEqual(DisplaySpaceLookup.resolve(displayUUID: "primary",mainDisplay: true,separateSpaces: true) { values[$0] },12)
        XCTAssertNil(DisplaySpaceLookup.resolve(displayUUID: "secondary",mainDisplay: false,separateSpaces: false) { _ -> Int? in nil })
    }

    func testExplicitDisplayRowTakesPrecedence() {
        let values = ["Main":12,"display":24]
        for separate in [false,true] {
            XCTAssertEqual(DisplaySpaceLookup.resolve(displayUUID: "display",mainDisplay: true,separateSpaces: separate) { values[$0] },24)
        }
    }

    @MainActor func testControllerProjectsSharedSpaceWindowsOnSecondaryDisplayWithoutChangingSystemMode() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let display = DisplayState(geometry: .init(id: CGMainDisplayID() &+ 1,
            frame: CGRect(x: 2000,y: 0,width: 1000,height: 800)),screen: screen,uuid: "secondary-fixture")
        let states = ["Main":ActiveSpace(id: 12,kind: .desktop)]
        for separate in [false,true] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let suite = "app.mactaskbar.shared-space-test."+UUID().uuidString
            let controller = TaskbarController(stateDirectory: directory,e2e: false,settingsSuite: suite,
                readActiveSpaces: { states },separateSpaces: separate)
            defer {
                controller.stopInventoryRefresh(); controller.workArea.stop()
                controller.settings.defaults.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: directory)
            }
            controller.displays = [display]
            controller.activeSpaces = states.mapValues(\.id)
            controller.settings.allSpaces = false
            controller.windows = [TrackedWindow(identity: .init(pid: 42,launched: 1,windowID: 1),
                appName: "Fixture",bundleID: "test.fixture",title: "Secondary window",
                frame: display.geometry.frame.insetBy(dx: 100,dy: 100),spaces: [12],
                minimized: false,fullScreen: false,appHidden: false,focused: false)]
            XCTAssertEqual(controller.activeSpace(for: display),separate ? nil : 12)
            XCTAssertEqual(controller.windows(on: display).count,separate ? 0 : 1)
            XCTAssertEqual(controller.canPrepareDesktopPanels(),!separate)
        }
    }
}
