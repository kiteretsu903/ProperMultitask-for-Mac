import XCTest
@testable import TaskbarCore

final class CoreTests: XCTestCase {
    func testWhenFullMergesBeforeCompressingAndRecoversWithHysteresis() {
        let items = [
            LayoutItem(app: "com.test.alpha", windows: ["a1"]),
            LayoutItem(app: "com.test.alpha", windows: ["a2"]),
            LayoutItem(app: "com.test.beta", windows: ["b1"]),
        ]
        // Unmerged needs 3*164 + 2*3 = 498 > 400; merging alpha drops it to 2*164 + 3 = 331 <= 400 without compressing.
        let merged = LayoutEngine.layout(items, available: 400, spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertEqual(merged.collapsedApps, ["com.test.alpha"])
        XCTAssertEqual(merged.items.map(\.windows), [["a1", "a2"], ["b1"]])
        XCTAssertEqual(merged.widths, [164, 164])
        XCTAssertFalse(merged.collapsedToIcons)
        XCTAssertTrue(merged.overflow.isEmpty)

        // Hysteresis holds the previous merge until a spare button slot (498 + 3 + 164 = 665) fits.
        let held = LayoutEngine.layout(items, available: 550, previousGroups: ["com.test.alpha"], spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertEqual(held.collapsedApps, ["com.test.alpha"])
        XCTAssertEqual(held.widths, [164, 164])

        let recovered = LayoutEngine.layout(items, available: 665, previousGroups: ["com.test.alpha"], spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertTrue(recovered.collapsedApps.isEmpty)
        XCTAssertEqual(recovered.items.map(\.windows), [["a1"], ["a2"], ["b1"]])
        XCTAssertEqual(recovered.widths, [164, 164, 164])
    }

    func testForcedMergedAppsOverrideGlobalGroupingAndMergeMode() {
        let items = [
            LayoutItem(app: "com.test.alpha", windows: ["a1"]),
            LayoutItem(app: "com.test.alpha", windows: ["a2"]),
            LayoutItem(app: "com.test.beta", windows: ["b1"]),
            LayoutItem(app: "com.test.beta", windows: ["b2"]),
        ]
        // Even with groupByApp == false, forced apps still merge.
        let ungrouped = LayoutEngine.layout(
            items,
            available: 1200,
            buttonWidth: 160,
            groupByApp: false,
            mergeMode: .never,
            forcedMergedApps: ["com.test.alpha"]
        )
        XCTAssertEqual(ungrouped.items.map(\.windows), [["a1", "a2"], ["b1"], ["b2"]])
        XCTAssertEqual(ungrouped.collapsedApps, ["com.test.alpha"])

        // Under .whenFull with ample room, unforced apps unmerge while forced apps remain merged.
        let whenFull = LayoutEngine.layout(
            items,
            available: 1200,
            previousGroups: ["com.test.alpha", "com.test.beta"],
            buttonWidth: 160,
            groupByApp: true,
            mergeMode: .whenFull,
            forcedMergedApps: ["com.test.alpha"]
        )
        XCTAssertEqual(whenFull.items.map(\.windows), [["a1", "a2"], ["b1"], ["b2"]])
        XCTAssertEqual(whenFull.collapsedApps, ["com.test.alpha"])
    }

    func testUniformLabeledCompressionKeepsInherentlyCompactItemsFixed() {
        let items = [
            LayoutItem(app: "com.pinned.stub", windows: []),
            LayoutItem(app: "com.pinned.icon", windows: ["i1"]),
            LayoutItem(app: "com.merged.app", windows: ["m1"]),
            LayoutItem(app: "com.merged.app", windows: ["m2"]),
            LayoutItem(app: "com.labeled.one", windows: ["l1"]),
            LayoutItem(app: "com.labeled.two", windows: ["l2"]),
        ]
        // Inherently compact: stub(32) + iconOnly(44) + merged-without-name(48) = 124.
        // Overhead: 4 gaps * 5 = 20, dividerReserve = 10 -> fixedSum = 154.
        // Room 400 -> (400 - 154) / 2 = 123pt per labeled item (between 76pt and 164pt).
        let compressed = LayoutEngine.layout(
            items,
            available: 400,
            spacing: 5,
            buttonWidth: 164,
            mergeMode: .whenFull,
            showMergedAppName: false,
            compactWidths: ["com.pinned.icon": 44, "com.merged.app": 48],
            defaultCompactWidth: 32,
            forcedMergedApps: ["com.pinned.icon", "com.merged.app"],
            iconOnlyApps: ["com.pinned.icon"],
            pinnedApps: ["com.pinned.stub", "com.pinned.icon"],
            dividerReserve: 10
        )
        XCTAssertFalse(compressed.collapsedToIcons)
        XCTAssertTrue(compressed.overflow.isEmpty)
        XCTAssertEqual(compressed.widths, [32, 44, 48, 123, 123])

        // With showMergedAppName == true, the merged app is labeled and compresses uniformly with other labeled items.
        // fixedSum = 32 + 44 + 20 + 10 = 106; room 466 -> (466 - 106) / 3 = 120pt each.
        let namedMerged = LayoutEngine.layout(
            items,
            available: 466,
            spacing: 5,
            buttonWidth: 164,
            mergeMode: .whenFull,
            showMergedAppName: true,
            compactWidths: ["com.pinned.icon": 44, "com.merged.app": 48],
            defaultCompactWidth: 32,
            forcedMergedApps: ["com.pinned.icon", "com.merged.app"],
            iconOnlyApps: ["com.pinned.icon"],
            pinnedApps: ["com.pinned.stub", "com.pinned.icon"],
            dividerReserve: 10
        )
        XCTAssertFalse(namedMerged.collapsedToIcons)
        XCTAssertTrue(namedMerged.overflow.isEmpty)
        XCTAssertEqual(namedMerged.widths, [32, 44, 120, 120, 120])

        // Non-terminating division during Stage 2 compression never triggers spurious overflow from floating-point rounding.
        let sevenItems = (0..<7).map { LayoutItem(app: "app\($0)", windows: ["w\($0)"]) }
        let nonExact = LayoutEngine.layout(sevenItems, available: 800, spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertFalse(nonExact.collapsedToIcons)
        XCTAssertTrue(nonExact.overflow.isEmpty)
        XCTAssertEqual(nonExact.items.count, 7)
        for w in nonExact.widths {
            XCTAssertEqual(w, (800 - 18) / 7, accuracy: 0.001)
        }
    }

    func testButtonWidthBelowMinimumLabeledFloorUsesButtonWidthAsFloor() {
        let items = (0..<5).map { LayoutItem(app: "app\($0)", windows: ["w\($0)"]) }
        // At 64pt (< 76pt), 5 * 64 + 4 * 3 = 332 fits cleanly at 64pt.
        let exact = LayoutEngine.layout(items, available: 332, spacing: 3, buttonWidth: 64, mergeMode: .whenFull)
        XCTAssertFalse(exact.collapsedToIcons)
        XCTAssertTrue(exact.overflow.isEmpty)
        XCTAssertEqual(exact.widths, Array(repeating: 64, count: 5))

        // Dropping below 332 crosses the min(64, 76) = 64pt floor: When Full collapses directly to icons.
        let collapsed = LayoutEngine.layout(items, available: 320, spacing: 3, buttonWidth: 64, mergeMode: .whenFull)
        XCTAssertTrue(collapsed.collapsedToIcons)
        XCTAssertTrue(collapsed.overflow.isEmpty)
        XCTAssertEqual(collapsed.widths, Array(repeating: 32, count: 5))

        // Under Never, dropping below 64pt holds at 64pt without collapsing to icons and overflows instead.
        // Budget = 260 - 36 = 224; each item + gap = 72 -> 3 visible, 2 overflow.
        let neverOverflow = LayoutEngine.layout(items, available: 260, spacing: 8, buttonWidth: 64, mergeMode: .never)
        XCTAssertFalse(neverOverflow.collapsedToIcons)
        XCTAssertEqual(neverOverflow.widths, [64, 64, 64])
        XCTAssertEqual(neverOverflow.overflow.count, 2)

        // At 80pt (Settings.buttonWidthRange.lowerBound > 76pt), When Full still compresses down to 76pt before collapsing.
        let narrowed = LayoutEngine.layout(items, available: 392, spacing: 3, buttonWidth: 80, mergeMode: .whenFull)
        XCTAssertFalse(narrowed.collapsedToIcons)
        XCTAssertTrue(narrowed.overflow.isEmpty)
        XCTAssertEqual(narrowed.widths, Array(repeating: 76, count: 5))

        let belowFloor = LayoutEngine.layout(items, available: 391, spacing: 3, buttonWidth: 80, mergeMode: .whenFull)
        XCTAssertTrue(belowFloor.collapsedToIcons)
        XCTAssertEqual(belowFloor.widths, Array(repeating: 32, count: 5))
    }

    func testUniformIconCollapseForAlwaysAndWhenFullButNotNeverOrUngrouped() {
        let items = [
            LayoutItem(app: "com.test.a", windows: ["a1"]),
            LayoutItem(app: "com.test.b", windows: ["b1"]),
            LayoutItem(app: "com.test.c", windows: ["c1"]),
            LayoutItem(app: "com.test.d", windows: ["d1"]),
        ]
        // Available 400 compresses to (400 - 9) / 4 = 97.75pt (between 76pt and 104pt), staying labeled.
        let narrowed = LayoutEngine.layout(items, available: 400, spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertFalse(narrowed.collapsedToIcons)
        XCTAssertTrue(narrowed.overflow.isEmpty)
        XCTAssertEqual(narrowed.widths, Array(repeating: 97.75, count: 4))

        // 4 * 76 + 3 * 3 = 313; available 300 forces compressed = (300 - 9) / 4 = 72.75 < 76.
        for mode in [AppMergeMode.whenFull, AppMergeMode.always] {
            let collapsed = LayoutEngine.layout(
                items,
                available: 300,
                spacing: 3,
                buttonWidth: 164,
                groupByApp: true,
                mergeMode: mode,
                compactWidths: ["com.test.a": 48],
                defaultCompactWidth: 32
            )
            XCTAssertTrue(collapsed.collapsedToIcons)
            XCTAssertTrue(collapsed.overflow.isEmpty)
            XCTAssertEqual(collapsed.widths, [48, 32, 32, 32])
        }

        // Never and groupByApp == false hold labeled items at 76pt and overflow instead of collapsing to icons.
        // Budget = 300 - 36 = 264; each item + gap = 79 -> 3 * 79 = 237 <= 264, 4 * 79 = 316 > 264.
        for (groupByApp, mode) in [(true, AppMergeMode.never), (false, AppMergeMode.always), (false, AppMergeMode.whenFull)] {
            let held = LayoutEngine.layout(
                items,
                available: 300,
                spacing: 3,
                buttonWidth: 164,
                groupByApp: groupByApp,
                mergeMode: mode
            )
            XCTAssertFalse(held.collapsedToIcons)
            XCTAssertEqual(held.widths, [76, 76, 76])
            XCTAssertEqual(held.items.map(\.app), ["com.test.a", "com.test.b", "com.test.c"])
            XCTAssertEqual(held.overflow.map(\.app), ["com.test.d"])
        }
    }

    func testOverflowFallbackDividerReserveExactFitAndNegativeReserveClamping() {
        // Icon-only collapse still overflows when even compact widths exceed available space.
        let many = (0..<20).map { LayoutItem(app: "app\($0)", windows: ["w\($0)"]) }
        // Budget = 300 - 36 = 264; each compact item + gap = 35 -> 7 * 35 = 245 <= 264, 8 * 35 = 280 > 264.
        let iconOverflow = LayoutEngine.layout(many, available: 300, spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertTrue(iconOverflow.collapsedToIcons)
        XCTAssertEqual(iconOverflow.items.count, 7)
        XCTAssertEqual(iconOverflow.widths, Array(repeating: 32, count: 7))
        XCTAssertEqual(iconOverflow.items + iconOverflow.overflow, many)
        XCTAssertLessThanOrEqual(iconOverflow.widths.reduce(0, +) + CGFloat(iconOverflow.items.count) * 3 + 36, 300)

        // Very narrow room (< 36pt overflow button) fits zero visible items without losing any.
        let tiny = LayoutEngine.layout(Array(many.prefix(4)), available: 15, spacing: 3, buttonWidth: 164, mergeMode: .whenFull)
        XCTAssertTrue(tiny.items.isEmpty)
        XCTAssertEqual(tiny.overflow.count, 4)

        // Divider reserve is accounted for during overflow: room - 36 = 121, stub(37) + u1(81) = 118,
        // plus dividerReserve(10) = 128 > 121, so only the pinned stub stays visible.
        let pinnedOnly = LayoutEngine.layout(
            [
                LayoutItem(app: "com.pinned.stub", windows: []),
                LayoutItem(app: "com.unpinned.one", windows: ["u1"]),
                LayoutItem(app: "com.unpinned.two", windows: ["u2"]),
            ],
            available: 157,
            spacing: 5,
            buttonWidth: 76,
            mergeMode: .never,
            compactWidths: ["com.pinned.stub": 32],
            pinnedApps: ["com.pinned.stub"],
            dividerReserve: 10
        )
        XCTAssertFalse(pinnedOnly.collapsedToIcons)
        XCTAssertEqual(pinnedOnly.items.map(\.app), ["com.pinned.stub"])
        XCTAssertEqual(pinnedOnly.overflow.map(\.app), ["com.unpinned.one", "com.unpinned.two"])

        // Two 40pt stubs with 5pt spacing fit exactly in 85pt without trailing gap overflow.
        let exactPins = LayoutEngine.layout(
            [
                LayoutItem(app: "com.pinned.one", windows: []),
                LayoutItem(app: "com.pinned.two", windows: []),
            ],
            available: 85,
            spacing: 5,
            buttonWidth: 164,
            compactWidths: ["com.pinned.one": 40, "com.pinned.two": 40],
            pinnedApps: ["com.pinned.one", "com.pinned.two"]
        )
        XCTAssertEqual(exactPins.items.map(\.app), ["com.pinned.one", "com.pinned.two"])
        XCTAssertTrue(exactPins.overflow.isEmpty)

        // Negative dividerReserve clamps to zero instead of inflating available space.
        let clampedReserve = LayoutEngine.layout(
            [
                LayoutItem(app: "com.pinned.one", windows: ["p1"]),
                LayoutItem(app: "com.unpinned.one", windows: ["u1"]),
                LayoutItem(app: "com.unpinned.two", windows: ["u2"]),
            ],
            available: 192,
            spacing: 0,
            buttonWidth: 76,
            mergeMode: .never,
            pinnedApps: ["com.pinned.one"],
            dividerReserve: -80
        )
        XCTAssertEqual(clampedReserve.items.map(\.app), ["com.pinned.one", "com.unpinned.one"])
        XCTAssertEqual(clampedReserve.overflow.map(\.app), ["com.unpinned.two"])
    }

    func testFractionalExactFitBoundariesTolerateIEEE754Rounding() {
        let pinnedStubs = (0..<4).map { LayoutItem(app: "com.pinned.\($0)", windows: []) }
        let labeled = (0..<6).map { LayoutItem(app: "com.unpinned.\($0)", windows: ["w\($0)"]) }
        let items = pinnedStubs + labeled
        let pinnedApps = Set(pinnedStubs.map(\.app))

        // 4*32 + 6*76 + 9*2.6 + 12.4 = 619.8 exactly, but IEEE-754 yields 75.99999999999999 < 76.
        let exactFloor = LayoutEngine.layout(
            items,
            available: 619.8,
            spacing: 2.6,
            buttonWidth: 164,
            mergeMode: .whenFull,
            defaultCompactWidth: 32,
            pinnedApps: pinnedApps,
            dividerReserve: 12.4
        )
        XCTAssertFalse(exactFloor.collapsedToIcons)
        XCTAssertTrue(exactFloor.overflow.isEmpty)
        XCTAssertEqual(exactFloor.widths, Array(repeating: 32, count: 4) + Array(repeating: 76, count: 6))

        // Genuinely below the exact floor still collapses uniformly to icon-only.
        let belowFloor = LayoutEngine.layout(
            items,
            available: 619.7,
            spacing: 2.6,
            buttonWidth: 164,
            mergeMode: .whenFull,
            defaultCompactWidth: 32,
            pinnedApps: pinnedApps,
            dividerReserve: 12.4
        )
        XCTAssertTrue(belowFloor.collapsedToIcons)
        XCTAssertTrue(belowFloor.overflow.isEmpty)
        XCTAssertEqual(belowFloor.widths, Array(repeating: 32, count: 10))

        // Exact fractional compact fit (10*32 + 9*2.6 + 12.4 = 355.8) does not spuriously overflow.
        let exactCompact = LayoutEngine.layout(
            items,
            available: 355.8,
            spacing: 2.6,
            buttonWidth: 164,
            mergeMode: .whenFull,
            defaultCompactWidth: 32,
            pinnedApps: pinnedApps,
            dividerReserve: 12.4
        )
        XCTAssertTrue(exactCompact.collapsedToIcons)
        XCTAssertTrue(exactCompact.overflow.isEmpty)
        XCTAssertEqual(exactCompact.items.count, 10)
    }
}
