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

}
