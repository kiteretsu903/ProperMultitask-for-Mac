import AppKit
import XCTest
@testable import MacTaskbar

final class ConcentricCapsuleTests: XCTestCase {
    // Check the rendered boundary against normals of the original Beziers,
    // rather than comparing two implementations of the new mask formula.
    func testRenderedOffsetFollowsIconNormalsAcrossSizesAndWidths() throws {
        for height in [22.4,25.6,28.8,40.0,48.0,56.0] {
            for width in [height,164.0] {
                let rect = CGRect(x: 0,y: 0,width: width,height: height)
                let ratio = 0.8 * 824.0 / 1024
                let padding = height * (1-ratio)/2
                let inner = TemplateCapsule.path(in: rect.insetBy(dx: padding,dy: padding))
                let scale = 16.0, w = Int(ceil(width*scale)), h = Int(ceil(height*scale))
                let context = try XCTUnwrap(CGContext(data: nil,width: w,height: h,bitsPerComponent: 8,bytesPerRow: w*4,
                    space: CGColorSpaceCreateDeviceRGB(),bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.scaleBy(x: scale,y: scale)
                ConcentricCapsule.draw(in: rect,artworkFraction: ratio,context: context)
                let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
                func covered(_ p: CGPoint) -> Bool {
                    let x = Int(floor(p.x*scale)), y = Int(floor(p.y*scale))
                    guard x >= 0, x < w, y >= 0, y < h else { return false }
                    return bytes[(y*w+x)*4+3] >= 128
                }
                var start = CGPoint.zero, samples = 0
                inner.applyWithBlock { element in
                    let e = element.pointee
                    if e.type == .moveToPoint || e.type == .addLineToPoint { start = e.points[0] }
                    if e.type == .addCurveToPoint {
                        let p0 = start, p1 = e.points[0], p2 = e.points[1], p3 = e.points[2]
                        for t in [0.2,0.5,0.8] {
                            let u = 1-t
                            let p = CGPoint(x: u*u*u*p0.x+3*u*u*t*p1.x+3*u*t*t*p2.x+t*t*t*p3.x,
                                            y: u*u*u*p0.y+3*u*u*t*p1.y+3*u*t*t*p2.y+t*t*t*p3.y)
                            let dx = 3*u*u*(p1.x-p0.x)+6*u*t*(p2.x-p1.x)+3*t*t*(p3.x-p2.x)
                            let dy = 3*u*u*(p1.y-p0.y)+6*u*t*(p2.y-p1.y)+3*t*t*(p3.y-p2.y)
                            let length = hypot(dx,dy)
                            func offset(_ d: Double) -> CGPoint { CGPoint(x: p.x+dy/length*d,y: p.y-dx/length*d) }
                            XCTAssertTrue(covered(offset(padding-0.18)),"inside: \(height), \(width), \(p)")
                            XCTAssertFalse(covered(offset(padding+0.18)),"outside: \(height), \(width), \(p)")
                            samples += 1
                        }
                        start = p3
                    }
                }
                XCTAssertEqual(samples,120)
            }
        }
    }

    func testEdgeToEdgeUsesReferenceContourWithoutHairlineStroke() {
        let rect = CGRect(x: 0,y: 0,width: 164,height: 32)
        let shape = ConcentricCapsule.geometry(in: rect,artworkFraction: 1)
        XCTAssertEqual(shape.padding,0)
        XCTAssertEqual(shape.path,TemplateCapsule.path(in: rect))
        XCTAssertNil(ConcentricCapsule.mask(in: rect,artworkFraction: 1).strokeColor)
    }

    @MainActor func testNativeMaterialAndTintSwitchMasksTogether() throws {
        _ = NSApplication.shared
        let view = MaterialSurface(frame: CGRect(x: 0,y: 0,width: 164,height: 32))
        let tint = view.overlay
        for fraction in [ConcentricCapsule.paddedArtworkFraction,1,ConcentricCapsule.paddedArtworkFraction] {
            view.setShape(radius: 0,concentricArtworkFraction: fraction)
            XCTAssertEqual(view.material,.menu)
            XCTAssertNotNil(view.maskImage)
            let mask = try XCTUnwrap(tint.layer?.mask as? CAShapeLayer)
            XCTAssertEqual(mask.path,ConcentricCapsule.geometry(in: view.bounds,artworkFraction: fraction).path)
            XCTAssertEqual(mask.lineWidth,32*(1-fraction),accuracy: 0.001)
        }
        view.setShape(radius: 8)
        XCTAssertNil(tint.layer?.mask)
        XCTAssertEqual(tint.layer?.cornerRadius,8)
    }
}
