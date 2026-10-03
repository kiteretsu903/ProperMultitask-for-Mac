import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

@MainActor final class ShelfSoftFocusTests: XCTestCase {
    private func wait(_ condition: () -> Bool) async throws {
        let deadline = CACurrentMediaTime()+2
        while !condition() {
            guard CACurrentMediaTime() < deadline else { XCTFail("Motion did not settle"); return }
            try await Task.sleep(for:.milliseconds(8))
        }
    }

    func testSoftFocusRetargetsSpringWithContinuousPositionAndVelocity() {
        let opening = ShelfSoftFocusMotion(from:0,to:1,velocity:0)
        let position = opening.value(at:0.12), velocity = opening.velocity(at:0.12)
        let closing = ShelfSoftFocusMotion(from:position,to:0,velocity:velocity)
        XCTAssertEqual(closing.value(at:0),position,accuracy:0.000001)
        XCTAssertEqual(closing.velocity(at:0),velocity,accuracy:0.000001)
        XCTAssertEqual(closing.value(at:closing.duration),0)
        XCTAssertEqual(ShelfSoftFocusMotion.contentOpacity(0.62),0)
        XCTAssertEqual(ShelfSoftFocusMotion.contentOpacity(1),1)
    }

    func testGlassAndNormalRememberIndependentSelections() {
        let suite = "app.mactaskbar.soft-focus."+UUID().uuidString
        let settings = Settings(suite:suite)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        settings.shelfAnimation = .genieFast
        settings.liquidGlassEnabled = true
        XCTAssertEqual(settings.shelfAnimation,.scale)
        settings.shelfAnimation = .softFocus
        XCTAssertEqual(Settings(suite:suite).shelfAnimation,.softFocus)
        settings.liquidGlassEnabled = false
        XCTAssertEqual(settings.shelfAnimation,.genieFast)
        settings.shelfAnimation = .softFocus
        settings.liquidGlassEnabled = true
        settings.shelfAnimation = .scale
        settings.liquidGlassEnabled = false
        XCTAssertEqual(settings.shelfAnimation,.softFocus)
        XCTAssertFalse(ShelfAnimation.softFocus.usesGenie)
    }

    func testNativeContentStaysUnscaledAndRestoresAfterCyclesAndReversals() async throws {
        _ = NSApplication.shared
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let screen = try XCTUnwrap(NSScreen.main)
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
            defer { try? FileManager.default.removeItem(at:directory) }
            let style = TaskbarStyle(renderingMode:mode)
            portal.configure(.init(),alignment:.center,animation:.softFocus,style:style)
            portal.start()
            let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:38,height:32)
            for cycle in 0..<3 {
                portal.toggle(at:anchor,on:screen,style:style)
                let canvas = try XCTUnwrap(portal.canvas)
                let host = try XCTUnwrap(portal.panel?.contentView as? ShelfRevealHost)
                try await wait { canvas.layer?.animation(forKey:"shelf-reveal") != nil }
                try await Task.sleep(for:.milliseconds(110))
                XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(canvas.layer?.presentation()).transform))
                XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(canvas.superview?.layer).transform))
                XCTAssertNotNil(canvas.layer?.filters?.first { ($0 as? CIFilter)?.name == "shelfRevealFocus" })
                if cycle == 1 {
                    let window = portal.panel
                    for _ in 0..<6 {
                        portal.toggle(at:anchor,on:screen,style:style)
                        try await Task.sleep(for:.milliseconds(65))
                        XCTAssertTrue(portal.panel === window)
                    }
                }
                try await wait { !portal.presentationAnimating }
                XCTAssertEqual(portal.revealProgress,1)
                XCTAssertTrue(host.keepsFlatSurface)
                XCTAssertNil(canvas.layer?.filters?.first { ($0 as? CIFilter)?.name == "shelfRevealFocus" })
                let control = canvas.settingsButton
                let point = control.convert(NSPoint(x:control.bounds.midX,y:control.bounds.midY),to:host.superview)
                XCTAssertTrue(host.hitTest(point) === control)
                portal.dismiss(.escape)
                try await wait { !portal.occupied && !portal.presentationAnimating }
                XCTAssertFalse(portal.panel?.isVisible == true)
                XCTAssertFalse(canvas.layer?.shouldRasterize ?? true)
                XCTAssertNil(canvas.layer?.filters?.first { ($0 as? CIFilter)?.name == "shelfRevealFocus" })
            }
            try await portal.stop()
        }
    }
}
