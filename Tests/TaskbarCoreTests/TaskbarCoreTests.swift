import CoreGraphics
import XCTest
@testable import TaskbarCore

final class TaskbarCoreTests: XCTestCase {
    private func item(_ app: String, _ windows: String...) -> LayoutItem {
        LayoutItem(app: app, windows: windows)
    }

    func testWhenFullMergingHysteresisAndForcedMergedOverride() {
        let items = [item("a", "a1"), item("a", "a2"), item("b", "b1")]
        // Under When Full, labeled items compress uniformly down to 100pt before auto-merging (3*100 + 2*3 = 306).
        let compressed = LayoutEngine.layout(items, available: 400, spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertTrue(compressed.collapsedApps.isEmpty)
        XCTAssertEqual(compressed.items.map(\.windows), [["a1"], ["a2"], ["b1"]])
        XCTAssertEqual(compressed.widths.count, 3)
        XCTAssertEqual(compressed.widths[0], (400 - 6) / 3, accuracy: 0.001)
        XCTAssertFalse(compressed.collapsedToIcons)
        XCTAssertTrue(compressed.overflow.isEmpty)

        let atThreshold = LayoutEngine.layout(items, available: 306, spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertTrue(atThreshold.collapsedApps.isEmpty)
        XCTAssertEqual(atThreshold.widths, [100, 100, 100])

        // Dropping below the 100pt threshold merges "a", then compresses remaining labeled items down to 100pt before icon fallback.
        let merged = LayoutEngine.layout(items, available: 305, spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertEqual(merged.collapsedApps, ["a"])
        XCTAssertEqual(merged.items.map(\.windows), [["a1", "a2"], ["b1"]])
        XCTAssertEqual(merged.widths, [151, 151])
        XCTAssertFalse(merged.collapsedToIcons)
        XCTAssertTrue(merged.overflow.isEmpty)

        let postMergeFloor = LayoutEngine.layout(items, available: 203, spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertEqual(postMergeFloor.collapsedApps, ["a"])
        XCTAssertEqual(postMergeFloor.widths, [100, 100])
        XCTAssertFalse(postMergeFloor.collapsedToIcons)
        let postMergeIcons = LayoutEngine.layout(items, available: 202, spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertEqual(postMergeIcons.collapsedApps, ["a"])
        XCTAssertTrue(postMergeIcons.collapsedToIcons)
        XCTAssertEqual(postMergeIcons.widths, [32, 32])

        // Merge only as many multi-window apps as needed to fit at the 100pt threshold.
        let multi = [item("a", "a1"), item("a", "a2"), item("a", "a3"), item("b", "b1"), item("b", "b2"), item("c", "c1")]
        let partialMerge = LayoutEngine.layout(multi, available: 409, spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertEqual(partialMerge.collapsedApps, ["a"])
        XCTAssertEqual(partialMerge.items.map(\.windows), [["a1", "a2", "a3"], ["b1"], ["b2"], ["c1"]])
        XCTAssertEqual(partialMerge.widths, [100, 100, 100, 100])
        XCTAssertEqual(LayoutEngine.layout(multi, available: 408, spacing: 3, buttonWidth: 164, mergeMode: .whenFull).collapsedApps, ["a", "b"])

        // Hysteresis holds the merge until a spare slot at the 100pt threshold (306 + 3 + 100 = 409) fits.
        let held = LayoutEngine.layout(items, available: 408, previousGroups: ["a"], spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertEqual(held.collapsedApps, ["a"])
        XCTAssertEqual(held.widths, [164, 164])
        let recovered = LayoutEngine.layout(items, available: 409, previousGroups: ["a"], spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertTrue(recovered.collapsedApps.isEmpty)
        XCTAssertEqual(recovered.items.map(\.windows), [["a1"], ["a2"], ["b1"]])
        XCTAssertEqual(recovered.widths[0], (409 - 6) / 3, accuracy: 0.001)

        // Configured buttonWidth below 100pt caps both the merge threshold and spare-slot hysteresis (3*88 + 6 = 270; + 3 + 88 = 361).
        XCTAssertTrue(LayoutEngine.layout(items, available: 270, spacing: 3, buttonWidth: 88, mergeMode: .whenFull).collapsedApps.isEmpty)
        let narrowMerged = LayoutEngine.layout(items, available: 269, spacing: 3, buttonWidth: 88, mergeMode: .whenFull)
        XCTAssertEqual(narrowMerged.collapsedApps, ["a"])
        XCTAssertEqual(narrowMerged.widths, [88, 88])
        XCTAssertEqual(LayoutEngine.layout(items, available: 360, previousGroups: ["a"], spacing: 3, buttonWidth: 88, mergeMode: .whenFull).collapsedApps, ["a"])
        XCTAssertTrue(LayoutEngine.layout(items, available: 361, previousGroups: ["a"], spacing: 3, buttonWidth: 88, mergeMode: .whenFull).collapsedApps.isEmpty)

        // Forced-merged apps override groupByApp == false and .whenFull recovery.
        let paired = items + [item("b", "b2")]
        let ungrouped = LayoutEngine.layout(paired, available: 1200, buttonWidth: 160, groupByApp: false, mergeMode: .never, forcedMergedApps: ["a"])
        XCTAssertEqual(ungrouped.items.map(\.windows), [["a1", "a2"], ["b1"], ["b2"]])
        XCTAssertEqual(ungrouped.collapsedApps, ["a"])
        XCTAssertEqual(LayoutEngine.layout(paired, available: 1200, previousGroups: ["a", "b"], buttonWidth: 160, mergeMode: .whenFull, forcedMergedApps: ["a"]).collapsedApps, ["a"])
    }

    func testUniformCompressionMinimumFloorIconCollapseAndOverflow() {
        let mixed = [item("stub"), item("icon", "i1"), item("merged", "m1"), item("merged", "m2"), item("l1", "w1"), item("l2", "w2")]
        // Inherently compact (32+44+48) + overhead (20+10) = 154; (400-154)/2 = 123pt per labeled item.
        let compressed = LayoutEngine.layout(
            mixed, available: 400, spacing: 5, buttonWidth: 164, mergeMode: .whenFull, showMergedAppName: false,
            compactWidths: ["icon": 44, "merged": 48], defaultCompactWidth: 32,
            forcedMergedApps: ["icon", "merged"], iconOnlyApps: ["icon"], pinnedApps: ["stub", "icon"], dividerReserve: 10
        )
        XCTAssertEqual(compressed.widths, [32, 44, 48, 123, 123])
        // With showMergedAppName == true, merged item compresses uniformly: (466-106)/3 = 120pt.
        let named = LayoutEngine.layout(
            mixed, available: 466, spacing: 5, buttonWidth: 164, mergeMode: .whenFull, showMergedAppName: true,
            compactWidths: ["icon": 44, "merged": 48], defaultCompactWidth: 32,
            forcedMergedApps: ["icon", "merged"], iconOnlyApps: ["icon"], pinnedApps: ["stub", "icon"], dividerReserve: 10
        )
        XCTAssertEqual(named.widths, [32, 44, 120, 120, 120])

        // Non-terminating division and IEEE-754 exact-fit boundaries never spuriously collapse or overflow.
        let seven = (0..<7).map { item("app\($0)", "w\($0)") }
        let nonExact = LayoutEngine.layout(seven, available: 800, spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertFalse(nonExact.collapsedToIcons)
        XCTAssertTrue(nonExact.overflow.isEmpty)
        XCTAssertEqual(nonExact.widths.first ?? 0, (800 - 18) / 7, accuracy: 0.001)

        let stubs = (0..<4).map { item("p\($0)") }
        let labeledSix = (0..<6).map { item("u\($0)", "w\($0)") }
        let pinnedSet = Set(stubs.map(\.app))
        let exactFloor = LayoutEngine.layout(stubs + labeledSix, available: 763.8, spacing: 2.6, buttonWidth: 164, mergeMode: .whenFull, defaultCompactWidth: 32, pinnedApps: pinnedSet, dividerReserve: 12.4)
        XCTAssertFalse(exactFloor.collapsedToIcons)
        XCTAssertEqual(exactFloor.widths, Array(repeating: CGFloat(32), count: 4) + Array(repeating: LayoutEngine.minimumLabeledWidth, count: 6))
        XCTAssertTrue(LayoutEngine.layout(stubs + labeledSix, available: 763.7, spacing: 2.6, buttonWidth: 164, mergeMode: .whenFull, defaultCompactWidth: 32, pinnedApps: pinnedSet, dividerReserve: 12.4).collapsedToIcons)
        XCTAssertTrue(LayoutEngine.layout(stubs + labeledSix, available: 355.8, spacing: 2.6, buttonWidth: 164, mergeMode: .whenFull, defaultCompactWidth: 32, pinnedApps: pinnedSet, dividerReserve: 12.4).overflow.isEmpty)

        // Button width below minimumLabeledWidth (100) uses buttonWidth as floor.
        let five = (0..<5).map { item("app\($0)", "w\($0)") }
        XCTAssertFalse(LayoutEngine.layout(five, available: 332, spacing: 3, buttonWidth: 64, mergeMode: .whenFull).collapsedToIcons)
        XCTAssertTrue(LayoutEngine.layout(five, available: 320, spacing: 3, buttonWidth: 64, mergeMode: .whenFull).collapsedToIcons)
        let neverNarrow = LayoutEngine.layout(five, available: 260, spacing: 8, buttonWidth: 64, mergeMode: .never)
        XCTAssertEqual(neverNarrow.widths, [64, 64, 64])
        XCTAssertEqual(neverNarrow.overflow.count, 2)

        // .always/.whenFull collapse uniformly below 100pt; .never and ungrouped hold 100pt and overflow.
        let four = Array(five.prefix(4))
        for mode in [AppMergeMode.whenFull, .always] {
            let collapsed = LayoutEngine.layout(four, available: 345, spacing: 3, buttonWidth: 164, mergeMode: mode, compactWidths: ["app0": 48])
            XCTAssertTrue(collapsed.collapsedToIcons)
            XCTAssertEqual(collapsed.widths, [48, 32, 32, 32])
        }
        for (grouped, mode) in [(true, AppMergeMode.never), (false, AppMergeMode.always), (false, AppMergeMode.whenFull)] {
            let held = LayoutEngine.layout(four, available: 345, spacing: 3, buttonWidth: 164, groupByApp: grouped, mergeMode: mode)
            XCTAssertFalse(held.collapsedToIcons)
            XCTAssertEqual(held.widths, [100, 100, 100])
            XCTAssertEqual(held.overflow.map(\.app), ["app3"])
        }

        // Overflow preserves all items, respects dividerReserve, and clamps negative reserve to 0.
        let many = (0..<20).map { item("app\($0)", "w\($0)") }
        let iconOverflow = LayoutEngine.layout(many, available: 300, spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertEqual(iconOverflow.items.count, 7)
        XCTAssertEqual(iconOverflow.items + iconOverflow.overflow, many)
        XCTAssertTrue(LayoutEngine.layout(four, available: 15, spacing: 3, buttonWidth: 164, mergeMode: .whenFull).items.isEmpty)
        XCTAssertEqual(LayoutEngine.layout([item("p"), item("u1", "u1"), item("u2", "u2")], available: 157, spacing: 5, buttonWidth: 76, mergeMode: .never, compactWidths: ["p": 32], pinnedApps: ["p"], dividerReserve: 10).items.map(\.app), ["p"])
        XCTAssertEqual(LayoutEngine.layout([item("p", "p1"), item("u1", "u1"), item("u2", "u2")], available: 192, spacing: 0, buttonWidth: 76, mergeMode: .never, pinnedApps: ["p"], dividerReserve: -80).items.map(\.app), ["p", "u1"])
    }

    func testTaskbarOrderPersistenceContiguityAndReorderTargets() throws {
        let inventory = [item("A", "a1"), item("B", "b1"), item("A", "a2"), item("C", "c1"), item("B", "b2")]
        var independent = TaskbarOrder()
        independent.reconcile(inventory)
        independent.setGrouping(false, items: inventory)
        independent.move(inventory[0], to: .init(app: "C", window: "c1", after: true), groupByApp: false)
        let restored = try JSONDecoder().decode(TaskbarOrder.self, from: JSONEncoder().encode(independent))
        XCTAssertEqual(restored.arranged(inventory, groupByApp: false).flatMap(\.windows), ["a2", "b1", "b2", "c1", "a1"])
        XCTAssertEqual(restored.arranged([inventory[0], inventory[1]], groupByApp: false).flatMap(\.windows), ["b1", "a1"])
        XCTAssertThrowsError(try JSONDecoder().decode(TaskbarOrder.self, from: Data("{broken".utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(TaskbarOrder.self, from: Data("[]".utf8)))

        for source in inventory {
            for target in inventory {
                for after in [false, true] {
                    var order = TaskbarOrder()
                    order.reconcile(inventory)
                    order.move(source, to: .init(app: target.app, window: target.windows.first, after: after))
                    let arranged = order.arranged(inventory)
                    XCTAssertEqual(Set(arranged.flatMap(\.windows)), Set(inventory.flatMap(\.windows)))
                    var runs: [String] = []
                    for entry in arranged where runs.last != entry.app { runs.append(entry.app) }
                    XCTAssertEqual(runs.count, Set(runs).count)
                }
            }
        }

        // Independent reorder after forced-merged slot anchors on first window.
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
        XCTAssertEqual(LayoutEngine.layout(forcedOrder.arranged(windows, groupByApp: false), available: 600, groupByApp: false, forcedMergedApps: ["A"]).items.map(\.app), ["A", "C", "B"])

        // Grouped drag snaps cross-app to whole app boundary and allows intra-app window reorder.
        let pinnedSlots = [
            TaskbarOrderSlot(item: item("P1", "p1a"), minX: 0, maxX: 80),
            TaskbarOrderSlot(item: item("P1", "p1b"), minX: 85, maxX: 165),
            TaskbarOrderSlot(item: item("P2", "p2a"), minX: 170, maxX: 250),
            TaskbarOrderSlot(item: item("P2", "p2b"), minX: 255, maxX: 335),
        ]
        let crossApp = TaskbarReorder.destination(source: pinnedSlots[0].item, x: 260, slots: pinnedSlots, groupByApp: true)
        XCTAssertEqual(crossApp?.target, TaskbarOrderTarget(app: "P2", window: nil, after: true))
        XCTAssertEqual(crossApp?.boundaryX, 335)
        XCTAssertEqual(TaskbarReorder.destination(source: pinnedSlots[0].item, x: 140, slots: pinnedSlots, groupByApp: true)?.target, TaskbarOrderTarget(app: "P1", window: "p1b", after: true))
    }

    func testCoreModelBadgeAlignmentGeometryAndSpaceFilterContracts() {
        XCTAssertNil(AppBadgeAggregation.aggregate([]))
        XCTAssertNil(AppBadgeAggregation.aggregate(["  ", ""]))
        XCTAssertEqual(AppBadgeAggregation.aggregate(["2", "15", " 3 "]), "20")
        XCTAssertEqual(AppBadgeAggregation.aggregate(["•", "4"]), "4")
        XCTAssertEqual(AppBadgeAggregation.aggregate(["•", " "]), "•")
        XCTAssertEqual(AppBadgeAggregation.aggregate([String(Int.max), "1"]), "\(Int.max)+")

        XCTAssertEqual(TaskbarAlignment.center.origin(contentWidth: 400, panelWidth: 1000, leading: 20, trailing: 100), 300)
        XCTAssertEqual(TaskbarAlignment.center.origin(contentWidth: 400, panelWidth: 1000, leading: 20, trailing: 400), 200)
        XCTAssertEqual(TaskbarAlignment.center.origin(contentWidth: 900, panelWidth: 1000, leading: 20, trailing: 100), 20)
        XCTAssertEqual(TaskbarAlignment.left.origin(contentWidth: 400, panelWidth: 1000, leading: 20, trailing: 100), 20)

        let left = DisplayGeometry(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let right = DisplayGeometry(id: 2, frame: CGRect(x: 1440, y: 0, width: 1440, height: 900))
        XCTAssertEqual(Geometry.owner(of: CGRect(x: 1300, y: 100, width: 400, height: 300), displays: [left, right])?.id, 2)
        XCTAssertNil(Geometry.owner(of: CGRect(x: 5000, y: 0, width: 100, height: 100), displays: [left, right]))
        XCTAssertEqual(Geometry.appKitRect(CGRect(x: 10, y: 20, width: 100, height: 50), primaryHeight: 900), CGRect(x: 10, y: 830, width: 100, height: 50))

        XCTAssertFalse(SpaceFilter.includes(windowSpaces: [10], activeSpace: nil, allSpaces: false))
        XCTAssertTrue(SpaceFilter.includes(windowSpaces: [], activeSpace: nil, allSpaces: true))
        XCTAssertTrue(SpaceFilter.includes(windowSpaces: [10, 20], activeSpace: 20, allSpaces: false))
        XCTAssertFalse(SpaceFilter.includes(windowSpaces: [10], activeSpace: 20, allSpaces: false))
    }

    func testHoverPreviewLayoutSingleRowShrinkTwoRowBalanceAndInitialScroll() {
        let wide = CGSize(width: 1600, height: 1000)
        let tall = CGSize(width: 600, height: 1200)

        // Fits at configured max height in a single row.
        let spacious = PreviewLayout(windowSizes: [wide, wide], height: 240, availableWidth: 1400, availableHeight: 800)
        XCTAssertEqual(spacious.imageHeight, 240)
        XCTAssertEqual(spacious.rowCount, 1)
        XCTAssertFalse(spacious.overflowsHorizontally)
        XCTAssertEqual(spacious.initialScrollX(focusedIndex: 1), 0)

        // Shrinks uniformly preserving aspect ratios and minimumCardWidth before wrapping.
        let shrunk = PreviewLayout(windowSizes: [wide, wide, wide, wide, tall], height: 240, availableWidth: 1100, availableHeight: 800)
        XCTAssertEqual(shrunk.rowCount, 1)
        XCTAssertFalse(shrunk.overflowsHorizontally)
        XCTAssertLessThan(shrunk.imageHeight, 240)
        XCTAssertGreaterThanOrEqual(shrunk.imageHeight, PreviewLayout.automaticMinimumHeight)
        XCTAssertEqual(shrunk.frames.last?.width, CGFloat(PreviewLayout.minimumCardWidth))

        // Automatically wraps to two balanced contiguous rows at 100pt when overflowing at 100pt and vertically fits, never enlarging.
        let mixed = [CGSize(width: 2400, height: 1000), tall, tall, tall, tall]
        let twoRows = PreviewLayout(windowSizes: mixed, height: 240, availableWidth: 800, availableHeight: 800)
        XCTAssertEqual(twoRows.imageHeight, PreviewLayout.automaticMinimumHeight)
        XCTAssertEqual(twoRows.rowCount, 2)
        XCTAssertFalse(twoRows.overflowsHorizontally)
        let topY = twoRows.frames[0].minY
        let topRow = twoRows.frames.filter { $0.minY == topY }
        let bottomRow = twoRows.frames.filter { $0.minY != topY }
        XCTAssertEqual(topRow.count, 2)
        XCTAssertEqual(bottomRow.count, 3)
        XCTAssertLessThan(topRow[0].minX, topRow[1].minX)
        XCTAssertLessThan(bottomRow[0].minX, bottomRow[1].minX)

        // Overflows horizontally across automatic two rows when even two rows exceed available width.
        let fourteenWide = Array(repeating: wide, count: 14)
        let twoRowOverflow = PreviewLayout(windowSizes: fourteenWide, height: 240, availableWidth: 900, availableHeight: 800)
        XCTAssertEqual(twoRowOverflow.imageHeight, PreviewLayout.automaticMinimumHeight)
        XCTAssertEqual(twoRowOverflow.rowCount, 2)
        XCTAssertTrue(twoRowOverflow.overflowsHorizontally)
        XCTAssertEqual(twoRowOverflow.size.width, 900)
        XCTAssertGreaterThan(twoRowOverflow.documentSize.width, twoRowOverflow.size.width)
        XCTAssertEqual(twoRowOverflow.initialScrollX(focusedIndex: nil), 0)
        XCTAssertGreaterThan(twoRowOverflow.initialScrollX(focusedIndex: 12), 0)

        // Two-row wrap is suppressed when two rows at 100pt do not vertically fit.
        let shortScreen = PreviewLayout(windowSizes: fourteenWide, height: 240, availableWidth: 900, availableHeight: 300)
        XCTAssertEqual(shortScreen.rowCount, 1)
        XCTAssertEqual(shortScreen.imageHeight, PreviewLayout.automaticMinimumHeight)
        XCTAssertTrue(shortScreen.overflowsHorizontally)
    }
}
