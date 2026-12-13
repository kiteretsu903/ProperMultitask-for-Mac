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
}
