import XCTest
@testable import TaskbarCore

final class TaskbarOrderTests: XCTestCase {
    func testIndependentMoveAndNewWindowsAppendAtFarRight() {
        var order = order()
        order.setGrouping(false,items: inventory)
        XCTAssertTrue(order.move(inventory[0],to: .init(app: "B",window: "b1",after: true),groupByApp: false))
        XCTAssertEqual(order.arranged(inventory,groupByApp: false).flatMap(\.windows),["a2","b1","a1","b2","c1"])
        let next = inventory + [.init(app: "A",windows: ["a3"])]
        order.reconcile(next)
        XCTAssertEqual(order.arranged(next,groupByApp: false).flatMap(\.windows),["a2","b1","a1","b2","c1","a3"])
        order.setGrouping(true,items: next)
        XCTAssertEqual(order.arranged(next).flatMap(\.windows),["a2","a1","a3","b1","b2","c1"])
        order.setGrouping(false,items: next)
        XCTAssertEqual(order.arranged(next,groupByApp: false).flatMap(\.windows),order.arranged(next).flatMap(\.windows))
    }
    func testIndependentOrderSurvivesRestartAndFiltering() throws {
        var order = order()
        order.setGrouping(false,items: inventory)
        order.move(inventory[0],to: .init(app: "C",window: "c1",after: true),groupByApp: false)
        let restored = try JSONDecoder().decode(TaskbarOrder.self,from: JSONEncoder().encode(order))
        XCTAssertEqual(restored.arranged(inventory,groupByApp: false).flatMap(\.windows),["a2","b1","b2","c1","a1"])
        XCTAssertEqual(restored.arranged([inventory[0],inventory[1]],groupByApp: false).flatMap(\.windows),["b1","a1"])
    }
    func testLegacyOrderMigratesAndIndependentLayoutDoesNotCollapseApps() throws {
        let json = #"{"apps":["B","A"],"windows":{"A":["a1","a2"],"B":["b1","b2"]}}"#
        var order = try JSONDecoder().decode(TaskbarOrder.self,from: Data(json.utf8))
        order.reconcile(inventory)
        XCTAssertEqual(order.arranged(inventory,groupByApp: false).flatMap(\.windows),["b1","b2","a1","a2","c1"])
        let layout = LayoutEngine.layout(inventory,available: 150,previousGroups: ["A","B"],groupByApp: false)
        XCTAssertTrue(layout.collapsedApps.isEmpty)
        XCTAssertEqual(layout.items+layout.overflow,inventory)
    }
    func testIndependentDropUsesIndividualTargetEvenInsideAnotherApp() {
        let slots = [TaskbarOrderSlot(item: inventory[1],minX: 100,maxX: 200),
                     TaskbarOrderSlot(item: inventory[4],minX: 204,maxX: 304)]
        let destination = TaskbarReorder.destination(source: inventory[0],x: 190,slots: slots,groupByApp: false)!
        XCTAssertEqual(destination.target,.init(app: "B",window: "b1",after: true))
        XCTAssertEqual(destination.markerX,200)
    }
    let inventory = [LayoutItem(app: "A",windows: ["a1"]),LayoutItem(app: "B",windows: ["b1"]),
                     LayoutItem(app: "A",windows: ["a2"]),LayoutItem(app: "C",windows: ["c1"]),
                     LayoutItem(app: "B",windows: ["b2"])]
    func order() -> TaskbarOrder { var order = TaskbarOrder(); order.reconcile(inventory); return order }
    func tokens(_ order: TaskbarOrder, _ items: [LayoutItem]? = nil) -> [String] {
        order.arranged(items ?? inventory).flatMap(\.windows)
    }
    func testFirstSeenAppsAreAlwaysContiguous() {
        XCTAssertEqual(tokens(order()),["a1","a2","b1","b2","c1"])
    }
    func testDraggingOneWindowAcrossAppsMovesItsWholeApp() {
        var order = order()
        XCTAssertTrue(order.move(inventory[0],to: .init(app: "B",after: true)))
        XCTAssertEqual(tokens(order),["b1","b2","a1","a2","c1"])
        XCTAssertTrue(order.move(inventory[3],to: .init(app: "B",after: false)))
        XCTAssertEqual(tokens(order),["c1","b1","b2","a1","a2"])
    }
    func testWindowsCanReorderWithinTheirApp() {
        var order = order()
        XCTAssertTrue(order.move(inventory[2],to: .init(app: "A",window: "a1",after: false)))
        XCTAssertEqual(tokens(order),["a2","a1","b1","b2","c1"])
        XCTAssertFalse(order.move(inventory[2],to: .init(app: "A",window: "a2",after: true)))
    }
    func testCollapsedAppMovesAsOneBlock() {
        var order = order()
        XCTAssertTrue(order.move(.init(app: "B",windows: ["b1","b2"]),to: .init(app: "A",after: false)))
        XCTAssertEqual(tokens(order),["b1","b2","a1","a2","c1"])
    }
    func testFocusScanOrderAndNewWindowsDoNotUndoManualOrder() {
        var order = order()
        order.move(inventory[2],to: .init(app: "A",window: "a1",after: false))
        order.move(inventory[0],to: .init(app: "C",after: true))
        let scanned = Array(inventory.reversed()) + [.init(app: "A",windows: ["a3"])]
        order.reconcile(scanned)
        XCTAssertEqual(tokens(order,scanned),["b1","b2","c1","a2","a1","a3"])
    }
    func testDisplayFilteringKeepsGlobalPlacementAndWindowOrder() {
        var order = order()
        order.move(inventory[0],to: .init(app: "C",after: true))
        let visible = [inventory[0],inventory[4]]
        XCTAssertEqual(tokens(order,visible),["b2","a1"])
        XCTAssertEqual(tokens(order),["b1","b2","c1","a1","a2"])
    }
    func testRoundTripRetainsLiveOrderButReturningAppAppendsAtRight() throws {
        var order = order()
        order.move(inventory[0],to: .init(app: "C",after: true))
        order.move(inventory[4],to: .init(app: "B",window: "b1",after: false))
        var restored = try JSONDecoder().decode(TaskbarOrder.self,from: JSONEncoder().encode(order))
        XCTAssertEqual(tokens(restored),["b2","b1","c1","a1","a2"])
        restored.reconcile(inventory.filter { $0.app != "B" })
        let relaunched = inventory.filter { $0.app != "B" } + [.init(app: "B",windows: ["new-process:b1"])]
        restored.reconcile(relaunched)
        XCTAssertEqual(tokens(restored,relaunched),["c1","a1","a2","new-process:b1"])
        XCTAssertEqual(restored.windows["B"],["new-process:b1"])
    }
    func testLegacyRememberedEmptyGroupDoesNotReclaimItsOldSlot() throws {
        let json = #"{"apps":["B","A","C"],"windows":{"A":["a1"],"C":["c1"]}}"#
        var order = try JSONDecoder().decode(TaskbarOrder.self,from: Data(json.utf8))
        let next = [LayoutItem(app: "B",windows: ["b-new"]),
                    LayoutItem(app: "C",windows: ["c1"]),LayoutItem(app: "A",windows: ["a1"])]
        order.reconcile(next)
        XCTAssertEqual(tokens(order,next),["a1","c1","b-new"])
    }
    func testClosingOneWindowKeepsGroupButClosingLastRetiresIt() {
        var order = order()
        let remaining = inventory.filter { $0.windows != ["a1"] }
        order.reconcile(remaining)
        let added = remaining + [.init(app: "A",windows: ["a3"])]
        order.reconcile(added)
        XCTAssertEqual(tokens(order,added),["a2","a3","b1","b2","c1"])
        order.reconcile(added.filter { $0.app != "A" })
        XCTAssertEqual(order.apps,["B","C"])
        let reopened = inventory.filter { $0.app != "A" } + [.init(app: "A",windows: ["a4"])]
        order.reconcile(reopened)
        XCTAssertEqual(tokens(order,reopened),["b1","b2","c1","a4"])
    }
    func testFilteredRenderingDoesNotRetireAGroupOnAnotherDesktop() {
        var order = order()
        let before = order
        XCTAssertEqual(tokens(order,inventory.filter { $0.app != "B" }),["a1","a2","c1"])
        XCTAssertEqual(order,before)
        let next = inventory + [.init(app: "B",windows: ["b3"])]
        order.reconcile(next)
        XCTAssertEqual(tokens(order,next),["a1","a2","b1","b2","b3","c1"])
    }
    func testStaleDropCannotChangeOrder() {
        var order = order()
        let before = order
        XCTAssertFalse(order.move(.init(app: "A",windows: ["closed"]),to: .init(app: "B",after: true)))
        XCTAssertFalse(order.move(inventory[0],to: .init(app: "gone",after: true)))
        XCTAssertEqual(order,before)
    }
    func testCrossAppMarkerSnapsToWholeGroupButSameAppUsesWindowSlots() {
        let slots = [TaskbarOrderSlot(item: inventory[0],minX: 0,maxX: 100),
                     TaskbarOrderSlot(item: inventory[2],minX: 104,maxX: 204),
                     TaskbarOrderSlot(item: inventory[1],minX: 208,maxX: 308),
                     TaskbarOrderSlot(item: inventory[4],minX: 312,maxX: 412)]
        let before = TaskbarReorder.destination(source: inventory[0],x: 300,slots: slots)!
        XCTAssertEqual(before.target,.init(app: "B",after: false))
        XCTAssertEqual(before.markerX,208)
        let after = TaskbarReorder.destination(source: inventory[0],x: 330,slots: slots)!
        XCTAssertEqual(after.target,.init(app: "B",after: true))
        XCTAssertEqual(after.markerX,412)
        let within = TaskbarReorder.destination(source: inventory[0],x: 180,slots: slots)!
        XCTAssertEqual(within.target,.init(app: "A",window: "a2",after: true))
        XCTAssertEqual(within.markerX,204)
        XCTAssertNil(TaskbarReorder.destination(source: inventory[0],x: 0,slots: []))
    }
    func testEveryMovePreservesAllWindowsAndAppContiguityIncludingOverflow() {
        for source in inventory {
            for target in inventory {
                for after in [false,true] {
                    var order = order()
                    order.move(source,to: .init(app: target.app,window: target.windows.first,after: after))
                    let items = order.arranged(inventory)
                    XCTAssertEqual(Set(items.flatMap(\.windows)),Set(inventory.flatMap(\.windows)))
                    XCTAssertEqual(items.count,inventory.count)
                    var runs: [String] = []
                    for item in items where runs.last != item.app { runs.append(item.app) }
                    XCTAssertEqual(runs.count,Set(runs).count)
                    for width: CGFloat in [80,250,1000] {
                        let layout = LayoutEngine.layout(items,available: width)
                        XCTAssertEqual((layout.items+layout.overflow).flatMap(\.windows),items.flatMap(\.windows))
                    }
                }
            }
        }
    }
}
