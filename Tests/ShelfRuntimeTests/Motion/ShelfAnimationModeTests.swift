import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfAnimationModeTests: XCTestCase {
    private enum WaitFailure: Error { case timeout }

    @MainActor private func waitUntil(_ message: String, timeout: TimeInterval = 1.5,
                                     file: StaticString = #filePath, line: UInt = #line,
                                     _ predicate: () -> Bool) async throws {
        let deadline = CACurrentMediaTime()+timeout
        while !predicate() {
            guard CACurrentMediaTime() < deadline else {
                XCTFail(message,file:file,line:line)
                throw WaitFailure.timeout
            }
            try await Task.sleep(nanoseconds:5_000_000)
        }
    }

    @MainActor private func withPortal(animation: ShelfAnimation,
        _ body: @MainActor (ShelfPortal,NSScreen,NSRect) async throws -> Void) async throws {
        _ = NSApplication.shared
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                      "Motion-mode tests require normal motion; stationary reduction has separate coverage")
        let screen = try XCTUnwrap(NSScreen.main)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
        portal.configure(.init(),alignment:.center,animation:animation)
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        do {
            try await body(portal,screen,anchor)
            try await portal.stop()
        } catch {
            try? await portal.stop()
            throw error
        }
    }

    @MainActor func testReverseBeforeFirstScaleFrameAndImmediateDismissCannotCompleteStaleIntent() async throws {
        try await withPortal(animation:.scale) { portal,screen,anchor in
            portal.toggle(at:anchor,on:screen,style:.init())
            let panel = try XCTUnwrap(portal.panel)
            portal.dismiss(.escape)
            portal.toggle(at:anchor,on:screen,style:.init())
            XCTAssertTrue(portal.panel === panel,"A rapid reversal keeps the current native session")
            try await self.waitUntil("Immediate reversal never began opening") { portal.canvas?.layer?.animation(forKey:"shelf-reveal") != nil }
            try await Task.sleep(nanoseconds:75_000_000)
            XCTAssertGreaterThan(portal.revealProgress,0)
            XCTAssertLessThan(portal.revealProgress,1)
            try await self.waitUntil("Immediate reversal failed to settle") { portal.revealProgress == 1 && !portal.presentationAnimating }
            XCTAssertTrue(portal.intent.wantsVisible)
            XCTAssertTrue(panel.isVisible)

            portal.dismiss(.escape)
            portal.dismiss(.taskbarRebuild)
            XCTAssertFalse(portal.presentationAnimating)
            XCTAssertFalse(portal.occupied)
            XCTAssertFalse(panel.isVisible)
            portal.toggle(at:anchor,on:screen,style:.init())
            let next = try XCTUnwrap(portal.panel)
            XCTAssertFalse(next === panel)
            try await self.waitUntil("Reopening after cancelled close did not settle") { portal.revealProgress == 1 && !portal.presentationAnimating }
            try await Task.sleep(nanoseconds:180_000_000)
            XCTAssertTrue(portal.intent.wantsVisible,"An old close callback must not dismiss the new session")
            XCTAssertTrue(next.isVisible)
            XCTAssertEqual(portal.revealProgress,1)
        }
    }

    @MainActor func testSpaceSwitchCloseSurvivesSettledSpaceNotification() async throws {
        try await withPortal(animation:.scale) { portal,screen,anchor in
            portal.toggle(at:anchor,on:screen,style:.init())
            let panel = try XCTUnwrap(portal.panel)
            try await self.waitUntil("Opening did not settle") { portal.revealProgress == 1 && !portal.presentationAnimating }
            portal.dismiss(.spaceSwitching)
            portal.dismiss(.spaceChanged)
            XCTAssertTrue(portal.presentationAnimating,"The trailing Space notification must not cut the switch close")
            XCTAssertTrue(panel.isVisible)
            try await self.waitUntil("Space switch close did not finish") { !portal.occupied && !portal.presentationAnimating }
            XCTAssertFalse(panel.isVisible)
            XCTAssertEqual(portal.revealProgress,0)
        }
    }

    @MainActor func testSpaceSwitchHotKeysIgnoreArrowDeviceFlags() {
        // WindowServer stores Ctrl+Left as Control|Fn; the arrow event adds NumericPad.
        let left = ShelfSystemHotKeyState(keyCode:123,modifiers:0x840000,enabled:true)
        let desktop = ShelfSystemHotKeyState(keyCode:18,modifiers:0x40000,enabled:false)
        let arrow: CGEventFlags = [.maskControl,.maskSecondaryFn,.maskNumericPad]
        XCTAssertTrue(ShelfSpaceSwitchTap.matches(keyCode:123,flags:arrow,bindings:[left]))
        XCTAssertFalse(ShelfSpaceSwitchTap.matches(keyCode:123,flags:arrow.union(.maskShift),bindings:[left]))
        XCTAssertFalse(ShelfSpaceSwitchTap.matches(keyCode:18,flags:.maskControl,bindings:[desktop]))
    }

}
