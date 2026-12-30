import CoreGraphics
import XCTest
@testable import TaskbarCore

final class TaskbarCoreTests: XCTestCase {
    private func item(_ app: String, _ windows: String...) -> LayoutItem {
        LayoutItem(app: app, windows: windows)
    }

    func testWhenFullMergingHysteresisAndForcedMergedOverride() {
        let items = [item("a", "a1"), item("a", "a2"), item("b", "b1")]
        let merged = LayoutEngine.layout(items, available: 305, spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertEqual(merged.collapsedApps, ["a"])
        XCTAssertEqual(merged.items.map(\.windows), [["a1", "a2"], ["b1"]])
        let held = LayoutEngine.layout(items, available: 408, previousGroups: ["a"], spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertEqual(held.collapsedApps, ["a"])
        let recovered = LayoutEngine.layout(items, available: 409, previousGroups: ["a"], spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertTrue(recovered.collapsedApps.isEmpty)
        XCTAssertEqual(recovered.items.map(\.windows), [["a1"], ["a2"], ["b1"]])

        // Forced-merged apps override groupByApp == false and .whenFull recovery.
        let paired = items + [item("b", "b2")]
        let ungrouped = LayoutEngine.layout(paired, available: 1200, buttonWidth: 160, groupByApp: false, mergeMode: .never, forcedMergedApps: ["a"])
        XCTAssertEqual(ungrouped.items.map(\.windows), [["a1", "a2"], ["b1"], ["b2"]])
        XCTAssertEqual(ungrouped.collapsedApps, ["a"])
        XCTAssertEqual(LayoutEngine.layout(paired, available: 1200, previousGroups: ["a", "b"], buttonWidth: 160, mergeMode: .whenFull, forcedMergedApps: ["a"]).collapsedApps, ["a"])
    }

    func testFractionalWidthAtIconThresholdAndOverflowPreserveWindows() {
        let stubs = (0..<4).map { item("p\($0)") }
        let labeledSix = (0..<6).map { item("u\($0)", "w\($0)") }
        let pinnedSet = Set(stubs.map(\.app))
        let exactFloor = LayoutEngine.layout(stubs + labeledSix, available: 763.8, spacing: 2.6, buttonWidth: 164, mergeMode: .whenFull, defaultCompactWidth: 32, pinnedApps: pinnedSet, dividerReserve: 12.4)
        XCTAssertFalse(exactFloor.collapsedToIcons)
        XCTAssertTrue(LayoutEngine.layout(stubs + labeledSix, available: 763.7, spacing: 2.6, buttonWidth: 164, mergeMode: .whenFull, defaultCompactWidth: 32, pinnedApps: pinnedSet, dividerReserve: 12.4).collapsedToIcons)

        let many = (0..<20).map { item("app\($0)", "w\($0)") }
        let iconOverflow = LayoutEngine.layout(many, available: 300, spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertEqual(iconOverflow.items + iconOverflow.overflow, many)
    }

    func testIndependentWindowOrderSurvivesRoundTrip() throws {
        let inventory = [item("A", "a1"), item("B", "b1"), item("A", "a2"), item("C", "c1"), item("B", "b2")]
        var independent = TaskbarOrder()
        independent.reconcile(inventory)
        independent.setGrouping(false, items: inventory)
        independent.move(inventory[0], to: .init(app: "C", window: "c1", after: true), groupByApp: false)
        let restored = try JSONDecoder().decode(TaskbarOrder.self, from: JSONEncoder().encode(independent))
        XCTAssertEqual(restored.arranged(inventory, groupByApp: false).flatMap(\.windows), ["a2", "b1", "b2", "c1", "a1"])
        XCTAssertEqual(restored.arranged([inventory[0], inventory[1]], groupByApp: false).flatMap(\.windows), ["b1", "a1"])
        XCTAssertThrowsError(try JSONDecoder().decode(TaskbarOrder.self, from: Data("{broken".utf8)))
    }

    func testReorderAfterMergedSlotAnchorsOnFirstWindow() throws {
        let windows = [item("C", "c1"), item("A", "a1"), item("B", "b1"), item("A", "a2")]
        var forcedOrder = TaskbarOrder()
        forcedOrder.setGrouping(false, items: windows)
        let mergedSlots = [
            TaskbarOrderSlot(item: item("C", "c1"), minX: 0, maxX: 100),
            TaskbarOrderSlot(item: item("A", "a1", "a2"), minX: 103, maxX: 203),
            TaskbarOrderSlot(item: item("B", "b1"), minX: 206, maxX: 306),
        ]
        let dest = try XCTUnwrap(TaskbarReorder.destination(source: mergedSlots[0].item, x: 190, slots: mergedSlots, groupByApp: false))
        XCTAssertEqual(dest.target, TaskbarOrderTarget(app: "A", window: "a1", after: true))
        XCTAssertTrue(forcedOrder.move(mergedSlots[0].item, to: dest.target, groupByApp: false))
        let arranged = forcedOrder.arranged(windows, groupByApp: false)
        let layout = LayoutEngine.layout(arranged, available: 600, groupByApp: false, forcedMergedApps: ["A"])
        XCTAssertEqual(layout.items.map(\.app), ["A", "C", "B"])
    }

    func testDisplayAndSpaceFiltering() {
        let left = DisplayGeometry(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let right = DisplayGeometry(id: 2, frame: CGRect(x: 1440, y: 0, width: 1440, height: 900))
        XCTAssertEqual(Geometry.owner(of: CGRect(x: 1300, y: 100, width: 400, height: 300), displays: [left, right])?.id, 2)
        XCTAssertNil(Geometry.owner(of: CGRect(x: 5000, y: 0, width: 100, height: 100), displays: [left, right]))

        XCTAssertFalse(SpaceFilter.includes(windowSpaces: [10], activeSpace: nil, allSpaces: false))
        XCTAssertTrue(SpaceFilter.includes(windowSpaces: [], activeSpace: nil, allSpaces: true))
        XCTAssertTrue(SpaceFilter.includes(windowSpaces: [10, 20], activeSpace: 20, allSpaces: false))
        XCTAssertFalse(SpaceFilter.includes(windowSpaces: [10], activeSpace: 20, allSpaces: false))
    }

    func testOverflowScrollsToFocusedWindowOnShortScreens() {
        let wide = CGSize(width: 1600, height: 1000)
        let fourteenWide = Array(repeating: wide, count: 14)
        let twoRowOverflow = PreviewLayout(windowSizes: fourteenWide, height: 240, availableWidth: 900, availableHeight: 300)
        XCTAssertEqual(Set(twoRowOverflow.frames.map(\.minY)).count, 2)
        XCTAssertLessThanOrEqual(twoRowOverflow.size.height, 300)
        XCTAssertGreaterThan(twoRowOverflow.documentSize.width, twoRowOverflow.size.width)
        XCTAssertEqual(twoRowOverflow.initialScrollX(focusedIndex: nil), 0)
        XCTAssertGreaterThan(twoRowOverflow.initialScrollX(focusedIndex: 12), 0)
        let shortScreen = PreviewLayout(windowSizes: fourteenWide, height: 240, availableWidth: 900, availableHeight: twoRowOverflow.size.height - 1)
        XCTAssertEqual(Set(shortScreen.frames.map(\.minY)).count, 1)
        XCTAssertGreaterThan(shortScreen.initialScrollX(focusedIndex: 12), 0)
    }
}
