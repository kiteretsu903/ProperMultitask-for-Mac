import XCTest
@testable import TaskbarCore

final class FixedButtonWidthTests: XCTestCase {
    func testIndividualAndMergedButtonsUseTheConfiguredWidth() {
        let items = [LayoutItem(app: "A",windows: ["1"]),LayoutItem(app: "A",windows: ["2"]),LayoutItem(app: "B",windows: ["3"])]
        for width: CGFloat in [80,164,240,400] {
            for mode in [AppMergeMode.never,.always] {
                let result = LayoutEngine.layout(items,available: 2000,buttonWidth: width,mergeMode: mode)
                XCTAssertEqual(result.widths,Array(repeating: width,count: result.items.count))
            }
        }
    }
    func testCrowdingUsesOverflowWithoutShrinkingOrLosingWindows() {
        let items = (0..<6).map { LayoutItem(app: "app\($0)",windows: ["\($0)"]) }
        let result = LayoutEngine.layout(items,available: 420,spacing: 8,buttonWidth: 160,groupByApp: false)
        XCTAssertEqual(result.widths,[160,160])
        XCTAssertEqual(result.items+result.overflow,items)
        XCTAssertLessThanOrEqual(result.widths.reduce(0,+)+CGFloat(result.items.count)*8+36,420)
    }
}
