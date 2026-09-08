import XCTest
@testable import TaskbarCore

final class CoreTests: XCTestCase {
    func testMergeModesAndNamedMergedWidths() {
        let items = [LayoutItem(app: "A",windows: ["a1"]),LayoutItem(app: "A",windows: ["a2"]),LayoutItem(app: "B",windows: ["b1"])]
        let always = LayoutEngine.layout(items,available: 800,mergeMode: .always,mergedWidths: ["A":140,"B":120])
        XCTAssertEqual(always.items,[.init(app: "A",windows: ["a1","a2"]),.init(app: "B",windows: ["b1"])])
        XCTAssertEqual(always.widths,[140,120])
        XCTAssertEqual(always.collapsedApps,["A","B"])
        let roomy = LayoutEngine.layout(items,available: 800,mergeMode: .whenFull)
        XCTAssertEqual(roomy.items,items)
        let full = LayoutEngine.layout(items,available: 180,mergeMode: .whenFull)
        XCTAssertTrue(full.collapsedApps.contains("A"))
        let never = LayoutEngine.layout(items,available: 100,previousGroups: ["A"],mergeMode: .never)
        XCTAssertTrue(never.collapsedApps.isEmpty)
        XCTAssertEqual(never.items+never.overflow,items)
        let independent = LayoutEngine.layout(items,available: 800,groupByApp: false,mergeMode: .always)
        XCTAssertEqual(independent.items,items)
        XCTAssertTrue(independent.collapsedApps.isEmpty)
    }
    let main = DisplayGeometry(id: 1,frame: CGRect(x: 0,y: 0,width: 1440,height: 900),scale: 2)
    func testLargestIntersectionOwnsStraddlingWindow() {
        let right = DisplayGeometry(id: 2,frame: CGRect(x: 1440,y: 0,width: 1920,height: 1080))
        XCTAssertEqual(Geometry.owner(of: CGRect(x: 1300,y: 100,width: 800,height: 500),displays: [main,right])?.id,2)
    }
    func testCornerAvoidsAdjacentLowerMonitor() {
        let right = DisplayGeometry(id: 2,frame: CGRect(x: 1440,y: 400,width: 1920,height: 1080))
        let target = Geometry.safeCorner(size: CGSize(width: 800,height: 600),display: main,all: [main,right])
        XCTAssertLessThan(target!.minX,0)
        XCTAssertTrue(Geometry.isSafelyParked(target!,owner: 1,displays: [main,right]))
    }
    func testBothBlockedCornersRefuseParking() {
        let lower = DisplayGeometry(id: 2,frame: CGRect(x: -1920,y: 900,width: 5280,height: 1200))
        XCTAssertNil(Geometry.safeCorner(size: CGSize(width: 800,height: 600),display: main,all: [main,lower]))
    }
    func testClampedWindowIsRejected() {
        XCTAssertFalse(Geometry.isSafelyParked(CGRect(x: 900,y: 700,width: 700,height: 500),owner: 1,displays: [main]))
    }
    func testNegativeAndVerticalCoordinatesConvert() {
        let rect = CGRect(x: -1600,y: -900,width: 500,height: 400)
        XCTAssertEqual(Geometry.appKitRect(rect,primaryHeight: 900),CGRect(x: -1600,y: 1400,width: 500,height: 400))
    }
    func testRecoveryPreservesExactFrameOnExistingDisplay() {
        let frame = CGRect(x: 123,y: 84,width: 801,height: 602)
        XCTAssertEqual(Geometry.restoredFrame(frame,preferredID: 1,displays: [main]),frame)
    }
    func testRecoveryReturnsDisconnectedWindowToVisibleScreen() {
        let restored = Geometry.restoredFrame(CGRect(x: 2000,y: 200,width: 800,height: 600),preferredID: 2,displays: [main])
        XCTAssertTrue(main.frame.contains(CGPoint(x: restored.midX,y: restored.minY+12)))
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
    func testUncrowdedWindowsAreNotMerged() {
        let input = (0..<3).map { LayoutItem(app: "browser",windows: ["\($0)"]) }
        XCTAssertEqual(LayoutEngine.layout(input,available: 600).items,input)
    }
    func testGroupsOnlyEnoughAppsAndPreservesWindowOrder() {
        let input = [LayoutItem(app: "a",windows: ["1"]),LayoutItem(app: "b",windows: ["2"]),LayoutItem(app: "a",windows: ["3"]),LayoutItem(app: "a",windows: ["4"])]
        let layout = LayoutEngine.layout(input,available: 240)
        XCTAssertEqual(layout.items,[LayoutItem(app: "a",windows: ["1","3","4"]),LayoutItem(app: "b",windows: ["2"])])
        XCTAssertTrue(layout.overflow.isEmpty)
    }
    func testOverflowRetainsEveryWindow() {
        let input = (0..<50).map { LayoutItem(app: "\($0)",windows: ["\($0)"]) }
        let layout = LayoutEngine.layout(input,available: 800)
        XCTAssertEqual((layout.items+layout.overflow).flatMap(\.windows),input.flatMap(\.windows))
        XCTAssertLessThanOrEqual(layout.widths.reduce(0,+)+CGFloat(layout.items.count)*3+42,800)
    }
    func testHysteresisAvoidsRepeatedGroupSwitching() {
        let input = (0..<3).map { LayoutItem(app: "a",windows: ["\($0)"]) }
        XCTAssertEqual(LayoutEngine.layout(input,available: 330,previousGroups: ["a"]).items.count,1)
        XCTAssertEqual(LayoutEngine.layout(input,available: 500,previousGroups: ["a"]).items.count,3)
    }
    func testSpacedGlassCapsulesFitIncludingOverflow() {
        let input = (0..<50).map { LayoutItem(app: "\($0)",windows: ["\($0)"]) }
        let layout = LayoutEngine.layout(input,available: 800,compactWidth: 54,spacing: 8)
        XCTAssertEqual((layout.items+layout.overflow).flatMap(\.windows),input.flatMap(\.windows))
        XCTAssertLessThanOrEqual(layout.widths.reduce(0,+)+CGFloat(layout.items.count)*8+54,800)
    }
    func testContentWidthsStayNaturalUntilMaximumInEitherLayout() {
        let items = [LayoutItem(app: "a",windows: ["short"]),LayoutItem(app: "b",windows: ["long"])]
        for gap: CGFloat in [3,8] {
            let widths: [String: CGFloat] = ["short": 58,"long": 300]
            XCTAssertEqual(LayoutEngine.layout(items,available: 1000,spacing: gap,preferredWidths: widths,maximumWidth: 180).widths,[58,180])
            XCTAssertEqual(LayoutEngine.layout(items,available: 1000,spacing: gap,preferredWidths: widths,maximumWidth: 240).widths,[58,240])
        }
    }
    func testShortTitlesDoNotTriggerUnnecessaryGrouping() {
        let items = (0..<3).map { LayoutItem(app: "a",windows: ["\($0)"]) }
        let layout = LayoutEngine.layout(items,available: 210,preferredWidths: ["0": 58,"1": 58,"2": 58])
        XCTAssertEqual(layout.items,items)
        XCTAssertEqual(layout.widths,[58,58,58])
        XCTAssertFalse(layout.compact)
    }
    func testCrowdingShrinksLongTitlesWithoutStretchingShortOnes() {
        let items = [LayoutItem(app: "a",windows: ["short"]),LayoutItem(app: "b",windows: ["long"])]
        let layout = LayoutEngine.layout(items,available: 210,preferredWidths: ["short": 58,"long": 300],maximumWidth: 300)
        XCTAssertEqual(layout.widths,[58,146])
        XCTAssertTrue(layout.overflow.isEmpty)
    }
    func testSmallMaximumStillFitsCrowdedLayoutWithoutLosingWindows() {
        let items = (0..<25).map { LayoutItem(app: "\($0)",windows: ["\($0)"]) }
        let layout = LayoutEngine.layout(items,available: 300,compactWidth: 54,spacing: 8,maximumWidth: 80)
        XCTAssertTrue(layout.compact)
        XCTAssertTrue(layout.widths.allSatisfy { $0 <= 80 })
        XCTAssertEqual((layout.items+layout.overflow).flatMap(\.windows),items.flatMap(\.windows))
        XCTAssertLessThanOrEqual(layout.widths.reduce(0,+)+CGFloat(layout.items.count)*8+54,300)
    }
    func testWindowIdentityIncludesProcessLaunchTime() {
        XCTAssertNotEqual(WindowIdentity(pid: 12,launched: 100,windowID: 42),WindowIdentity(pid: 12,launched: 200,windowID: 42))
    }
}
