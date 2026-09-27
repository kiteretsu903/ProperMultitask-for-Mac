import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfShapeMorphTests: XCTestCase {
    func testApprovedGeometryKeepsIndependentAxisArrival() {
        XCTAssertEqual(ShelfReveal.duration,0.30,accuracy:0.001)
        let size = NSSize(width:1200,height:800)
        let seed = NSRect(x:0,y:0,width:32,height:32)
        func dimensions(at progress:Double) -> CGSize {
            let shape = ShelfReveal.outline(progress:progress,size:size,seed:seed)
            return CGSize(width:shape.rect.width*shape.scale,height:shape.rect.height*shape.scale)
        }
        let early = dimensions(at:0.424)
        XCTAssertEqual((early.width-32)/(size.width-32),0.424,accuracy:0.002)
        XCTAssertEqual((early.height-32)/(size.height-32),0.549,accuracy:0.002)
        let middle = dimensions(at:0.880)
        XCTAssertEqual((middle.width-32)/(size.width-32),0.880,accuracy:0.002)
        XCTAssertEqual(middle.height,size.height,accuracy:0.002)
        XCTAssertEqual(dimensions(at:1),size)
        for step in 0...100 {
            let t = Double(step)/100
            XCTAssertEqual(ShelfReveal.motionProgress(t,from:1,to:0),
                           ShelfReveal.motionProgress(1-t,from:0,to:1),accuracy:0.00001)
        }
        XCTAssertEqual(ShelfReveal.motionDuration(from:0,to:1),
                       ShelfReveal.motionDuration(from:1,to:0),accuracy:0.00001)
    }
    func testPhonePlaybackHasLongerAccelerationAndGentleArrival() {
        // Envelope samples from the normal-speed reference, with tolerance for
        // its 30 Hz quantization and perspective. Shape remains independently tested.
        for (seconds,expected) in [(0.05,0.25),(1.0/12,0.47),(0.15,0.84),(0.217,0.97)] {
            XCTAssertEqual(ShelfReveal.motionProgress(seconds/ShelfReveal.duration,from:0,to:1),expected,accuracy:0.025)
        }
        let values = (0...300).map { ShelfReveal.motionProgress(Double($0)/300,from:0,to:1) }
        let velocities = zip(values,values.dropFirst()).map { $1-$0 }
        XCTAssertTrue(velocities.allSatisfy { $0 >= 0 })
        let peak = velocities.indices.max { velocities[$0] < velocities[$1] }!
        XCTAssertGreaterThan(peak,40); XCTAssertLessThan(peak,120)
        XCTAssertLessThan(velocities.last!,0.0001)
        XCTAssertEqual(ShelfReveal.motionDuration(from:0,to:0.7)+ShelfReveal.motionDuration(from:0.7,to:1),ShelfReveal.duration,accuracy:0.00001)
        XCTAssertEqual(ShelfReveal.motionProgress(0,from:0.37,to:0),0.37,accuracy:0.0002)
    }
    func testEarlyContourKeepsRoundedShouldersAcrossWindowSizes() {
        for size in [NSSize(width:1200,height:800),NSSize(width:800,height:1200),
                     NSSize(width:2200,height:1400),NSSize(width:900,height:900)] {
            let seed = NSRect(x:0,y:0,width:32,height:32)
            func shape(_ time: Double) -> ShelfReveal.Outline {
                ShelfReveal.outline(progress:ShelfReveal.motionProgress(time,from:0,to:1),size:size,seed:seed)
            }
            for time in [0.05,0.10,0.20] {
                let outline = shape(time)
                let fraction = outline.radius/min(outline.rect.width,outline.rect.height)
                XCTAssertGreaterThan(fraction,0.20,"Early shoulders must not collapse into a nearly square plate")
                XCTAssertLessThan(fraction,0.35,"The source should remain a rounded card, not a circle")
            }
            var previousRoundness = CGFloat.greatestFiniteMagnitude
            for step in 0...200 {
                let outline = shape(Double(step)/200)
                let fraction = outline.radius/min(outline.rect.width,outline.rect.height)
                XCTAssertLessThanOrEqual(fraction,previousRoundness+0.00001)
                previousRoundness = fraction
            }
            let tail = shape(0.98)
            XCTAssertEqual(tail.radius*tail.scale,18,accuracy:0.15,"No corner snap when the native material returns")
            XCTAssertEqual(shape(1).radius,18,accuracy:0.00001)
        }
    }
    func testContourVelocityIsContinuousAtProfileKnots() {
        let size = NSSize(width:1200,height:800), seed = NSRect(x:0,y:0,width:32,height:32)
        func radius(_ time:Double) -> Double {
            let outline = ShelfReveal.outline(progress:time,size:size,seed:seed)
            return outline.radius*outline.scale
        }
        let epsilon = 0.0001
        for time in [0.05,0.10,0.20,0.30,0.40,0.50,0.60,0.70,0.80,0.90] {
            let before = (radius(time)-radius(time-epsilon))/epsilon
            let after = (radius(time+epsilon)-radius(time))/epsilon
            XCTAssertEqual(before,after,accuracy:12,"A profile knot must not create a visible corner jerk")
        }
    }
    func testFlattenedContentCornersFollowTheMaskAtEveryPhase() {
        let size = NSSize(width:1200,height:800)
        let seed = NSRect(x:400,y:820,width:40,height:26.7)
        let final = NSRect(origin:.zero,size:size)
        func project(_ point: CGPoint, through transform: CATransform3D) -> CGPoint {
            let w = point.x*transform.m14+point.y*transform.m24+transform.m44
            return CGPoint(x:(point.x*transform.m11+point.y*transform.m21+transform.m41)/w,
                           y:(point.x*transform.m12+point.y*transform.m22+transform.m42)/w)
        }
        for step in 0...20 {
            let p = ShelfReveal.motionProgress(Double(step)/20,from:0,to:1)
            let shape = ShelfReveal.outline(progress:p,size:size,seed:seed)
            let content = ShelfReveal.tiltedButtonTransform(progress:p,size:size,seed:seed,final:final,
                                                            flattenContent:true)
            let mask = ShelfReveal.maskTransform(progress:p,size:size,seed:seed,final:final)
            for (full,clipped) in [
                (CGPoint.zero,CGPoint.zero),
                (CGPoint(x:size.width,y:0),CGPoint(x:shape.rect.width,y:0)),
                (CGPoint(x:0,y:size.height),CGPoint(x:0,y:shape.rect.height)),
                (CGPoint(x:size.width,y:size.height),CGPoint(x:shape.rect.width,y:shape.rect.height))
            ] {
                let a = project(full,through:content), b = project(clipped,through:mask)
                XCTAssertEqual(a.x,b.x,accuracy:0.5)
                XCTAssertEqual(a.y,b.y,accuracy:0.5)
            }
        }
    }
    func testSquareOriginIndependentDimensionsAndExactDestination() {
        for size in [NSSize(width:1200,height:800),NSSize(width:800,height:1200)] {
            let seed = NSRect(x:0,y:0,width:32,height:22)
            var last = CGSize.zero
            for i in 0...100 {
                let p = Double(i)/100
                let outline = ShelfReveal.outline(progress:p,size:size,seed:seed)
                let visible = CGSize(width:outline.rect.width*outline.scale,height:outline.rect.height*outline.scale)
                XCTAssertGreaterThanOrEqual(visible.width,last.width-0.001)
                XCTAssertGreaterThanOrEqual(visible.height,last.height-0.001)
                XCTAssertLessThanOrEqual(visible.width,size.width+0.001)
                XCTAssertLessThanOrEqual(visible.height,size.height+0.001)
                XCTAssertGreaterThan(outline.radius,0)
                XCTAssertLessThanOrEqual(outline.radius,min(outline.rect.width,outline.rect.height)/2)
                if i == 0 {
                    XCTAssertEqual(visible.width,32,accuracy:0.001)
                    XCTAssertEqual(visible.height,32,accuracy:0.001)
                }
                last = visible
            }
            let mid = ShelfReveal.outline(progress:0.35,size:size,seed:seed)
            XCTAssertGreaterThan(abs(mid.rect.width/mid.rect.height-size.width/size.height),0.10)
            let end = ShelfReveal.outline(progress:1,size:size,seed:seed)
            XCTAssertEqual(end.rect,CGRect(origin:.zero,size:size)); XCTAssertEqual(end.radius,18)
            XCTAssertEqual(end.scale,1)
        }
    }
    func testShortAccelerationAndGentleArrival() {
        let values = (0...100).map { ShelfReveal.ease(Double($0)/100) }
        let velocities = zip(values,values.dropFirst()).map { $1-$0 }
        XCTAssertLessThan(velocities[0],velocities[10])
        XCTAssertGreaterThan(velocities[25],velocities[70])
        XCTAssertLessThan(velocities.last!,0.001)
        XCTAssertTrue(velocities.allSatisfy { $0 > 0 })
    }
    func testAccelerationIsVisibleAndTiltSettlesContinuously() {
        XCTAssertGreaterThan(ShelfReveal.cardOpacity(ShelfReveal.ease(0.1)),0.5)
        XCTAssertEqual(ShelfReveal.cardOpacity(ShelfReveal.ease(0.2)),1,accuracy:0.001)
        let size = NSSize(width:1000,height:720), final = NSRect(origin:.zero,size:size)
        let seed = NSRect(x:400,y:720,width:32,height:23)
        // Perspective divided by content scale isolates the changing orientation.
        func tilt(_ p:Double) -> CGFloat {
            ShelfReveal.tiltedButtonTransform(progress:p,size:size,seed:seed,final:final).m23
        }
        XCTAssertNotEqual(tilt(0.2),tilt(0.5),"Do not freeze tilt for most of the reveal")
        XCTAssertTrue(CATransform3DIsIdentity(ShelfReveal.tiltedButtonTransform(progress:1,size:size,seed:seed,final:final)))
    }
    func testGridArrivesAfterPlateAndRetracesTheSameVisibilityOnClose() {
        XCTAssertGreaterThan(ShelfReveal.cardOpacity(0.3),0.9)
        XCTAssertEqual(ShelfReveal.stagedContentOpacity(0.3),0)
        XCTAssertEqual(ShelfReveal.stagedContentOpacity(1),1)
        var last = 0.0
        for step in 0...100 {
            let time = Double(step)/100
            let opening = ShelfReveal.stagedContentOpacity(ShelfReveal.motionProgress(time,from:0,to:1))
            let closing = ShelfReveal.stagedContentOpacity(ShelfReveal.motionProgress(1-time,from:1,to:0))
            XCTAssertGreaterThanOrEqual(opening,last)
            XCTAssertEqual(opening,closing,accuracy:0.00001)
            last = opening
        }
    }
    @MainActor func testMaskLivesOutsideCacheAndReversalKeepsItsVisibleContour() async throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        canvas.style(.init(),appearance:.dark)
        let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
        let panel = NSPanel(contentRect:NSRect(x:100,y:100,width:1064,height:784),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.contentView = host; panel.orderFrontRegardless()
        defer { host.present(canvas.bounds); panel.orderOut(nil) }
        let seed = NSRect(x:400,y:720,width:32,height:23.04)
        host.animate(from:seed,to:canvas.bounds,fromOpacity:0,toOpacity:1,duration:0.6)
        XCTAssertTrue(canvas.layer!.shouldRasterize)
        XCTAssertNil(canvas.layer!.mask)
        XCTAssertTrue(canvas.superview?.superview?.layer?.mask === host.outlineMask)
        try await Task.sleep(nanoseconds:140_000_000)
        let live = try XCTUnwrap(host.outlineMask.presentation())
        let bounds = live.bounds, radius = live.cornerRadius, transform = live.transform
        host.animate(from:canvas.bounds,to:seed,fromOpacity:0.3,toOpacity:0,duration:0.3,destination:canvas.bounds)
        let group = try XCTUnwrap(host.outlineMask.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
        let animations = group.animations!.compactMap { $0 as? CAKeyframeAnimation }
        let size = try XCTUnwrap(animations.first { $0.keyPath == "bounds" }?.values?.first as? NSValue).rectValue
        let corner = try XCTUnwrap(animations.first { $0.keyPath == "cornerRadius" }?.values?.first as? NSNumber).doubleValue
        let pose = try XCTUnwrap(animations.first { $0.keyPath == "transform" }?.values?.first as? NSValue).caTransform3DValue
        XCTAssertEqual(size.width,bounds.width,accuracy:0.5); XCTAssertEqual(size.height,bounds.height,accuracy:0.5)
        XCTAssertEqual(corner,radius,accuracy:0.5); XCTAssertEqual(pose.m44,transform.m44,accuracy:0.003)
        XCTAssertTrue(animations.allSatisfy { $0.keyPath != "path" })
        host.present(canvas.bounds)
        XCTAssertNil(canvas.superview?.superview?.layer?.mask)
        XCTAssertFalse(canvas.layer!.shouldRasterize)
        host.animate(from:canvas.bounds,to:canvas.bounds,fromOpacity:0,toOpacity:1,duration:0.1,reduced:true)
        XCTAssertNil(canvas.superview?.superview?.layer?.mask)
    }
}
