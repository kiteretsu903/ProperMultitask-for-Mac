import AppKit
import XCTest
import GenieWarpMesh
@testable import MacTaskbar

final class ShelfGenieWindowLifecycleTests: XCTestCase {
    @MainActor private func waitForSettlement(_ condition: () -> Bool) async throws {
        let deadline = CACurrentMediaTime()+1.5
        while !condition() {
            guard CACurrentMediaTime() < deadline else { XCTFail("Fallback did not settle"); return }
            try await Task.sleep(for:.milliseconds(5))
        }
    }

    @MainActor func testCompletedGenieSessionsRenewWindowAndRetainPreparedHostAndCanvas() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first { $0.localizedName == "Built-in Retina Display" } ?? NSScreen.screens.first)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        defer { try? FileManager.default.removeItem(at:directory) }
        portal.configure(.init(),alignment:.center,animation:.genie)
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        var previousWindow:NSPanel?, firstCanvas:ShelfCanvas?, firstHost:ShelfRevealHost?
        weak var retiredWindow:NSPanel?
        var identifiers = Set<Int>()
        // Exercise well past the reported degradation after roughly ten completed sessions.
        for cycle in 0..<30 {
            let start = CACurrentMediaTime()
            portal.toggle(at:anchor,on:screen,style:.init())
            let panel = try XCTUnwrap(portal.panel), canvas = try XCTUnwrap(portal.canvas)
            let sessionRoot = try XCTUnwrap(panel.contentView)
            let host = try XCTUnwrap((sessionRoot as? ShelfGenieSurface)?.revealHost ?? sessionRoot as? ShelfRevealHost)
            if cycle == 0 { firstCanvas = canvas; firstHost = host }
            XCTAssertTrue(canvas === firstCanvas); XCTAssertTrue(host === firstHost)
            XCTAssertTrue(host.canvas === canvas)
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
            XCTAssertTrue(panel.contentView === sessionRoot,"Opening settlement must preserve this session's live surface")
            XCTAssertTrue(host.window === panel); XCTAssertTrue(canvas.window === panel)
            let control = canvas.settingsButton
            let point = control.convert(NSPoint(x:control.bounds.midX,y:control.bounds.midY),to:panel.contentView?.superview)
            XCTAssertTrue(panel.contentView?.hitTest(point)?.isDescendant(of:control) == true,"Hit must remain inside the public header control")
            portal.dismiss(.escape)
            XCTAssertTrue(panel.contentView === sessionRoot,"Closing must retain the current session's optical surface")
            try await Task.sleep(nanoseconds:560_000_000)
            XCTAssertFalse(portal.occupied); XCTAssertFalse(panel.isVisible)
            XCTAssertFalse(portal.genieAnimating)
            XCTAssertTrue(panel.contentView === host,"A completed close detaches the temporary mesh surface and retains the prepared host")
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
        portal.configure(.init(),alignment:.center,animation:.genie)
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
        portal.configure(.init(),alignment:.center,animation:.genie)
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        portal.toggle(at:anchor,on:screen,style:.init())
        let failedWindow = try XCTUnwrap(portal.panel)
        effect.failureHandler?(.cannotComplete)
        XCTAssertEqual(portal.animationDiagnostics["backend"] as? String,"coreAnimation")
        XCTAssertTrue(portal.presentationAnimating,"Native failure must leave an animated fallback")
        XCTAssertEqual((portal.panel?.contentView as? ShelfRevealHost)?.revealStyle,.flatScale)
        try await waitForSettlement { portal.revealProgress == 1 && !portal.presentationAnimating }
        XCTAssertEqual(portal.revealProgress,1)
        portal.dismiss(.escape)
        try await waitForSettlement { !portal.occupied && !portal.presentationAnimating }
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
        portal.configure(.init(),alignment:.center,animation:.genie)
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
