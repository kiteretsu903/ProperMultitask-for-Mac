import AppKit
import XCTest
@testable import GenieWarpMesh
@testable import MacTaskbar

final class ShelfGeniePassageTests: XCTestCase {
    func testVisiblePortionLeavesThroughEntryInsteadOfRetainingWholeMiniature() {
        let frame = CGRect(x:230,y:88,width:980,height:602)
        let entry = CGRect(x:1290,y:864,width:24,height:1)
        let middle = GeniePassage(frame:frame,entry:entry,direction:.bottom,time:0.68,pixel:0.5)
        XCTAssertLessThan(middle.point(x:0.5,y:0).y,entry.minY)
        XCTAssertGreaterThan(middle.point(x:0.5,y:1).y,entry.minY)
        XCTAssertLessThanOrEqual(middle.point(x:0.5,y:1).y,entry.minY+0.125)
        let end = GeniePassage(frame:frame,entry:entry,direction:.bottom,time:1,pixel:0.5)
        XCTAssertFalse(end.hasVisibleArea)
    }

    func testIdentityAndFiniteMonotoneGridForAllDirectionsAndOverlappingShadowPadding() {
        let frame = CGRect(x:100,y:100,width:1000,height:700)
        let entries: [(GenieDirection,CGRect)] = [
            (.bottom,CGRect(x:200,y:790,width:32,height:1)),
            (.top,CGRect(x:900,y:109,width:32,height:1)),
            (.right,CGRect(x:1090,y:200,width:1,height:32)),
            (.left,CGRect(x:109,y:600,width:1,height:32))]
        for (direction,entry) in entries {
            let vertical = direction == .bottom || direction == .top
            for step in 0..<100 {
                let passage = GeniePassage(frame:frame,entry:entry,direction:direction,time:CGFloat(step)/100,pixel:0.5)
                guard passage.hasVisibleArea else { continue }
                var previous: CGFloat = -.infinity
                for row in 0..<20 {
                    let fraction = CGFloat(row)/19
                    let point = passage.point(x:vertical ? 0.5 : fraction,y:vertical ? fraction : 0.5)
                    XCTAssertTrue(point.x.isFinite && point.y.isFinite)
                    let main = vertical ? point.y : point.x
                    XCTAssertGreaterThan(main,previous,"Fold or degenerate row: \(direction), \(step), \(row)")
                    previous = main
                    if step == 0 {
                        XCTAssertEqual(point.x,frame.minX+(vertical ? 0.5 : fraction)*frame.width,accuracy:0.00001)
                        XCTAssertEqual(point.y,frame.minY+(vertical ? fraction : 0.5)*frame.height,accuracy:0.00001)
                    }
                }
            }
        }
    }

    @MainActor func testEntryFitsActualButtonContourAtEverySizeAndOrientation() {
        for size in TaskbarSize.allCases {
            for layout in TaskbarLayout.allCases {
                for scale: CGFloat in [1,2] {
                    let side = 40*size.scale
                    let anchor = NSRect(x:200,y:50,width:side,height:side)
                    let geometry = ConcentricCapsule.geometry(in:anchor,artworkFraction:ConcentricCapsule.paddedArtworkFraction)
                    let outline = layout.isFloating ? geometry.path : TemplateCapsule.path(in:anchor)
                    let stroke = layout.isFloating ? outline.copy(strokingWithWidth:geometry.padding*2,
                        lineCap:.round,lineJoin:.round,miterLimit:10) : nil
                    func contains(_ p: CGPoint) -> Bool { outline.contains(p) || stroke?.contains(p) == true }
                    for direction: GenieDirection in [.bottom,.top,.left,.right] {
                        let target = ShelfPortal.genieTarget(anchor:anchor,direction:direction,layout:layout,backingScale:scale)
                        let vertical = direction == .bottom || direction == .top
                        let edge: CGFloat
                        switch direction {
                        case .bottom: edge = target.maxY; XCTAssertEqual(edge,anchor.maxY-0.5/scale,accuracy:0.0001)
                        case .top: edge = target.minY; XCTAssertEqual(edge,anchor.minY+0.5/scale,accuracy:0.0001)
                        case .left: edge = target.maxX; XCTAssertEqual(edge,anchor.minX+0.5/scale,accuracy:0.0001)
                        default: edge = target.minX; XCTAssertEqual(edge,anchor.maxX-0.5/scale,accuracy:0.0001)
                        }
                        let lo = vertical ? target.minX : target.minY
                        let hi = vertical ? target.maxX : target.maxY
                        func p(_ cross: CGFloat) -> CGPoint { vertical ? CGPoint(x:cross,y:edge) : CGPoint(x:edge,y:cross) }
                        XCTAssertTrue(contains(p(lo))); XCTAssertTrue(contains(p(hi)))
                        XCTAssertFalse(contains(p(lo-0.01))); XCTAssertFalse(contains(p(hi+0.01)))
                        XCTAssertGreaterThan(hi-lo,side*0.25); XCTAssertLessThan(hi-lo,side)
                        XCTAssertEqual((lo+hi)/2,vertical ? anchor.midX : anchor.midY,accuracy:0.001)
                    }
                }
            }
        }
    }

}
