import XCTest
@testable import TaskbarCore

final class PreviewLayoutTests: XCTestCase {
    func testAspectWidthsAndEqualHeights() {
        let layout = PreviewLayout(windowSizes: [CGSize(width: 600,height: 900),CGSize(width: 1600,height: 900)],height: 180,availableWidth: 1440,availableHeight: 800)
        XCTAssertEqual(layout.imageHeight,180)
        XCTAssertEqual(layout.frames[0].width-16,120,"Portrait content should fill the preview width at its original aspect ratio")
        XCTAssertLessThan(layout.frames[0].width,layout.frames[1].width)
        XCTAssertEqual(layout.frames[0].height,layout.frames[1].height)
        XCTAssertEqual(layout.frames[0].minY,layout.frames[1].minY)
        XCTAssertEqual(layout.frames[1].minX-layout.frames[0].maxX,8)
    }
    func testWrappingAndExtremeAspectRatiosStayWithinDisplay() {
        let sizes = [CGSize(width: 10000,height: 100),CGSize(width: 400,height: 900),CGSize(width: 900,height: 600),CGSize.zero]
        let layout = PreviewLayout(windowSizes: sizes,height: 320,availableWidth: 800,availableHeight: 500)
        XCTAssertEqual(layout.frames.count,4)
        XCTAssertLessThanOrEqual(layout.size.width,800)
        XCTAssertGreaterThan(layout.frames[0].minY,layout.frames[1].minY)
        XCTAssertTrue(layout.frames.allSatisfy { $0.width >= PreviewLayout.minimumCardWidth && $0.maxX <= layout.size.width-8 && $0.minY >= 4 })
        for (i,a) in layout.frames.enumerated() {
            for b in layout.frames.dropFirst(i+1) { XCTAssertFalse(a.intersects(b)) }
        }
        let small = PreviewLayout(windowSizes: [CGSize(width: 800,height: 600)],height: 320,availableWidth: 600,availableHeight: 260)
        XCTAssertLessThanOrEqual(small.size.height,260)
        let invalidHeight = PreviewLayout(windowSizes: [CGSize(width: 800,height: 600)],height: .nan,availableWidth: 600,availableHeight: 800)
        XCTAssertTrue(invalidHeight.imageHeight.isFinite)
        XCTAssertGreaterThan(invalidHeight.imageHeight,0)
        XCTAssertLessThanOrEqual(invalidHeight.size.height,800)
    }
}
