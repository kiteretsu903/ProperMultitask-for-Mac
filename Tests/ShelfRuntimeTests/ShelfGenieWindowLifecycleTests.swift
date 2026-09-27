import AppKit
import XCTest
import GenieWarpMesh
@testable import MacTaskbar

final class ShelfGenieWindowLifecycleTests: XCTestCase {
    @MainActor func testCompletedSessionsRenewOnlyNativeWindowAndKeepPreparedContent() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first { $0.localizedName == "Built-in Retina Display" } ?? NSScreen.screens.first)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        defer { try? FileManager.default.removeItem(at:directory) }
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        var previousWindow:NSPanel?, firstCanvas:ShelfCanvas?, firstHost:NSView?
        weak var retiredWindow:NSPanel?
        var identifiers = Set<Int>()
        // Exercise well past the reported degradation after roughly ten completed sessions.
        for cycle in 0..<30 {
            let start = CACurrentMediaTime()
            portal.toggle(at:anchor,on:screen,style:.init())
            let panel = try XCTUnwrap(portal.panel), canvas = try XCTUnwrap(portal.canvas)
            if cycle == 0 { firstCanvas = canvas; firstHost = panel.contentView }
            XCTAssertTrue(canvas === firstCanvas); XCTAssertTrue(panel.contentView === firstHost)
            if let previousWindow {
                XCTAssertFalse(panel === previousWindow)
                XCTAssertNil(previousWindow.contentView)
                XCTAssertFalse(previousWindow.isVisible)
                retiredWindow = previousWindow
            }
            XCTAssertTrue(identifiers.insert(panel.windowNumber).inserted)
            previousWindow = nil
            try await Task.sleep(nanoseconds:180_000_000)
            XCTAssertTrue(portal.presentationAnimating,"Cycle \(cycle): opening must have intermediate motion")
            XCTAssertGreaterThan(portal.revealProgress,0)
            XCTAssertLessThan(portal.revealProgress,1,"A pop directly to full size is not an animated opening")
            try await Task.sleep(nanoseconds:410_000_000)
            XCTAssertNil(retiredWindow,"Retired native windows must not accumulate")
            XCTAssertEqual(portal.revealProgress,1); XCTAssertTrue(panel.isVisible)
            XCTAssertTrue(canvas.window === panel)
            let control = canvas.settingsButton
            let point = control.convert(NSPoint(x:control.bounds.midX,y:control.bounds.midY),to:panel.contentView?.superview)
            XCTAssertTrue(panel.contentView?.hitTest(point) === control)
            portal.dismiss(.escape)
            try await Task.sleep(nanoseconds:560_000_000)
            XCTAssertFalse(portal.occupied); XCTAssertFalse(panel.isVisible)
            XCTAssertFalse(portal.genieAnimating)
            previousWindow = panel
            print("native-window-renewal cycle",cycle+1,"window",panel.windowNumber,"cycleSeconds",CACurrentMediaTime()-start)
        }
        try await portal.stop()
    }

    @MainActor func testRapidReversalKeepsItsWindowAndInterruptedCloseRenewsOnNextOpen() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        defer { try? FileManager.default.removeItem(at:directory) }
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        portal.toggle(at:anchor,on:screen,style:.init())
        let first = try XCTUnwrap(portal.panel)
        try await Task.sleep(nanoseconds:180_000_000)
        portal.dismiss(.escape)
        try await Task.sleep(nanoseconds:30_000_000)
        portal.toggle(at:anchor,on:screen,style:.init())
        XCTAssertTrue(portal.panel === first)
        try await Task.sleep(nanoseconds:550_000_000)
        XCTAssertTrue(first.isVisible); XCTAssertEqual(portal.revealProgress,1)
        portal.dismiss(.spaceChanged)
        XCTAssertFalse(first.isVisible)
        portal.toggle(at:anchor,on:screen,style:.init())
        XCTAssertFalse(portal.panel === first)
        try await Task.sleep(nanoseconds:550_000_000)
        XCTAssertTrue(portal.panel?.isVisible == true)
        try await portal.stop()
    }
    @MainActor func testTransientWarpFailureFallsBackOnlyForCurrentWindowSession() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let effect = GenieEffect()
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]),genieEffect:effect)
        defer { try? FileManager.default.removeItem(at:directory) }
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        portal.toggle(at:anchor,on:screen,style:.init())
        let failedWindow = try XCTUnwrap(portal.panel)
        effect.failureHandler?(.cannotComplete)
        XCTAssertEqual(portal.animationDiagnostics["backend"] as? String,"coreAnimation")
        XCTAssertTrue(portal.presentationAnimating,"Native failure must leave an animated fallback")
        try await Task.sleep(nanoseconds:380_000_000)
        XCTAssertEqual(portal.revealProgress,1)
        portal.dismiss(.escape)
        try await Task.sleep(nanoseconds:380_000_000)
        XCTAssertFalse(portal.occupied)
        portal.toggle(at:anchor,on:screen,style:.init())
        XCTAssertFalse(portal.panel === failedWindow)
        XCTAssertEqual(portal.animationDiagnostics["backend"] as? String,"genie")
        XCTAssertTrue(portal.genieAnimating)
        try await Task.sleep(nanoseconds:180_000_000)
        XCTAssertGreaterThan(portal.revealProgress,0); XCTAssertLessThan(portal.revealProgress,1)
        try await Task.sleep(nanoseconds:410_000_000)
        XCTAssertEqual(portal.revealProgress,1)
        XCTAssertEqual(portal.animationDiagnostics["warpFailures"] as? Int,1)
        try await portal.stop()
    }

    @MainActor func testMainThreadStallBeforeFirstFrameCannotSkipNativeOpening() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        defer { try? FileManager.default.removeItem(at:directory) }
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        portal.toggle(at:anchor,on:screen,style:.init())
        // Deliberately prevent the native link from delivering its first frame
        // for longer than the entire animation. The old clock completed on its
        // first callback; the new clock must still display intermediate poses.
        usleep(650_000)
        try await Task.sleep(nanoseconds:150_000_000)
        XCTAssertTrue(portal.genieAnimating)
        XCTAssertGreaterThan(portal.revealProgress,0)
        XCTAssertLessThan(portal.revealProgress,1)
        XCTAssertGreaterThan(portal.animationDiagnostics["firstCallbackDelay"] as? Double ?? 0,0.6)
        try await Task.sleep(nanoseconds:450_000_000)
        XCTAssertEqual(portal.revealProgress,1); XCTAssertFalse(portal.genieAnimating)
        try await portal.stop()
    }

}
