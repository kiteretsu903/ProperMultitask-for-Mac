import XCTest
@testable import TaskbarCore

final class TaskbarWidthTests: XCTestCase {
    func testStableIdentityKeepsWidthThroughTitleChangesAndReturn() {
        var cache = TaskbarWidthCache()
        XCTAssertEqual(cache.width(identity:"window",title:"Short",measured:90,stable:true,now:0),90)
        XCTAssertEqual(cache.width(identity:"window",title:"Long title",measured:300,stable:true,now:1),90)
        XCTAssertEqual(cache.width(identity:"window",title:"Short",measured:90,stable:true,now:10),90)
        XCTAssertNil(cache.nextDeadline)
        XCTAssertEqual(cache.width(identity:"another-process-same-id",title:"Long title",measured:300,stable:true,now:10),300)
    }
    func testLiveWidthsDebounceEveryNewTitleAndCancelRevertedTitle() {
        var cache = TaskbarWidthCache()
        _ = cache.width(identity:"w",title:"First",measured:90,stable:false,now:0)
        XCTAssertEqual(cache.width(identity:"w",title:"Loading",measured:120,stable:false,now:1),90)
        XCTAssertEqual(cache.width(identity:"w",title:"Long title",measured:300,stable:false,now:1.2),90)
        XCTAssertEqual(cache.nextDeadline,1.7)
        XCTAssertEqual(cache.width(identity:"w",title:"Long title",measured:300,stable:false,now:1.69),90)
        XCTAssertEqual(cache.width(identity:"w",title:"Long title",measured:300,stable:false,now:1.7),300)
        XCTAssertNil(cache.nextDeadline)
        _ = cache.width(identity:"w",title:"Temporary",measured:140,stable:false,now:2)
        XCTAssertEqual(cache.width(identity:"w",title:"Long title",measured:300,stable:false,now:2.2),300)
        XCTAssertNil(cache.nextDeadline)
        _ = cache.width(identity:"w",title:"Short",measured:80,stable:false,now:3)
        XCTAssertEqual(cache.width(identity:"w",title:"Short",measured:80,stable:false,now:3.5),80)
    }
    func testRetiringAndResettingDiscardCachedWidthsAndTimers() {
        var cache = TaskbarWidthCache()
        _ = cache.width(identity:"old",title:"First",measured:90,stable:false,now:0)
        _ = cache.width(identity:"old",title:"Changed",measured:140,stable:false,now:1)
        cache.retain([]); XCTAssertNil(cache.nextDeadline)
        XCTAssertEqual(cache.width(identity:"old",title:"Changed",measured:140,stable:true,now:2),140)
        cache.reset()
        XCTAssertEqual(cache.width(identity:"old",title:"New",measured:110,stable:true,now:3),110)
    }
    func testAdaptiveFitsNaturalWidthsAndCapsLongTitlesWithoutArtificialMinimum() {
        let items = [LayoutItem(app:"a",windows:["1"]),LayoutItem(app:"b",windows:["2"])]
        let adaptive = LayoutEngine.layout(items,available:400,buttonWidth:240,preferredWidths:["1":65,"2":500])
        XCTAssertEqual(adaptive.widths,[65,240]); XCTAssertTrue(adaptive.overflow.isEmpty)
        let fixed = LayoutEngine.layout(items,available:800,buttonWidth:240)
        XCTAssertEqual(fixed.widths,[240,240])
    }
    func testAdaptiveGroupingAndOverflowPreserveAllIdentitiesWithinBudget() {
        let items = (0..<8).map { LayoutItem(app:$0 < 3 ? "a" : "app\($0)",windows:["\($0)"]) }
        let widths = Dictionary(uniqueKeysWithValues:(0..<8).map { ("\($0)",CGFloat($0 < 3 ? 150 : 80)) })
        let layout = LayoutEngine.layout(items,available:450,buttonWidth:240,preferredWidths:widths,groupWidths:["a":120])
        XCTAssertTrue(layout.collapsedApps.contains("a")); XCTAssertEqual(layout.widths.first,120)
        XCTAssertEqual((layout.items+layout.overflow).flatMap(\.windows),items.flatMap(\.windows))
        XCTAssertLessThanOrEqual(layout.widths.reduce(0,+)+CGFloat(layout.items.count)*3+36,450)
        XCTAssertFalse(layout.overflow.isEmpty)
        let tiny = LayoutEngine.layout(items,available:15,preferredWidths:widths)
        XCTAssertTrue(tiny.items.isEmpty); XCTAssertEqual(tiny.overflow.flatMap(\.windows),items.flatMap(\.windows))
    }
}
