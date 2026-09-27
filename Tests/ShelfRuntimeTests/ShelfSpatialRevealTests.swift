import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfSpatialRevealTests: XCTestCase {
    func testDepthProjectsInsideCanvasAndSettlesWithoutOvershoot() {
        let size = NSSize(width:1200,height:800)
        func project(_ point: CGPoint, _ t: CATransform3D) -> CGPoint {
            let w = point.x*t.m14+point.y*t.m24+t.m44
            return CGPoint(x:(point.x*t.m11+point.y*t.m21+t.m41)/w,y:(point.x*t.m12+point.y*t.m22+t.m42)/w)
        }
        for foreground in [false,true] {
            var previousWidth = 0.0
            for step in 0...100 {
                let p = ShelfReveal.ease(Double(step)/100)
                let transform = ShelfReveal.spatialTransform(progress:p,size:size,foreground:foreground)
                let left = project(CGPoint(x:0,y:400),transform), right = project(CGPoint(x:1200,y:400),transform)
                XCTAssertGreaterThanOrEqual(right.x-left.x,previousWidth-0.001)
                XCTAssertLessThanOrEqual(right.x-left.x,1200.001)
                previousWidth = right.x-left.x
                for point in [CGPoint.zero,CGPoint(x:1200,y:0),CGPoint(x:0,y:800),CGPoint(x:1200,y:800)] {
                    let visible = project(point,transform)
                    XCTAssertGreaterThanOrEqual(visible.x,-1); XCTAssertLessThanOrEqual(visible.x,1201)
                    XCTAssertGreaterThanOrEqual(visible.y,-1); XCTAssertLessThanOrEqual(visible.y,801)
                }
            }
            XCTAssertTrue(CATransform3DIsIdentity(ShelfReveal.spatialTransform(progress:1,size:size,foreground:foreground)))
        }
    }
    func testButtonOriginTravelsInsideEnvelopeAndSettlesExactly() {
        let size = NSSize(width:1200,height:800), final = NSRect(x:0,y:0,width:1200,height:800)
        for seed in [NSRect(x:20,y:820,width:40,height:26.6667),NSRect(x:1140,y:820,width:40,height:26.6667)] {
            let envelope = final.union(seed).insetBy(dx:-32,dy:-32)
            for foreground in [false,true] {
                func project(_ point: CGPoint, _ p: Double) -> CGPoint {
                    let t = ShelfReveal.buttonTransform(progress:p,size:size,seed:seed,final:final,foreground:foreground)
                    let w = point.x*t.m14+point.y*t.m24+t.m44
                    return CGPoint(x:(point.x*t.m11+point.y*t.m21+t.m41)/w,y:(point.x*t.m12+point.y*t.m22+t.m42)/w)
                }
                let start = project(CGPoint(x:600,y:400),0)
                XCTAssertEqual(start.x,seed.midX,accuracy:1)
                XCTAssertEqual(start.y,seed.midY,accuracy:1)
                var distance = CGFloat.greatestFiniteMagnitude
                for step in 0...100 {
                    let p = ShelfReveal.ease(Double(step)/100)
                    let center = project(CGPoint(x:600,y:400),p)
                    let nextDistance = hypot(center.x-600,center.y-400)
                    XCTAssertLessThanOrEqual(nextDistance,distance+0.01); distance = nextDistance
                    for corner in [CGPoint.zero,CGPoint(x:1200,y:0),CGPoint(x:0,y:800),CGPoint(x:1200,y:800)] {
                        XCTAssertTrue(envelope.contains(project(corner,p)))
                    }
                }
                XCTAssertTrue(CATransform3DIsIdentity(ShelfReveal.buttonTransform(progress:1,size:size,seed:seed,final:final,foreground:foreground)))
                let quarter = project(CGPoint(x:600,y:400),ShelfReveal.ease(0.25))
                // Leave visible travel after the first quarter of the duration;
                // compounded easing previously completed over 80 percent here.
                let remainingTravel = hypot(quarter.x-600,quarter.y-400)/hypot(seed.midX-600,seed.midY-400)
                XCTAssertGreaterThan(remainingTravel,0.35)
                XCTAssertLessThan(remainingTravel,0.60)
            }
        }
    }
    func testTiltedButtonOriginStaysInsideEnvelopeAndSettlesExactly() {
        let size = NSSize(width:1200,height:800), final = NSRect(x:0,y:0,width:1200,height:800)
        for seed in [NSRect(x:20,y:820,width:40,height:26.6667),NSRect(x:1140,y:820,width:40,height:26.6667)] {
            let envelope = final.union(seed).insetBy(dx:-32,dy:-32)
            do {
                func project(_ point: CGPoint, _ p: Double) -> CGPoint {
                    let t = ShelfReveal.tiltedButtonTransform(progress:p,size:size,seed:seed,final:final)
                    let w = point.x*t.m14+point.y*t.m24+t.m44
                    return CGPoint(x:(point.x*t.m11+point.y*t.m21+t.m41)/w,y:(point.x*t.m12+point.y*t.m22+t.m42)/w)
                }
                let start = project(CGPoint(x:600,y:400),0)
                XCTAssertEqual(start.x,seed.midX,accuracy:1)
                XCTAssertEqual(start.y,seed.midY,accuracy:1)
                var distance = CGFloat.greatestFiniteMagnitude
                for step in 0...100 {
                    let p = ShelfReveal.ease(Double(step)/100)
                    let center = project(CGPoint(x:600,y:400),p)
                    let nextDistance = hypot(center.x-600,center.y-400)
                    XCTAssertLessThanOrEqual(nextDistance,distance+0.01); distance = nextDistance
                    let r = ShelfReveal.outline(progress:p,size:size,seed:seed).rect
                    for corner in [CGPoint(x:r.minX,y:r.minY),CGPoint(x:r.maxX,y:r.minY),CGPoint(x:r.minX,y:r.maxY),CGPoint(x:r.maxX,y:r.maxY)] {
                        XCTAssertTrue(envelope.contains(project(corner,p)))
                    }
                }
                XCTAssertTrue(CATransform3DIsIdentity(ShelfReveal.tiltedButtonTransform(progress:1,size:size,seed:seed,final:final)))
                let quarter = project(CGPoint(x:600,y:400),ShelfReveal.ease(0.25))
                // Leave visible travel after the first quarter of the duration;
                // compounded easing previously completed over 80 percent here.
                let remainingTravel = hypot(quarter.x-600,quarter.y-400)/hypot(seed.midX-600,seed.midY-400)
                XCTAssertGreaterThan(remainingTravel,0.35)
                XCTAssertLessThan(remainingTravel,0.60)
            }
        }
    }
    @MainActor func testSpatialReversalPreservesLiveDepthFocusAndShadowThenRestoresInput() async throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
        host.revealStyle = .buttonSpatial
        let panel = NSPanel(contentRect:NSRect(x:100,y:100,width:1064,height:784),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.hasShadow = false; panel.contentView = host; panel.orderFrontRegardless()
        defer { host.present(canvas.bounds); panel.orderOut(nil) }
        canvas.style(.init(),appearance:.dark); host.present(canvas.bounds)
        let seed = NSRect(x:400,y:720,width:32,height:23.04)
        host.animate(from:seed,to:canvas.bounds,fromOpacity:0,toOpacity:1,duration:0.6)
        XCTAssertTrue(canvas.layerUsesCoreImageFilters)
        XCTAssertNil(host.hitTest(NSPoint(x:500,y:300)))
        try await Task.sleep(nanoseconds:140_000_000)
        let content = try XCTUnwrap(canvas.layer?.presentation())
        let blur = try XCTUnwrap(content.value(forKeyPath:ShelfRevealHost.focusPath) as? NSNumber).doubleValue
        XCTAssertGreaterThan(blur,0); XCTAssertLessThan(blur,9)
        let plate = try XCTUnwrap(host.subviews.first(where:{ $0 is MaterialSurface })?.layer?.presentation())
        let shadow = try XCTUnwrap(host.softShadow.presentation())
        XCTAssertEqual(shadow.transform.m44,plate.transform.m44,accuracy:0.003)
        XCTAssertEqual(shadow.opacity,plate.opacity,accuracy:0.02)
        XCTAssertNotEqual(content.transform.m44,plate.transform.m44)
        let transform = content.transform
        host.animate(from:seed,to:seed,fromOpacity:0.6,toOpacity:0,duration:0.3,destination:canvas.bounds)
        let group = try XCTUnwrap(canvas.layer?.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
        let motion = try XCTUnwrap(group.animations?.first(where:{ ($0 as? CAKeyframeAnimation)?.keyPath == "transform" }) as? CAKeyframeAnimation)
        let first = try XCTUnwrap(motion.values?.first as? NSValue).caTransform3DValue
        XCTAssertEqual(first.m44,transform.m44,accuracy:0.003)
        let focus = try XCTUnwrap(group.animations?.first(where:{ ($0 as? CAKeyframeAnimation)?.keyPath == ShelfRevealHost.focusPath }) as? CAKeyframeAnimation)
        XCTAssertEqual((focus.values?.first as? NSNumber)?.doubleValue ?? -1,blur,accuracy:0.1)
        host.present(canvas.bounds)
        XCTAssertTrue(CATransform3DIsIdentity(canvas.layer!.transform))
        XCTAssertFalse(canvas.layerUsesCoreImageFilters)
        XCTAssertTrue(canvas.layer!.filters?.isEmpty ?? true)
        XCTAssertNil(canvas.layer!.mask)
        XCTAssertEqual(canvas.material.layer?.opacity,1)
        XCTAssertEqual(host.subviews.count,1)
        canvas.layoutSubtreeIfNeeded()
        let point = canvas.convert(NSPoint(x:canvas.settingsButton.frame.midX,y:canvas.settingsButton.frame.midY),to:host.superview)
        XCTAssertTrue(host.hitTest(point) === canvas.settingsButton)
    }
    @MainActor func testCompositorTiltStagesPlateAndContentAndRestoresMaterialAfterReversal() async throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
        let panel = NSPanel(contentRect:NSRect(x:100,y:100,width:1064,height:784),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.hasShadow = false; panel.contentView = host; panel.orderFrontRegardless()
        defer { host.present(canvas.bounds); panel.orderOut(nil) }
        canvas.style(.init(),appearance:.dark); host.present(canvas.bounds)
        let seed = NSRect(x:400,y:720,width:32,height:23.04)
        host.animate(from:seed,to:canvas.bounds,fromOpacity:0,toOpacity:1,duration:0.6)
        XCTAssertFalse(canvas.layerUsesCoreImageFilters)
        XCTAssertEqual(host.subviews.count,1)
        XCTAssertEqual(canvas.material.layer?.opacity,0)
        XCTAssertEqual(canvas.superview?.subviews.filter { $0 is MaterialSurface }.count,1)
        let movingPlate = try XCTUnwrap(canvas.superview?.subviews.first(where:{ $0 is MaterialSurface }) as? MaterialSurface)
        XCTAssertTrue(movingPlate.backdropVisible)
        XCTAssertFalse(movingPlate.layer?.shouldRasterize ?? true)
        XCTAssertLessThan(movingPlate.layer?.zPosition ?? 0,canvas.layer?.zPosition ?? 0)
        XCTAssertTrue(canvas.layer?.filters?.isEmpty ?? true)
        XCTAssertEqual(canvas.material.alphaValue,1)
        XCTAssertTrue(canvas.material.isHidden)
        XCTAssertNil(host.hitTest(NSPoint(x:500,y:300)))
        try await Task.sleep(nanoseconds:140_000_000)
        let content = try XCTUnwrap(canvas.layer?.presentation())
        let plane = try XCTUnwrap(canvas.superview?.layer?.presentation())
        let plate = try XCTUnwrap(canvas.superview?.subviews.first(where:{ $0 is MaterialSurface })?.layer?.presentation())
        let shadow = try XCTUnwrap(host.softShadow.presentation())
        XCTAssertTrue(CATransform3DIsAffine(shadow.transform))
        XCTAssertNotNil(shadow.shadowPath)
        XCTAssertEqual(shadow.opacity,plate.opacity,accuracy:0.02)
        XCTAssertLessThan(content.opacity,plate.opacity)
        XCTAssertNotEqual(plane.transform.m23,0)
        XCTAssertTrue(CATransform3DIsIdentity(content.transform))
        XCTAssertTrue(CATransform3DIsIdentity(plate.transform))
        XCTAssertNotEqual(plane.transform.m14,0)
        let transform = plane.transform
        host.animate(from:seed,to:seed,fromOpacity:0.6,toOpacity:0,duration:0.3,destination:canvas.bounds)
        let group = try XCTUnwrap(canvas.superview?.layer?.animation(forKey:"shelf-reveal") as? CAAnimationGroup)
        let motion = try XCTUnwrap(group.animations?.first(where:{ ($0 as? CAKeyframeAnimation)?.keyPath == "transform" }) as? CAKeyframeAnimation)
        let first = try XCTUnwrap(motion.values?.first as? NSValue).caTransform3DValue
        XCTAssertEqual(first.m44,transform.m44,accuracy:0.003)
        XCTAssertFalse(group.animations?.contains(where:{ ($0 as? CAKeyframeAnimation)?.keyPath?.hasPrefix("filters.") == true }) ?? true)
        host.present(canvas.bounds)
        XCTAssertTrue(CATransform3DIsIdentity(canvas.layer!.transform))
        XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(canvas.superview?.layer).transform))
        XCTAssertFalse(canvas.layerUsesCoreImageFilters)
        XCTAssertTrue(canvas.layer!.filters?.isEmpty ?? true)
        XCTAssertNil(canvas.layer!.mask)
        XCTAssertEqual(canvas.material.alphaValue,1)
        XCTAssertEqual(canvas.material.layer?.opacity,1)
        XCTAssertFalse(canvas.material.isHidden)
        XCTAssertEqual(host.subviews.count,1)
        XCTAssertFalse(canvas.superview?.subviews.contains(where:{ $0 is MaterialSurface }) ?? true)
        canvas.layoutSubtreeIfNeeded()
        let point = canvas.convert(NSPoint(x:canvas.settingsButton.frame.midX,y:canvas.settingsButton.frame.midY),to:host.superview)
        XCTAssertTrue(host.hitTest(point) === canvas.settingsButton)
    }
    @MainActor func testReducedMotionBypassesPerspectiveAndFocus() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let host = ShelfRevealHost(canvas:canvas)
        host.animate(from:canvas.bounds,to:canvas.bounds,fromOpacity:0,toOpacity:1,duration:0.1,reduced:true)
        XCTAssertFalse(canvas.layerUsesCoreImageFilters)
        XCTAssertTrue(CATransform3DIsIdentity(canvas.layer!.transform))
        XCTAssertEqual(host.subviews.count,1)
        host.present(canvas.bounds)
    }
}


extension ShelfSpatialRevealTests {
    @MainActor func testSurfaceRasterCacheRestoresAtReversalCancellationAndReducedMotion() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
        let surface = canvas.layer!
        surface.rasterizationScale = 1.5
        let seed = NSRect(x:400,y:720,width:32,height:23.04)
        host.animate(from:seed,to:canvas.bounds,fromOpacity:0,toOpacity:1,duration:0.3)
        XCTAssertTrue(surface.shouldRasterize)
        XCTAssertFalse(canvas.scroll.layer!.shouldRasterize)
        XCTAssertFalse(canvas.material.layer?.shouldRasterize ?? false)
        host.animate(from:canvas.bounds,to:seed,fromOpacity:0.6,toOpacity:0,duration:0.2,destination:canvas.bounds)
        XCTAssertTrue(surface.shouldRasterize)
        host.present(canvas.bounds)
        XCTAssertFalse(surface.shouldRasterize)
        XCTAssertEqual(surface.rasterizationScale,1.5)
        host.animate(from:seed,to:canvas.bounds,fromOpacity:0,toOpacity:1,duration:0.1,reduced:true)
        XCTAssertFalse(surface.shouldRasterize)
        host.cancelReveal()
        surface.shouldRasterize = true
        host.animate(from:seed,to:canvas.bounds,fromOpacity:0,toOpacity:1,duration:0.3)
        host.cancelReveal()
        XCTAssertTrue(surface.shouldRasterize)
        XCTAssertEqual(surface.rasterizationScale,1.5)
    }
    func testSixtyHzTravelDoesNotSpendMostOfItsDurationAtRest() {
        let poses = (0...19).map { ShelfReveal.ease(Double($0)/19) }
        let largestStep = zip(poses,poses.dropFirst()).map { $1-$0 }.max()!
        XCTAssertLessThan(largestStep,0.145)
        XCTAssertLessThan(ShelfReveal.ease(0.5),0.90)
        XCTAssertGreaterThan(ShelfReveal.ease(0.8),0.95)
        XCTAssertEqual(poses.first,0)
        XCTAssertEqual(poses.last,1)
    }
}


extension ShelfSpatialRevealTests {
    func testReadableCardRetainsPerspectiveAndBecomesOpaqueBeforeSettling() {
        let size = NSSize(width:1200,height:800)
        let matrix = ShelfReveal.tiltedButtonTransform(progress:0.75,size:size,seed:NSRect(x:100,y:820,width:32,height:21.3333),final:NSRect(origin:.zero,size:size))
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let w = x*matrix.m14+y*matrix.m24+matrix.m44
            return CGPoint(x:(x*matrix.m11+y*matrix.m21+matrix.m41)/w,y:(x*matrix.m12+y*matrix.m22+matrix.m42)/w)
        }
        let top = hypot(point(1200,0).x-point(0,0).x,point(1200,0).y-point(0,0).y)
        let bottom = hypot(point(1200,800).x-point(0,800).x,point(1200,800).y-point(0,800).y)
        let taper = abs(top-bottom)/max(top,bottom)
        XCTAssertGreaterThan(taper,0.07)
        XCTAssertLessThan(taper,0.20)
        XCTAssertEqual(ShelfReveal.cardOpacity(0),0)
        XCTAssertEqual(ShelfReveal.cardOpacity(0.6),1)
        XCTAssertTrue(CATransform3DIsIdentity(ShelfReveal.tiltedButtonTransform(progress:1,size:size,seed:.zero,final:NSRect(origin:.zero,size:size))))
    }
}
