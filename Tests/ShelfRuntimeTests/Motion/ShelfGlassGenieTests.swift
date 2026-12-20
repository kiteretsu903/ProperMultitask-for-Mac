import AppKit
import XCTest
@testable import MacTaskbar
@testable import GenieWarpMesh

@MainActor final class ShelfGlassGenieTests: XCTestCase {

    func testOffCenterGenieOpensWithoutPullingTheRightEdgeBackIn() {
        let source = CGRect(x:8,y:10,width:1064,height:784)
        let target = ShelfPortal.genieTarget(anchor:CGRect(x:226,y:12,width:58,height:22),
                                            direction:.bottom,backingScale:2)
        let corrected = GenieEffect().computeCorrectedFrame(sourceFrame:source,targetFrame:target,direction:.bottom)
        let trajectory = GenieLayerTrajectory(source:source,viewport:CGRect(x:0,y:0,width:1080,height:860),
            target:target,direction:.bottom,corrected:corrected,pixel:0.5,easing:.easeInOutQuart)
        let body = CGRect(origin:.zero,size:source.size).insetBy(dx:32,dy:32)
        let outline = CGPath(roundedRect:body,cornerWidth:18,cornerHeight:18,transform:nil)
        for glass in [false,true] {
            // Track the same screen scanlines as the panel passes through the neck.
            var furthest = [Int:CGFloat]()
            for frame in 8...16 {
                let p = 1-Double(frame)/30
                let mesh = trajectory.points(at:p)
                let path = glass
                    ? trajectory.nativeMaterialOutline(outline,at:p,mesh:mesh)
                    : trajectory.materialOutline(mesh:mesh,inset:32,radius:18)
                for y in stride(from:630,through:790,by:20) {
                    var lo = target.midX, hi = source.maxX
                    XCTAssertTrue(path.contains(CGPoint(x:lo,y:CGFloat(y))))
                    while hi-lo > 0.05 {
                        let mid = (lo+hi)/2
                        if path.contains(CGPoint(x:mid,y:CGFloat(y))) { lo = mid } else { hi = mid }
                    }
                    XCTAssertGreaterThanOrEqual(lo+trajectory.pixel,furthest[y] ?? lo)
                    furthest[y] = max(lo,furthest[y] ?? lo)
                }
            }
        }
    }

    func testLiveReversalUsesSubmittedPoseAndCancelsOldCompletion() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let engine = GenieLayerEffect(), layer = CALayer()
        var completed = 0, callbacks = 0
        let outline = CGPath(roundedRect:CGRect(x:32,y:32,width:600,height:400),cornerWidth:18,cornerHeight:18,transform:nil)
        XCTAssertTrue(engine.play(layer:layer,source:CGRect(x:100,y:100,width:664,height:464),viewport:CGRect(x:0,y:0,width:1000,height:800),target:CGRect(x:400,y:40,width:46,height:0.25),direction:.bottom,opening:true,screen:screen,liveMaterial:{ map, _ in
            callbacks += 1
            XCTAssertTrue(map(outline).boundingBoxOfPath.width.isFinite)
        }) { completed += 100 })
        try await Task.sleep(for:.milliseconds(160))
        let pose = engine.progress
        XCTAssertTrue(engine.reverse(opening:false) { completed += 1 })
        XCTAssertEqual(engine.progress,pose,accuracy:0.000001)
        try await Task.sleep(for:.milliseconds(700))
        XCTAssertFalse(engine.isAnimating); XCTAssertEqual(completed,1)
        XCTAssertGreaterThan(callbacks,2)
        engine.cancel()
    }

    func testNonLiveGenieSubmissionThinsKeyframesWithinOnePixelTolerance() throws {
        _ = NSApplication.shared
        let source = CGRect(x: 300, y: 120, width: 1000, height: 720)
        let target = CGRect(x: 780, y: 12, width: 32, height: 32)
        let viewport = source.union(target).insetBy(dx: -2, dy: -2)
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 900),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        let hostView = NSView(frame: NSRect(origin: .zero, size: viewport.size))
        hostView.wantsLayer = true
        window.contentView = hostView
        window.orderFront(nil)
        let layer = CALayer()
        let mask = CAShapeLayer()
        layer.mask = mask
        hostView.layer?.addSublayer(layer)
        let engine = GenieLayerEffect()
        defer { engine.cancel(); window.orderOut(nil); window.contentView = nil }

        XCTAssertTrue(engine.play(layer: layer, source: source, viewport: viewport, target: target,
                                  direction: .bottom, opening: true, duration: 0.5, timing: .standard,
                                  backingScale: 2, backdropMask: mask, screen: nil) {})
        XCTAssertLessThanOrEqual(engine.keyframeCount, 75)
        XCTAssertGreaterThan(engine.keyframeCount, 4)

        let maskAnim = try XCTUnwrap(mask.animation(forKey: "genie-layer-mesh") as? CAKeyframeAnimation)
        let keyTimes = try XCTUnwrap(maskAnim.keyTimes as? [Double])
        XCTAssertEqual(keyTimes.count, engine.keyframeCount)
        XCTAssertEqual(try XCTUnwrap(keyTimes.first), 0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(keyTimes.last), 1, accuracy: 1e-9)

        let reference = GenieEffect()
        let direction = GenieDirection.bottom.resolved(from: source, to: target)
        let corrected = reference.computeCorrectedFrame(sourceFrame: source, targetFrame: target, direction: direction)
        let trajectory = GenieLayerTrajectory(source: source, viewport: viewport, target: target,
                                              direction: direction, corrected: corrected, pixel: 0.5,
                                              easing: reference.easingType, timing: .standard)
        let keyMeshes = keyTimes.map { trajectory.points(at: 1 - $0) }
        var maxPixelError: CGFloat = 0
        var segment = 0
        for s in 0...120 {
            let t = Double(s) / 120.0
            while segment + 1 < keyTimes.count - 1 && keyTimes[segment + 1] < t {
                segment += 1
            }
            let t0 = keyTimes[segment], t1 = keyTimes[segment + 1]
            let alpha = t1 > t0 ? CGFloat((t - t0) / (t1 - t0)) : 0
            let exact = trajectory.points(at: 1 - t)
            let a = keyMeshes[segment], b = keyMeshes[segment + 1]
            for v in exact.indices {
                let ix = a[v].x + (b[v].x - a[v].x) * alpha
                let iy = a[v].y + (b[v].y - a[v].y) * alpha
                let err = hypot((exact[v].x - ix) * viewport.width, (exact[v].y - iy) * viewport.height)
                maxPixelError = max(maxPixelError, err)
            }
        }
        XCTAssertLessThanOrEqual(maxPixelError, trajectory.pixel + 1e-5)
    }

}
