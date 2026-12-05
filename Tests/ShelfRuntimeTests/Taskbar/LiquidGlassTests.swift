import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

@MainActor final class LiquidGlassTests: XCTestCase {
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    func testPortalSwitchDuringGenieAndHiddenReuseUpdatesAllRetainedMaterial() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass needs macOS 26") }
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let portal = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[]))
        defer { try? FileManager.default.removeItem(at:dir) }
        portal.configure(.init(),alignment:.center,animation:.genie,style:.init(renderingMode:.liquidGlass))
        portal.start()
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:32,height:32)
        portal.toggle(at:anchor,on:screen,style:.init(renderingMode:.liquidGlass))
        XCTAssertEqual(portal.animationDiagnostics["backend"] as? String,"genieCoreAnimation")
        let canvas = try XCTUnwrap(portal.canvas), panel = try XCTUnwrap(portal.panel)
        try await Task.sleep(nanoseconds:120_000_000)
        portal.configure(.init(),alignment:.center,animation:.genie,style:.init())
        XCTAssertTrue(portal.canvas === canvas); XCTAssertTrue(portal.panel === panel)
        let surfaces = descendants(try XCTUnwrap(panel.contentView)).compactMap { $0 as? MaterialSurface }
        XCTAssertFalse(surfaces.isEmpty); XCTAssertTrue(surfaces.allSatisfy { !$0.usesLiquidGlass })
        try await Task.sleep(nanoseconds:550_000_000)
        XCTAssertTrue(panel.isVisible); XCTAssertFalse(portal.presentationAnimating)
        portal.dismiss(.escape)
        try await Task.sleep(nanoseconds:550_000_000)
        portal.configure(.init(),alignment:.center,animation:.genie,style:.init(renderingMode:.liquidGlass))
        portal.toggle(at:anchor,on:screen,style:.init(renderingMode:.liquidGlass))
        try await Task.sleep(nanoseconds:550_000_000)
        XCTAssertTrue(portal.canvas === canvas); XCTAssertTrue(canvas.material.usesLiquidGlass)
        portal.configure(.init(),alignment:.center,animation:.genie,style:.init())
        try await portal.stop()
    }
}
