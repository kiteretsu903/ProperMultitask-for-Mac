import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfLaunchLatencyTests: XCTestCase {
    @MainActor private final class Launcher {
        var completions: [@MainActor (Error?) -> Void] = []
        func open(_ url: URL, completion: @escaping @MainActor (Error?) -> Void) { completions.append(completion) }
    }
    @MainActor private func scene(_ launcher: Launcher, crossSpace: Bool = false) async throws -> (ShelfPortal,URL,NSScreen,NSRect) {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let app = ShelfApplication(id:"com.apple.calculator",name:"Calculator",url:URL(fileURLWithPath:"/System/Applications/Calculator.app"),alternatives:[],revision:"1",keys:["calculator"])
        try JSONEncoder().encode([app]).write(to:directory.appendingPathComponent("shelf-catalogue.json"))
        var layout = ShelfArrangement(root:[app.id]); layout.applePresetVersion = 1
        try JSONEncoder().encode(layout).write(to:directory.appendingPathComponent("launcher-layout.json"))
        let invalid = directory.appendingPathComponent("not-directory")
        try Data("fixture".utf8).write(to:invalid)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[invalid]),applicationLauncher:launcher.open,requiresSpaceSwitch:{ _ in crossSpace })
        portal.start()
        let screen = try XCTUnwrap(NSScreen.main), anchor = NSRect(x:NSScreen.main!.visibleFrame.midX,y:NSScreen.main!.visibleFrame.minY+6,width:32,height:32)
        try await Task.sleep(nanoseconds:150_000_000)
        portal.toggle(at:anchor,on:screen,style:.init())
        try await Task.sleep(nanoseconds:450_000_000)
        return (portal,directory,screen,anchor)
    }
    @MainActor func testMouseUpStartsDepartureBeforeLaunchCompletionButMouseDownDoesNot() async throws {
        let launcher = Launcher(), (portal,directory,_,_) = try await scene(launcher)
        defer { try? FileManager.default.removeItem(at:directory) }
        let canvas = try XCTUnwrap(portal.canvas)
        let tile = try XCTUnwrap(canvas.collection.item(at:IndexPath(item:0,section:0))?.view as? ShelfTile)
        let point = tile.convert(NSPoint(x:tile.bounds.midX,y:tile.bounds.midY),to:nil)
        func event(_ type: NSEvent.EventType) -> NSEvent { NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:portal.panel!.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)! }
        tile.mouseDown(with:event(.leftMouseDown))
        try await Task.sleep(nanoseconds:120_000_000)
        XCTAssertTrue(launcher.completions.isEmpty); XCTAssertFalse(portal.launchDepartureActive)
        tile.mouseUp(with:event(.leftMouseUp))
        XCTAssertEqual(launcher.completions.count,1)
        XCTAssertTrue(portal.launchDepartureActive,"Departure must begin in the release handler, without a startup callback")
        try await Task.sleep(nanoseconds:400_000_000)
        XCTAssertFalse(portal.panel!.isVisible,"A slow app must not hold the panel open")
        launcher.completions.first?(nil)
        XCTAssertFalse(portal.panel!.isVisible)
        try await portal.stop()
    }
    @MainActor func testLaunchFailureRestoresPanelBeforeAndAfterAnimationCompletes() async throws {
        for delay: UInt64 in [40_000_000,400_000_000] {
            let launcher = Launcher(), (portal,directory,_,_) = try await scene(launcher)
            defer { try? FileManager.default.removeItem(at:directory) }
            portal.canvas?.activate?("com.apple.calculator")
            XCTAssertTrue(portal.launchDepartureActive)
            try await Task.sleep(nanoseconds:delay)
            launcher.completions.first?(NSError(domain:"test",code:1,userInfo:[NSLocalizedDescriptionKey:"fixture failure"]))
            XCTAssertTrue(portal.intent.wantsVisible); XCTAssertTrue(portal.panel!.isVisible)
            XCTAssertFalse(portal.launchDepartureActive)
            XCTAssertTrue(portal.canvas!.errorLabel.stringValue.contains("fixture failure"))
            XCTAssertNil(portal.canvas!.layer?.mask)
            try await Task.sleep(nanoseconds:350_000_000)
            XCTAssertTrue(portal.panel!.isVisible,"Cancelled exit cannot close recovered panel")
            try await portal.stop()
        }
    }
    @MainActor func testCrossSpaceWaitsForDoubleSpeedDepartureBeforeRequestingLaunch() async throws {
        let launcher = Launcher(), (portal,directory,_,_) = try await scene(launcher,crossSpace:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        portal.canvas?.activate?("com.apple.calculator")
        XCTAssertTrue(portal.launchDepartureActive); XCTAssertTrue(launcher.completions.isEmpty)
        let animation = try XCTUnwrap(portal.canvas?.layer?.animation(forKey:ShelfLaunchDeparture.animationKey))
        XCTAssertEqual(animation.duration,NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.05 : ShelfLaunchDeparture.duration/2,accuracy:0.001)
        try await Task.sleep(nanoseconds:230_000_000)
        XCTAssertFalse(portal.panel!.isVisible); XCTAssertFalse(portal.launchDepartureActive)
        XCTAssertEqual(launcher.completions.count,1)
        launcher.completions.first?(NSError(domain:"test",code:1))
        XCTAssertTrue(portal.panel!.isVisible); XCTAssertTrue(portal.intent.wantsVisible)
        try await portal.stop()
    }
    @MainActor func testInterruptedCrossSpaceDepartureCannotLaunchLater() async throws {
        for reopen in [false,true] {
            let launcher = Launcher(), (portal,directory,screen,anchor) = try await scene(launcher,crossSpace:true)
            defer { try? FileManager.default.removeItem(at:directory) }
            portal.canvas?.activate?("com.apple.calculator")
            if reopen { portal.toggle(at:anchor,on:screen,style:.init()) }
            else { portal.dismiss(.spaceChanged) }
            try await Task.sleep(nanoseconds:350_000_000)
            XCTAssertTrue(launcher.completions.isEmpty,"A cancelled gesture or new presentation must not activate the old target")
            try await portal.stop()
        }
    }
    @MainActor func testSpaceMembershipDistinguishesHiddenCurrentAndRemoteWindows() {
        XCTAssertFalse(ShelfLaunchSpacePolicy.isApplicationWindow(frame:CGRect(x:0,y:0,width:1600,height:30),layer:0))
        XCTAssertTrue(ShelfLaunchSpacePolicy.isApplicationWindow(frame:CGRect(x:0,y:0,width:400,height:272),layer:0))
        func requires(_ windows: [UInt32:[UInt64]], _ focused: UInt32? = nil, active: Set<UInt64> = [1,5]) -> Bool {
            ShelfLaunchSpacePolicy.requiresSwitch(active:active,memberships:windows,preferred:focused)
        }
        XCTAssertFalse(requires([10:[1]]),"Hidden/minimized current-Space windows must retain ordinary launch")
        XCTAssertFalse(requires([10:[5]]),"A window on another monitor's visible desktop is already current")
        XCTAssertFalse(requires([10:[1,2,5]]),"All-desktops windows are current")
        XCTAssertTrue(requires([10:[2],11:[3]]))
        XCTAssertFalse(requires([10:[1],11:[2]]),"Ambiguous multi-window targets keep normal launch")
        XCTAssertTrue(requires([10:[1],11:[2]],11))
        XCTAssertFalse(requires([10:[],11:[2]]))
        XCTAssertFalse(requires([10:[2]],active:[]))
    }
    func testFailureRestoresFolderSearchBookmarkWithFreshEpochs() {
        var intent = ShelfIntent(); intent.start(); intent.toggle(display:1)
        intent.page = 2; intent.focus = "folder:f"; intent.openFolder("folder:f")
        intent.page = 1; intent.focus = "app"; intent.search("calc")
        let snapshot = intent
        _ = intent.beginLaunch(); intent.dismiss(immediate:false)
        let epoch = intent.presentationEpoch, navigation = intent.navigationEpoch
        XCTAssertTrue(intent.restoreFailedLaunch(snapshot,epoch:epoch))
        XCTAssertGreaterThan(intent.presentationEpoch,epoch)
        XCTAssertGreaterThan(intent.navigationEpoch,navigation)
        XCTAssertEqual(intent.folder,"folder:f"); XCTAssertEqual(intent.query,"calc")
        intent.search("")
        XCTAssertEqual(intent.folder,"folder:f"); XCTAssertEqual(intent.page,1); XCTAssertEqual(intent.focus,"app")
        intent.back(); XCTAssertEqual(intent.page,2); XCTAssertEqual(intent.focus,"folder:f")
    }
    @MainActor func testLateFailureCannotOverrideReopenedPresentation() async throws {
        let launcher = Launcher(), (portal,directory,screen,anchor) = try await scene(launcher)
        defer { try? FileManager.default.removeItem(at:directory) }
        portal.canvas?.activate?("com.apple.calculator")
        portal.toggle(at:anchor,on:screen,style:.init())
        let epoch = portal.intent.presentationEpoch
        launcher.completions.first?(NSError(domain:"test",code:1))
        XCTAssertEqual(portal.intent.presentationEpoch,epoch)
        XCTAssertTrue(portal.intent.wantsVisible)
        XCTAssertTrue(portal.canvas!.errorLabel.isHidden)
        try await portal.stop()
    }
}
