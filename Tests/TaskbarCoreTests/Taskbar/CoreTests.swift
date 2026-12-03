import XCTest
@testable import TaskbarCore

final class CoreTests: XCTestCase {
    func testMergeModesKeepUniformWidths() {
        let items = [LayoutItem(app: "A",windows: ["a1"]),LayoutItem(app: "A",windows: ["a2"]),LayoutItem(app: "B",windows: ["b1"])]
        let always = LayoutEngine.layout(items,available: 1000,buttonWidth: 240,mergeMode: .always)
        XCTAssertEqual(always.items,[.init(app: "A",windows: ["a1","a2"]),.init(app: "B",windows: ["b1"])])
        XCTAssertEqual(always.widths,[240,240])
        XCTAssertEqual(always.collapsedApps,["A","B"])
        let roomy = LayoutEngine.layout(items,available: 1000,buttonWidth: 240,mergeMode: .whenFull)
        XCTAssertEqual(roomy.items,items)
        XCTAssertEqual(roomy.widths,[240,240,240])
        let full = LayoutEngine.layout(items,available: 180,buttonWidth: 240,mergeMode: .whenFull)
        XCTAssertTrue(full.collapsedApps.contains("A"))
        let never = LayoutEngine.layout(items,available: 100,previousGroups: ["A"],buttonWidth: 240,mergeMode: .never)
        XCTAssertTrue(never.collapsedApps.isEmpty)
        XCTAssertEqual(never.items+never.overflow,items)
        let independent = LayoutEngine.layout(items,available: 1000,buttonWidth: 240,groupByApp: false,mergeMode: .always)
        XCTAssertEqual(independent.items,items)
        XCTAssertTrue(independent.collapsedApps.isEmpty)
    }
    let main = DisplayGeometry(id: 1,frame: CGRect(x: 0,y: 0,width: 1440,height: 900),scale: 2)
    func testLargestIntersectionOwnsStraddlingWindow() {
        let right = DisplayGeometry(id: 2,frame: CGRect(x: 1440,y: 0,width: 1920,height: 1080))
        XCTAssertEqual(Geometry.owner(of: CGRect(x: 1300,y: 100,width: 800,height: 500),displays: [main,right])?.id,2)
    }
    func testNegativeAndVerticalCoordinatesConvert() {
        let rect = CGRect(x: -1600,y: -900,width: 500,height: 400)
        XCTAssertEqual(Geometry.appKitRect(rect,primaryHeight: 900),CGRect(x: -1600,y: 1400,width: 500,height: 400))
    }
    func testUnknownSpacesRequireExplicitAllSpacesMode() {
        XCTAssertFalse(SpaceFilter.includes(windowSpaces: [],activeSpace: 3,allSpaces: false))
        XCTAssertFalse(SpaceFilter.includes(windowSpaces: [3],activeSpace: nil,allSpaces: false))
        XCTAssertTrue(SpaceFilter.includes(windowSpaces: [],activeSpace: 3,allSpaces: true))
        XCTAssertTrue(SpaceFilter.includes(windowSpaces: [],activeSpace: nil,allSpaces: true))
        XCTAssertFalse(SpaceFilter.includes(windowSpaces: [2],activeSpace: 3,allSpaces: false))
        XCTAssertTrue(SpaceFilter.includes(windowSpaces: [2],activeSpace: 3,allSpaces: true))
        XCTAssertTrue(SpaceFilter.includes(windowSpaces: [2,3],activeSpace: 3,allSpaces: false))
    }
    func testGroupsOnlyEnoughAppsAndPreservesWindowOrder() {
        let input = [LayoutItem(app: "a",windows: ["1"]),LayoutItem(app: "b",windows: ["2"]),LayoutItem(app: "a",windows: ["3"]),LayoutItem(app: "a",windows: ["4"])]
        let layout = LayoutEngine.layout(input,available: 400)
        XCTAssertEqual(layout.items,[LayoutItem(app: "a",windows: ["1","3","4"]),LayoutItem(app: "b",windows: ["2"])])
        XCTAssertTrue(layout.overflow.isEmpty)
    }
    func testHysteresisAvoidsRepeatedGroupSwitching() {
        let input = (0..<3).map { LayoutItem(app: "a",windows: ["\($0)"]) }
        XCTAssertEqual(LayoutEngine.layout(input,available: 330,previousGroups: ["a"]).items.count,1)
        XCTAssertEqual(LayoutEngine.layout(input,available: 700,previousGroups: ["a"]).items.count,3)
    }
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
