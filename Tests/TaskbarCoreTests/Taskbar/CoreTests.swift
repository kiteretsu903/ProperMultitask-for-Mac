import XCTest
@testable import TaskbarCore

final class CoreTests: XCTestCase {
    let main = DisplayGeometry(id: 1,frame: CGRect(x: 0,y: 0,width: 1440,height: 900),scale: 2)
    func testCrowdingUsesOverflowWithoutShrinkingOrLosingWindows() {
        let cases: [(width: CGFloat,spacing: CGFloat,available: CGFloat,count: Int,mode: AppMergeMode,visible: Int)] = [
            (160,3,800,50,.whenFull,4),
            (160,8,420,6,.never,2),
            (80,8,300,25,.never,3),
            (160,3,15,6,.whenFull,0)
        ]
        for test in cases {
            let items = (0..<test.count).map { LayoutItem(app: "app\($0)",windows: ["\($0)"]) }
            let result = LayoutEngine.layout(items,available: test.available,spacing: test.spacing,
                                            buttonWidth: test.width,mergeMode: test.mode)
            XCTAssertEqual(result.items.count,test.visible)
            XCTAssertEqual(result.widths,Array(repeating: test.width,count: test.visible))
            XCTAssertEqual(result.items+result.overflow,items)
            XCTAssertFalse(result.overflow.isEmpty)
            if test.available >= 36 {
                XCTAssertLessThanOrEqual(result.widths.reduce(0,+)+CGFloat(result.items.count)*test.spacing+36,test.available)
            }
        }
    }

}
