import AppKit
import XCTest
import GenieWarpMesh
@testable import MacTaskbar

final class ShelfGenieWindowLifecycleTests: XCTestCase {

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

}
