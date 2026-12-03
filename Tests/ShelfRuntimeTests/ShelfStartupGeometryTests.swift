import AppKit
import TaskbarCore
import XCTest
@testable import MacTaskbar

final class ShelfStartupGeometryTests: XCTestCase {
    @MainActor func testFirstButtonOpeningAfterHiddenPreparationKeepsCanvasInDestination() async throws {
        _ = NSApplication.shared
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { throw XCTSkip("Translated gesture preparation requires Reduce Motion off") }
        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = NSRect(x:screen.visibleFrame.minX+40,y:screen.visibleFrame.minY+4,width:60,height:22.4)
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            for animation in [ShelfAnimation.scale,.softFocusFast,.genie,.genieFast] {
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let portal = ShelfPortal(directory:directory,usesGenie:true,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
                let style = TaskbarStyle(renderingMode:mode)
                portal.configure(.init(),alignment:.center,animation:animation,style:style)
                defer { portal.dismiss(.settings); try? FileManager.default.removeItem(at:directory) }
                portal.start()
                for _ in 0..<200 where !portal.categoryControlsReady { try await Task.sleep(for:.milliseconds(5)) }
                portal.prepareGesturePresentation(target:{ (anchor,screen) })
                try await Task.sleep(for:.milliseconds(100))
                let prepared = try XCTUnwrap(portal.panel)
                XCTAssertFalse(prepared.isVisible)
                XCTAssertNotEqual(prepared.contentView?.bounds.origin,NSPoint(x:-ShelfReveal.shadowInset,y:-ShelfReveal.shadowInset),"The regression must exercise a translated hidden envelope")
                for opening in 0..<2 {
                    portal.toggle(at:anchor,on:screen,style:style)
                    try await Task.sleep(for:.milliseconds(600))
                    let panel = try XCTUnwrap(portal.panel), canvas = try XCTUnwrap(portal.canvas)
                    let destination = ShelfPortal.frame(anchor:anchor,visible:screen.visibleFrame)
                    let actual = panel.convertToScreen(canvas.convert(canvas.bounds,to:nil))
                    XCTAssertFalse(portal.presentationAnimating, "Opening \(opening), \(mode), \(animation)")
                    XCTAssertEqual(actual.minX,destination.minX,accuracy:0.5)
                    XCTAssertEqual(actual.minY,destination.minY,accuracy:0.5)
                    XCTAssertEqual(actual.size.width,destination.size.width,accuracy:0.5)
                    XCTAssertEqual(actual.size.height,destination.size.height,accuracy:0.5)
                    portal.dismiss(.escape)
                    try await Task.sleep(for:.milliseconds(500))
                }
                try await portal.stop()
            }
        }
    }
}
