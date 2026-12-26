import XCTest
@testable import TaskbarCore

final class TaskbarOrderTests: XCTestCase {
    func testIndependentOrderSurvivesRestartAndFiltering() throws {
        var order = order()
        XCTAssertEqual(order.arranged(inventory,groupByApp:false),inventory)
        order.setGrouping(false,items: inventory)
        order.move(inventory[0],to: .init(app: "C",window: "c1",after: true),groupByApp: false)
        let restored = try JSONDecoder().decode(TaskbarOrder.self,from: JSONEncoder().encode(order))
        XCTAssertEqual(restored.arranged(inventory,groupByApp: false).flatMap(\.windows),["a2","b1","b2","c1","a1"])
        XCTAssertEqual(restored.arranged([inventory[0],inventory[1]],groupByApp: false).flatMap(\.windows),["b1","a1"])
    }
    let inventory = [LayoutItem(app: "A",windows: ["a1"]),LayoutItem(app: "B",windows: ["b1"]),
                     LayoutItem(app: "A",windows: ["a2"]),LayoutItem(app: "C",windows: ["c1"]),
                     LayoutItem(app: "B",windows: ["b2"])]
    func order() -> TaskbarOrder { var order = TaskbarOrder(); order.reconcile(inventory); return order }
    func testEveryMovePreservesAllWindowsAndAppContiguity() {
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
                }
            }
        }
    }

    func testForeignOrCorruptOrderPayloadFailsWithoutCrash() {
        XCTAssertThrowsError(try JSONDecoder().decode(TaskbarOrder.self, from: Data("{broken".utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(TaskbarOrder.self, from: Data("[]".utf8)))
    }

    func testIndependentReorderAfterForcedMergedSlotUsesAnchorWindow() {
        let windows = [
            LayoutItem(app: "C", windows: ["c1"]),
            LayoutItem(app: "A", windows: ["a1"]),
            LayoutItem(app: "B", windows: ["b1"]),
            LayoutItem(app: "A", windows: ["a2"]),
        ]
        var order = TaskbarOrder()
        order.setGrouping(false, items: windows)
        let slots = [
            TaskbarOrderSlot(item: LayoutItem(app: "C", windows: ["c1"]), minX: 0, maxX: 100),
            TaskbarOrderSlot(item: LayoutItem(app: "A", windows: ["a1", "a2"]), minX: 103, maxX: 203),
            TaskbarOrderSlot(item: LayoutItem(app: "B", windows: ["b1"]), minX: 206, maxX: 306),
        ]
        let destination = TaskbarReorder.destination(source: slots[0].item, x: 190, slots: slots, groupByApp: false)
        XCTAssertEqual(destination?.target, TaskbarOrderTarget(app: "A", window: "a1", after: true))
        XCTAssertTrue(order.move(slots[0].item, to: destination!.target, groupByApp: false))
        let projected = LayoutEngine.layout(
            order.arranged(windows, groupByApp: false),
            available: 600,
            groupByApp: false,
            forcedMergedApps: ["A"]
        )
        XCTAssertEqual(projected.items.map(\.app), ["A", "C", "B"])
    }

    func testPinnedZoneSnapsAcrossPinnedAppsAndAllowsIntraAppWindowReorder() {
        let slots = [
            TaskbarOrderSlot(item: LayoutItem(app: "P1", windows: ["p1a"]), minX: 0, maxX: 80),
            TaskbarOrderSlot(item: LayoutItem(app: "P1", windows: ["p1b"]), minX: 85, maxX: 165),
            TaskbarOrderSlot(item: LayoutItem(app: "P2", windows: ["p2a"]), minX: 170, maxX: 250),
            TaskbarOrderSlot(item: LayoutItem(app: "P2", windows: ["p2b"]), minX: 255, maxX: 335),
        ]
        // Dragging P1's first window past the midpoint of P2 snaps to the whole P2 group boundary.
        let crossApp = TaskbarReorder.destination(source: slots[0].item, x: 260, slots: slots, groupByApp: true)
        XCTAssertEqual(crossApp?.target, TaskbarOrderTarget(app: "P2", window: nil, after: true))
        XCTAssertEqual(crossApp?.boundaryX, 335)

        // Dragging P1's first window past P1's second window reorders inside P1.
        let intraApp = TaskbarReorder.destination(source: slots[0].item, x: 140, slots: slots, groupByApp: true)
        XCTAssertEqual(intraApp?.target, TaskbarOrderTarget(app: "P1", window: "p1b", after: true))
        XCTAssertEqual(intraApp?.boundaryX, 165)

        var order = TaskbarOrder()
        let mixed = [
            LayoutItem(app: "P1", windows: ["p1a"]),
            LayoutItem(app: "U1", windows: ["u1"]),
            LayoutItem(app: "P1", windows: ["p1b"]),
        ]
        order.setGrouping(false, items: mixed)
        XCTAssertTrue(order.move(slots[0].item, to: intraApp!.target, groupByApp: false))
        let pinnedOnly = slots.filter { $0.item.app == "P1" }.map(\.item)
        XCTAssertEqual(order.arranged(pinnedOnly, groupByApp: false).flatMap(\.windows), ["p1b", "p1a"])
    }
}
