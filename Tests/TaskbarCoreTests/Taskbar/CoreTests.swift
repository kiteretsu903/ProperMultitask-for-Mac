import XCTest
@testable import TaskbarCore

final class CoreTests: XCTestCase {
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

    func testForcedMergedAppsOverrideGlobalGroupingAndMergeMode() {
        let items = [
            LayoutItem(app: "com.test.alpha",windows: ["a1"]),
            LayoutItem(app: "com.test.alpha",windows: ["a2"]),
            LayoutItem(app: "com.test.beta",windows: ["b1"]),
            LayoutItem(app: "com.test.beta",windows: ["b2"])
        ]
        // Even with groupByApp == false, forced apps still merge.
        let ungrouped = LayoutEngine.layout(items,available: 1200,buttonWidth: 160,groupByApp: false,mergeMode: .never,
                                            forcedMergedApps: ["com.test.alpha"])
        XCTAssertEqual(ungrouped.items.map(\.windows),[["a1","a2"],["b1"],["b2"]])
        XCTAssertEqual(ungrouped.collapsedApps,["com.test.alpha"])

        // Under .whenFull with ample room, unforced apps unmerge while forced apps remain merged.
        let whenFull = LayoutEngine.layout(items,available: 1200,previousGroups: ["com.test.alpha","com.test.beta"],
                                           buttonWidth: 160,groupByApp: true,mergeMode: .whenFull,
                                           forcedMergedApps: ["com.test.alpha"])
        XCTAssertEqual(whenFull.items.map(\.windows),[["a1","a2"],["b1"],["b2"]])
        XCTAssertEqual(whenFull.collapsedApps,["com.test.alpha"])
    }

}
