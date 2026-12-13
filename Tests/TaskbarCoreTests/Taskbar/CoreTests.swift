import XCTest
@testable import TaskbarCore

final class CoreTests: XCTestCase {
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

    func testForcedMergedAppsOverrideGlobalGroupingAndMergeMode() {
        let items = [
            LayoutItem(app: "com.test.alpha",windows: ["a1"]),
            LayoutItem(app: "com.test.alpha",windows: ["a2"]),
            LayoutItem(app: "com.test.beta",windows: ["b1"]),
            LayoutItem(app: "com.test.beta",windows: ["b2"])
        ]
        // Even with groupByApp == false, forced apps still merge.
        let ungrouped = LayoutEngine.layout(items,available: 1200,buttonWidth: 160,groupByApp: false,mergeMode: .never,
                                            forcedMergedApps: ["com.test.alpha"])
        XCTAssertEqual(ungrouped.items.map(\.windows),[["a1","a2"],["b1"],["b2"]])
        XCTAssertEqual(ungrouped.collapsedApps,["com.test.alpha"])

        // Under .whenFull with ample room, unforced apps unmerge while forced apps remain merged.
        let whenFull = LayoutEngine.layout(items,available: 1200,previousGroups: ["com.test.alpha","com.test.beta"],
                                           buttonWidth: 160,groupByApp: true,mergeMode: .whenFull,
                                           forcedMergedApps: ["com.test.alpha"])
        XCTAssertEqual(whenFull.items.map(\.windows),[["a1","a2"],["b1"],["b2"]])
        XCTAssertEqual(whenFull.collapsedApps,["com.test.alpha"])
    }

    func testPinnedAppsExpandWithoutForceMergeAndStubsStayCompact() {
        let items = [
            LayoutItem(app: "com.pinned.running", windows: ["p1"]),
            LayoutItem(app: "com.pinned.running", windows: ["p2"]),
            LayoutItem(app: "com.pinned.stub", windows: []),
            LayoutItem(app: "com.unpinned.app", windows: ["u1"]),
        ]
        let unmerged = LayoutEngine.layout(
            items,
            available: 900,
            spacing: 5,
            buttonWidth: 164,
            groupByApp: true,
            mergeMode: .never,
            pinnedApps: ["com.pinned.running", "com.pinned.stub"],
            stubWidths: ["com.pinned.stub": 32],
            dividerReserve: 10
        )
        XCTAssertEqual(unmerged.items.map(\.windows), [["p1"], ["p2"], [], ["u1"]])
        XCTAssertEqual(unmerged.widths, [164, 164, 32, 164])
        XCTAssertTrue(unmerged.collapsedApps.isEmpty)

        // Forced-merged iconOnly apps still use compact groupWidths in Fixed mode (preferredWidths == nil).
        let forcedCompact = LayoutEngine.layout(
            items,
            available: 900,
            spacing: 5,
            buttonWidth: 164,
            groupByApp: true,
            mergeMode: .whenFull,
            groupWidths: ["com.pinned.running": 56],
            forcedMergedApps: ["com.pinned.running"],
            pinnedApps: ["com.pinned.running", "com.pinned.stub"],
            stubWidths: ["com.pinned.stub": 32],
            dividerReserve: 10
        )
        XCTAssertEqual(forcedCompact.items.map(\.windows), [["p1", "p2"], [], ["u1"]])
        XCTAssertEqual(forcedCompact.widths, [56, 32, 164])
        XCTAssertEqual(forcedCompact.collapsedApps, ["com.pinned.running"])
    }

    func testWhenFullCollapsesPinnedAppsAndDividerReserveAffectsOverflow() {
        let items = [
            LayoutItem(app: "com.pinned.multi", windows: ["p1"]),
            LayoutItem(app: "com.pinned.multi", windows: ["p2"]),
            LayoutItem(app: "com.pinned.stub", windows: []),
            LayoutItem(app: "com.unpinned.one", windows: ["u1"]),
            LayoutItem(app: "com.unpinned.two", windows: ["u2"]),
        ]
        // Room fits [merged(100)+5, stub(32)+5, divider(10), u1(100)+5, u2(100)+5] = 362 > 340,
        // and with u1+u2: [merged(100)+5, stub(32)+5, divider(10), u1(100)+5] + 36(overflow) = 293 <= 340.
        let collapsed = LayoutEngine.layout(
            items,
            available: 340,
            spacing: 5,
            buttonWidth: 100,
            groupByApp: true,
            mergeMode: .whenFull,
            groupWidths: ["com.pinned.multi": 100],
            pinnedApps: ["com.pinned.multi", "com.pinned.stub"],
            stubWidths: ["com.pinned.stub": 32],
            dividerReserve: 10
        )
        XCTAssertEqual(collapsed.collapsedApps, ["com.pinned.multi"])
        XCTAssertEqual(collapsed.items.map(\.app), ["com.pinned.multi", "com.pinned.stub", "com.unpinned.one"])
        XCTAssertEqual(collapsed.overflow.map(\.app), ["com.unpinned.two"])

        // With room - 36 = 145, stub(37) + u1(105) = 142 would fit without dividerReserve,
        // but dividerReserve(10) pushes total to 152 > 145 so only the pinned stub stays visible.
        let pinnedOnly = LayoutEngine.layout(
            [
                LayoutItem(app: "com.pinned.stub", windows: []),
                LayoutItem(app: "com.unpinned.one", windows: ["u1"]),
                LayoutItem(app: "com.unpinned.two", windows: ["u2"]),
            ],
            available: 181,
            spacing: 5,
            buttonWidth: 100,
            mergeMode: .never,
            pinnedApps: ["com.pinned.stub"],
            stubWidths: ["com.pinned.stub": 32],
            dividerReserve: 10
        )
        XCTAssertEqual(pinnedOnly.items.map(\.app), ["com.pinned.stub"])
        XCTAssertEqual(pinnedOnly.overflow.map(\.app), ["com.unpinned.one", "com.unpinned.two"])
    }

    func testExactFitOmitsTrailingGapGroupedWidthsIgnoreWindowWidthsAndNegativeReserveClamps() {
        // Two 40pt stubs with 5pt spacing fit exactly in 85pt without overflowing.
        let exactPins = LayoutEngine.layout(
            [
                LayoutItem(app: "com.pinned.one", windows: []),
                LayoutItem(app: "com.pinned.two", windows: []),
            ],
            available: 85,
            spacing: 5,
            buttonWidth: 164,
            pinnedApps: ["com.pinned.one", "com.pinned.two"],
            stubWidths: ["com.pinned.one": 40, "com.pinned.two": 40]
        )
        XCTAssertEqual(exactPins.items.map(\.app), ["com.pinned.one", "com.pinned.two"])
        XCTAssertTrue(exactPins.overflow.isEmpty)

        // Merged groups without an entry in groupWidths keep buttonWidth rather than using preferredWidths[firstWindow].
        let grouped = LayoutEngine.layout(
            [
                LayoutItem(app: "com.test.alpha", windows: ["a1"]),
                LayoutItem(app: "com.test.alpha", windows: ["a2"]),
            ],
            available: 400,
            buttonWidth: 140,
            groupByApp: true,
            mergeMode: .always,
            preferredWidths: ["a1": 48, "a2": 96],
            groupWidths: [:]
        )
        XCTAssertEqual(grouped.widths, [140])

        // Negative dividerReserve clamps to zero instead of inflating available space.
        let clampedReserve = LayoutEngine.layout(
            [
                LayoutItem(app: "com.pinned.one", windows: ["p1"]),
                LayoutItem(app: "com.unpinned.one", windows: ["u1"]),
                LayoutItem(app: "com.unpinned.two", windows: ["u2"]),
            ],
            available: 240,
            spacing: 0,
            buttonWidth: 100,
            mergeMode: .never,
            pinnedApps: ["com.pinned.one"],
            dividerReserve: -50
        )
        XCTAssertEqual(clampedReserve.items.map(\.app), ["com.pinned.one", "com.unpinned.one"])
        XCTAssertEqual(clampedReserve.overflow.map(\.app), ["com.unpinned.two"])
    }

}
