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
        XCTAssertEqual(ShelfSoftFocusMotion.contentOpacity(0.60),0)
        XCTAssertEqual(ShelfSoftFocusMotion.contentOpacity(1),1)
    }

    func testFastRedistributesSpeedAndKeepsRetargetVelocity() {
        let normal = ShelfSoftFocusMotion(from:0,to:1,velocity:0)
        let fast = ShelfSoftFocusMotion(from:0,to:1,velocity:0,fast:true)
        XCTAssertEqual(normal.duration/fast.duration,1.3,accuracy:0.000001)
        // A simple 1.3x time scale would be equal at every normalized time.
        XCTAssertLessThan(fast.value(at:fast.duration*0.2),normal.value(at:normal.duration*0.2))
        XCTAssertGreaterThan(fast.value(at:fast.duration*0.7),normal.value(at:normal.duration*0.7))
        for t in [0.04,0.12,0.25] {
            let reversed = ShelfSoftFocusMotion(from:fast.value(at:t),to:0,velocity:fast.velocity(at:t),fast:true)
            XCTAssertEqual(reversed.value(at:0),fast.value(at:t),accuracy:0.000001)
            XCTAssertEqual(reversed.velocity(at:0),fast.velocity(at:t),accuracy:0.000001)
            XCTAssertEqual(reversed.value(at:reversed.duration),0)
        }
        XCTAssertEqual(fast.contentOpacity(0.60),0)
        XCTAssertEqual(fast.contentOpacity(0.99),1,accuracy:0.000001)
    }

    func testStandardClockInheritsPreviousFastForSuppliedVelocity() {
        // Frozen Fast equations from 52b536c: promotion must preserve the entire
        // trajectory, not just its nominal duration or the settings label.
        for (from,to,velocity) in [(0.0,1.0,0.0),(1,0,0),(0.35,0,2.5),(0.8,1,-1.4)] {
            let motion = ShelfSoftFocusMotion(from:from,to:to,velocity:velocity)
            let spring = ShelfSoftFocusMotion.spring
            let settling = max(0.12,spring.settlingDuration(target:to-from,initialVelocity:velocity,epsilon:0.0005))
            let duration = settling/1.3
            XCTAssertEqual(motion.duration,duration)
            for index in 0...100 {
                let u = Double(index)/100, time = u*duration
                let normalized = min(1,max(0,time/duration)), amount = 1-1/1.3
                let angle = 2*Double.pi*normalized
                let clock = settling*(normalized-amount*sin(angle)/(2*Double.pi))
                let rate = 1.3*(1-amount*cos(angle))
                let value = time >= duration ? to : from+spring.value(target:to-from,initialVelocity:velocity,time:clock)
                let speed = time >= duration ? 0 : spring.velocity(target:to-from,initialVelocity:velocity,time:clock)*rate
                XCTAssertEqual(motion.value(at:time),value)
                XCTAssertEqual(motion.velocity(at:time),speed)
                let opacity = min(1,max(0,(u-0.60)/0.39))
                XCTAssertEqual(motion.contentOpacity(u),opacity*opacity*(3-2*opacity))
            }
        }
    }

    func testFreshTapMovesOnFirstFramesWithoutKickingReversals() {
        let standard = ShelfSoftFocusMotion(from:0,to:1)
        let fast = ShelfSoftFocusMotion(from:0,to:1,fast:true)
        XCTAssertEqual(standard.duration/fast.duration,1.3,accuracy:0.000001)
        for motion in [standard,fast] {
            let stationary = ShelfSoftFocusMotion(from:0,to:1,velocity:0,fast:motion.fast)
            XCTAssertEqual(motion.value(at:0),0,"The opening must not jump to an advanced pose")
            XCTAssertGreaterThan(motion.value(at:1.0/60),0.05,"First-frame travel must visibly respond to the tap")
            XCTAssertGreaterThan(motion.value(at:1.0/60),stationary.value(at:1.0/60)*3)
            let t = 0.08
            let reversal = ShelfSoftFocusMotion(from:motion.value(at:t),to:0,velocity:motion.velocity(at:t),fast:motion.fast)
            XCTAssertEqual(reversal.value(at:0),motion.value(at:t),accuracy:0.000001)
            XCTAssertEqual(reversal.velocity(at:0),motion.velocity(at:t),accuracy:0.000001)
            XCTAssertEqual(ShelfSoftFocusMotion(from:0,to:1,velocity:0,fast:motion.fast).velocity,0,
                "A supplied reversal velocity, including zero, must never be replaced")
            XCTAssertEqual(ShelfSoftFocusMotion(from:1,to:0,fast:motion.fast).velocity,0,
                "Ordinary close retains its gentle start")
        }
    }

    func testGlassAndNormalRememberIndependentSelections() {
        let suite = "app.mactaskbar.soft-focus."+UUID().uuidString
        let settings = Settings(suite:suite)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        settings.shelfAnimation = .genieFast
        settings.liquidGlassEnabled = true
        XCTAssertEqual(settings.shelfAnimation,.softFocusFast)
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
        for (mode,animation) in [SurfaceRenderingMode.normal,.liquidGlass].flatMap({ mode in
            [ShelfAnimation.softFocus,.softFocusFast].map { (mode,$0) }
        }) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
            defer { try? FileManager.default.removeItem(at:directory) }
            let style = TaskbarStyle(renderingMode:mode)
            portal.configure(.init(),alignment:.center,animation:animation,style:style)
            portal.start()
            let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+6,width:38,height:32)
            for cycle in 0..<3 {
                portal.toggle(at:anchor,on:screen,style:style)
                let canvas = try XCTUnwrap(portal.canvas)
                let host = try XCTUnwrap(portal.panel?.contentView as? ShelfRevealHost)
                XCTAssertGreaterThan(host.softFocusMotion.value(at:1.0/60),0.05,
                    "The real Portal opening must use the responsive fresh-tap trajectory")
                try await wait { canvas.layer?.animation(forKey:"shelf-reveal") != nil }
                try await Task.sleep(for:.milliseconds(110))
                XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(canvas.layer?.presentation()).transform))
                XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(canvas.superview?.layer).transform))
                XCTAssertNotNil(canvas.layer?.filters?.first { ($0 as? CIFilter)?.name == "shelfRevealFocus" })
                XCTAssertFalse(canvas.layer?.shouldRasterize ?? true,
                    "Soft Focus must not cache an opaque cold-frame background over its live material")
                XCTAssertNil(canvas.superview?.superview?.layer?.mask,"Native material must not be clipped during motion")
                let mask = try XCTUnwrap(canvas.layer?.mask)
                XCTAssertTrue(mask === host.outlineMask)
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
                XCTAssertTrue(canvas.layer?.mask === mask,"Content mask must survive the final frame")
                XCTAssertNil(canvas.superview?.superview?.layer?.mask,"Material clipping must not change at handoff")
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
