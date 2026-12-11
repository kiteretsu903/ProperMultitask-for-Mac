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
}
