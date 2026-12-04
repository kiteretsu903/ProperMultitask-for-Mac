import AppKit
import XCTest
import GenieWarpMesh
@testable import MacTaskbar

final class ShelfGenieTests: XCTestCase {
    @MainActor func testLeftAlignedTaskbarStillUsesBottomEdge() {
        let panel = NSRect(x:100,y:100,width:1000,height:720)
        XCTAssertEqual(ShelfPortal.genieDirection(anchor:NSRect(x:100,y:60,width:32,height:32),panel:panel),.bottom)
        XCTAssertEqual(ShelfPortal.genieDirection(anchor:NSRect(x:100,y:830,width:32,height:32),panel:panel),.top)
        XCTAssertEqual(ShelfPortal.genieDirection(anchor:NSRect(x:60,y:400,width:32,height:32),panel:panel),.left)
        XCTAssertEqual(ShelfPortal.genieDirection(anchor:NSRect(x:1110,y:400,width:32,height:32),panel:panel),.right)
    }

    @MainActor func testCurrentWindowServerPassageReversesCancelsAndReusesAcrossDisplays() async throws {
        _ = NSApplication.shared
        try XCTSkipUnless(GenieEffect.isAvailable,"WindowServer warp unavailable on this host")
        @MainActor func waitUntil(_ predicate: () -> Bool) async throws {
            let deadline = CACurrentMediaTime()+1.5
            while !predicate() {
                guard CACurrentMediaTime() < deadline else {
                    XCTFail("WindowServer passage did not reach the expected state")
                    throw NSError(domain:"ShelfGenieTests",code:1)
                }
                try await Task.sleep(nanoseconds:5_000_000)
            }
        }
        let screens = NSScreen.screens
        try XCTSkipIf(screens.isEmpty,"Requires an attached display")
        for screen in screens {
            let frame = NSRect(x:screen.visibleFrame.midX-300,y:screen.visibleFrame.minY+100,width:600,height:420).integral
            let panel = NSPanel(contentRect:frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.animationBehavior = .none
            let effect = GenieEffect()
            // Match the current Portal's WindowServer fallback configuration.
            effect.passesThroughTarget = true; effect.retreatEnd = 1
            effect.retreatEasingType = effect.easingType
            defer { effect.cancel(); panel.orderOut(nil) }
            let anchor = NSRect(x:frame.midX-16,y:frame.minY-44,width:32,height:32)
            let target = ShelfPortal.genieTarget(anchor:anchor,direction:.bottom,backingScale:screen.backingScaleFactor)
            var obsolete = 0, completed = 0
            effect.restore(window:panel,from:target,direction:.bottom) { obsolete += 1 }
            XCTAssertEqual(effect.lastWarpError,.success,"Opening must prime a valid native surface")
            try await waitUntil { effect.currentProgress > 0.2 && effect.currentProgress < 0.8 }
            XCTAssertEqual(panel.alphaValue,1)
            let openingPose = effect.currentProgress
            XCTAssertTrue(effect.reverse(opening:false) { obsolete += 1 })
            XCTAssertEqual(effect.currentProgress,openingPose)
            try await Task.sleep(nanoseconds:35_000_000)
            let closingPose = effect.currentProgress
            XCTAssertTrue(effect.reverse(opening:true) { completed += 1 })
            XCTAssertEqual(effect.currentProgress,closingPose)
            try await waitUntil { !effect.isAnimating }
            XCTAssertEqual(completed,1); XCTAssertEqual(obsolete,0)
            XCTAssertEqual(effect.currentProgress,0); XCTAssertEqual(effect.lastWarpError,.success)
            XCTAssertEqual(panel.frame,frame); XCTAssertTrue(panel.isVisible)

            effect.minimize(window:panel,to:target,direction:.bottom) { obsolete += 1 }
            try await waitUntil { effect.currentProgress > 0 && effect.currentProgress < 1 }
            effect.cancel(); panel.orderOut(nil)
            XCTAssertFalse(effect.isAnimating)
            effect.restore(window:panel,from:target,direction:.bottom) { completed += 1 }
            try await waitUntil { !effect.isAnimating }
            XCTAssertEqual(completed,2); XCTAssertEqual(obsolete,0)
            XCTAssertEqual(effect.currentProgress,0); XCTAssertEqual(effect.lastWarpError,.success)
            XCTAssertTrue(panel.isVisible); XCTAssertEqual(panel.alphaValue,1)
            effect.minimize(window:panel,to:target,direction:.bottom) { completed += 1 }
            try await waitUntil { !effect.isAnimating }
            XCTAssertEqual(completed,3); XCTAssertEqual(obsolete,0)
            XCTAssertFalse(panel.isVisible); XCTAssertEqual(effect.lastWarpError,.success)
        }
    }

    @MainActor func testPortalRapidToggleImmediateDismissAndReopenPreserveNativeControls() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        defer { try? FileManager.default.removeItem(at:directory) }
        portal.configure(.init(),alignment:.center,animation:.genie)
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        portal.toggle(at:anchor,on:screen,style:.init())
        let panel = try XCTUnwrap(portal.panel), host = try XCTUnwrap((panel.contentView as? ShelfGenieSurface)?.revealHost ?? panel.contentView as? ShelfRevealHost)
        XCTAssertTrue(portal.genieAnimating); XCTAssertTrue(host.windowWarpActive)
        XCTAssertNil(host.hitTest(NSPoint(x:200,y:100)))
        let frame = panel.frame
        try await Task.sleep(nanoseconds:170_000_000)
        portal.dismiss(.escape)
        try await Task.sleep(nanoseconds:35_000_000)
        portal.toggle(at:anchor,on:screen,style:.init())
        XCTAssertEqual(panel.frame,frame)
        try await Task.sleep(nanoseconds:550_000_000)
        XCTAssertTrue(portal.intent.wantsVisible); XCTAssertEqual(portal.revealProgress,1)
        XCTAssertFalse(host.windowWarpActive); XCTAssertFalse(host.isRevealing)
        XCTAssertEqual(host.headerOpacity,1); XCTAssertEqual(panel.alphaValue,1)
        let button = try XCTUnwrap(portal.canvas?.settingsButton)
        let point = button.convert(NSPoint(x:button.bounds.midX,y:button.bounds.midY),to:host.superview)
        XCTAssertTrue(host.hitTest(point)?.isDescendant(of:button) == true,"Hit must remain inside the public header control")
        portal.dismiss(.escape); portal.dismiss(.spaceChanged)
        try await Task.sleep(nanoseconds:550_000_000)
        XCTAssertFalse(portal.occupied); XCTAssertFalse(panel.isVisible); XCTAssertFalse(portal.genieAnimating)
        portal.toggle(at:anchor,on:screen,style:.init())
        try await Task.sleep(nanoseconds:550_000_000)
        XCTAssertEqual(portal.revealProgress,1); XCTAssertTrue(portal.panel?.isVisible == true)
        try await portal.stop()
        XCTAssertFalse(portal.genieAnimating); XCTAssertFalse(panel.isVisible)
    }

    @MainActor func testLaunchDuringOpeningClearsWindowWarpBeforeDepthDeparture() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        defer { try? FileManager.default.removeItem(at:directory) }
        portal.configure(.init(),alignment:.center,animation:.genie)
        portal.start()
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:.init())
        try await Task.sleep(nanoseconds:150_000_000)
        portal.dismiss(.appLaunch)
        XCTAssertFalse(portal.genieAnimating); XCTAssertTrue(portal.launchDepartureActive)
        XCTAssertFalse((portal.panel?.contentView as? ShelfRevealHost)?.windowWarpActive ?? true)
        try await Task.sleep(nanoseconds:600_000_000)
        XCTAssertFalse(portal.panel?.isVisible ?? true); XCTAssertFalse(portal.occupied)
        try await portal.stop()
    }
}
