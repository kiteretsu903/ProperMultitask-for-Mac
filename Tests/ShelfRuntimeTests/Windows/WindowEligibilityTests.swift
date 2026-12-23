import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

final class WindowEligibilityTests: XCTestCase {
    let id = WindowIdentity(pid: 42,launched: 1,windowID: 7)
    func testNewUnknownWaitsForLateServerEvidenceWithoutFlashing() {
        var history = WindowEligibilityHistory()
        XCTAssertFalse(history.includes(history.resolve(.unresolved,identity:id),identity:id,now:0))
        let resolved = history.resolve(.auxiliary,identity:id)
        XCTAssertFalse(history.includes(resolved,identity:id,now:0.1))
        XCTAssertTrue(history.isExcluded(id))
        XCTAssertFalse(history.includes(history.resolve(.unresolved,identity:id),identity:id,now:1))
        XCTAssertTrue(history.includes(history.resolve(.independent,identity:id),identity:id,now:2))
        XCTAssertFalse(history.isExcluded(id))
        XCTAssertTrue(history.includes(.unresolved,identity:id,now:3))
        _ = history.resolve(.auxiliary,identity:id)
        history.retain([])
        XCTAssertFalse(history.includes(history.resolve(.unresolved,identity:id),identity:id,now:4))
    }

    @MainActor func testWindowPreFiltersAndLaunchPolicyParity() {
        XCTAssertFalse(WindowEligibility.hasMinimumSize(CGSize(width: 79, height: 50)))
        XCTAssertFalse(WindowEligibility.hasMinimumSize(CGSize(width: 80, height: 49)))
        XCTAssertTrue(WindowEligibility.hasMinimumSize(CGSize(width: 80, height: 50)))

        XCTAssertFalse(ShelfLaunchSpacePolicy.isApplicationWindow(frame: CGRect(x: 0, y: 0, width: 1200, height: 29), layer: 0))
        XCTAssertFalse(ShelfLaunchSpacePolicy.isApplicationWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 600), layer: 25))
        XCTAssertTrue(ShelfLaunchSpacePolicy.isApplicationWindow(frame: CGRect(x: 0, y: 0, width: 80, height: 50), layer: 0))

        XCTAssertTrue(WindowEligibility.admitsSubrole(kAXStandardWindowSubrole, bundleID: "com.example.app"))
        XCTAssertTrue(WindowEligibility.admitsSubrole(kAXDialogSubrole, bundleID: "com.example.app"))
        XCTAssertTrue(WindowEligibility.admitsSubrole(nil, bundleID: "com.example.app"))
        XCTAssertTrue(WindowEligibility.admitsSubrole("", bundleID: "com.example.app"))
        XCTAssertFalse(WindowEligibility.admitsSubrole("AXUnknown", bundleID: "com.example.app"))
        XCTAssertFalse(WindowEligibility.admitsSubrole("AXFloatingWindow", bundleID: "com.example.app"))
        XCTAssertTrue(WindowEligibility.admitsSubrole("AXUnknown", bundleID: "org.videolan.vlc"))
    }

    func testSpaceDictionaryDecoding() {
        let rows: [[String: Any]] = [
            [
                "Display Identifier": "Main",
                "Current Space": ["id64": NSNumber(value: 11 as UInt64), "type": NSNumber(value: 0)],
                "Spaces": [
                    ["id64": NSNumber(value: 11 as UInt64), "type": NSNumber(value: 0)],
                    ["id64": NSNumber(value: 12 as UInt64), "type": NSNumber(value: 4)],
                    ["id64": NSNumber(value: 13 as UInt64), "type": NSNumber(value: 2)],
                ],
            ],
            [
                "Display Identifier": "Ext",
                "Current Space": ["id64": NSNumber(value: 22 as UInt64), "type": NSNumber(value: 4)],
                "Spaces": [
                    ["id64": NSNumber(value: 21 as UInt64), "type": NSNumber(value: 0)],
                ],
            ],
            [
                "Display Identifier": "Weird",
                "Current Space": ["id64": NSNumber(value: 33 as UInt64), "type": NSNumber(value: 99)],
            ],
        ]

        let active = PrivateWindowAPI.decodeActiveSpaces(rows)
        XCTAssertEqual(active["Main"], ActiveSpace(id: 11, kind: .desktop))
        XCTAssertEqual(active["Ext"], ActiveSpace(id: 22, kind: .fullscreen))
        XCTAssertEqual(active["Weird"], ActiveSpace(id: 33, kind: .unknown))

        let desktops = PrivateWindowAPI.decodeDesktopSpaces(rows)
        XCTAssertEqual(desktops["Main"], [11])
        XCTAssertEqual(desktops["Ext"], [21])
        XCTAssertNil(desktops["Weird"])
    }

    func testConfirmedClearWindowRemainsExcludedAcrossAllowAndUnavailable() throws {
        var admission = ContentWindowAdmission()
        XCTAssertEqual(admission.inspection(for: id), .inspect)
        for round in 0..<6 {
            XCTAssertEqual(admission.inspection(for: id), .inspect)
            let decision = admission.includes(id, suspect: true, onScreen: true, hidden: false, minimized: false, now: Double(round) * 2)
            XCTAssertFalse(decision.include)
            let token = try XCTUnwrap(decision.request)
            XCTAssertTrue(admission.complete(id, token: token, evidence: .clear, now: Double(round) * 2))
        }
        XCTAssertEqual(admission.inspection(for: id), .confirmedClear)
        admission.allow(id)
        XCTAssertEqual(admission.inspection(for: id), .confirmedClear, "AX rescan allow() must not erase confirmed transparency")
        XCTAssertFalse(admission.reconsiderConfirmedClear(id, positiveStructure: false))
        XCTAssertEqual(admission.inspection(for: id), .confirmedClear)
        let next = admission.includes(id, suspect: true, onScreen: true, hidden: false, minimized: false, now: 20)
        XCTAssertFalse(next.include)
        XCTAssertNil(next.request)

        admission.invalidate(id)
        XCTAssertEqual(admission.inspection(for: id), .exclude)
        admission.allow(id)
        XCTAssertEqual(admission.inspection(for: id), .confirmedClear)

        XCTAssertTrue(admission.reconsiderConfirmedClear(id, positiveStructure: true))
        XCTAssertEqual(admission.inspection(for: id), .include, "Positive AX structural change must reopen confirmed-clear window")
        admission.retain([])
        XCTAssertEqual(admission.inspection(for: id), .inspect)
    }

    func testContentInspectionSuspectChecksButtonsBeforeChildrenAndReusesFacts() {
        // Non-standard subrole short-circuits before any AX attribute query.
        var queriedButtons: [String] = []
        var queriedChildren = 0
        XCTAssertFalse(WindowEligibility.isContentInspectionSuspect(
            subrole: kAXDialogSubrole,
            facts: WindowEligibilityFacts(),
            buttonAbsent: { queriedButtons.append($0); return true },
            hasEmptyChildren: { queriedChildren += 1; return true }
        ))
        XCTAssertTrue(queriedButtons.isEmpty)
        XCTAssertEqual(queriedChildren, 0)

        // Already-read closeAbsent == false short-circuits without any button or children queries.
        var decoratedFacts = WindowEligibilityFacts()
        decoratedFacts.closeAbsent = false
        XCTAssertFalse(WindowEligibility.isContentInspectionSuspect(
            subrole: kAXStandardWindowSubrole,
            facts: decoratedFacts,
            buttonAbsent: { queriedButtons.append($0); return true },
            hasEmptyChildren: { queriedChildren += 1; return true }
        ))
        XCTAssertTrue(queriedButtons.isEmpty)
        XCTAssertEqual(queriedChildren, 0)

        // Uncached standard window with a close button stops at close button and skips AXChildren.
        XCTAssertFalse(WindowEligibility.isContentInspectionSuspect(
            subrole: kAXStandardWindowSubrole,
            facts: WindowEligibilityFacts(),
            buttonAbsent: { attr in
                queriedButtons.append(attr)
                return attr == kAXCloseButtonAttribute ? false : true
            },
            hasEmptyChildren: { queriedChildren += 1; return true }
        ))
        XCTAssertEqual(queriedButtons, [kAXCloseButtonAttribute])
        XCTAssertEqual(queriedChildren, 0)

        // Unknown button read (nil) fails open without querying AXChildren.
        queriedButtons = []
        XCTAssertFalse(WindowEligibility.isContentInspectionSuspect(
            subrole: kAXStandardWindowSubrole,
            facts: WindowEligibilityFacts(),
            buttonAbsent: { attr in
                queriedButtons.append(attr)
                return attr == kAXMinimizeButtonAttribute ? nil : true
            },
            hasEmptyChildren: { queriedChildren += 1; return true }
        ))
        XCTAssertEqual(queriedButtons, [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute])
        XCTAssertEqual(queriedChildren, 0)

        // All 3 standard buttons already known absent reuses facts and only then queries AXChildren.
        var undecoratedFacts = WindowEligibilityFacts()
        undecoratedFacts.closeAbsent = true
        undecoratedFacts.minimizeAbsent = true
        undecoratedFacts.zoomAbsent = true
        queriedButtons = []
        XCTAssertTrue(WindowEligibility.isContentInspectionSuspect(
            subrole: kAXStandardWindowSubrole,
            facts: undecoratedFacts,
            buttonAbsent: { queriedButtons.append($0); return true },
            hasEmptyChildren: { queriedChildren += 1; return true }
        ))
        XCTAssertTrue(queriedButtons.isEmpty)
        XCTAssertEqual(queriedChildren, 1)

        XCTAssertFalse(WindowEligibility.isContentInspectionSuspect(
            subrole: kAXStandardWindowSubrole,
            facts: undecoratedFacts,
            buttonAbsent: { queriedButtons.append($0); return true },
            hasEmptyChildren: { queriedChildren += 1; return false }
        ))
        XCTAssertTrue(queriedButtons.isEmpty)
        XCTAssertEqual(queriedChildren, 2)
    }

    func testConfirmedClearPositiveStructureChecksButtonsBeforeChildrenAndReusesFacts() {
        var queriedButtons: [String] = []
        var queriedChildren = 0
        var decoratedFacts = WindowEligibilityFacts()
        decoratedFacts.closeAbsent = false
        XCTAssertTrue(WindowEligibility.hasConfirmedClearPositiveStructure(
            minimized: false,
            subrole: kAXStandardWindowSubrole,
            facts: decoratedFacts,
            hasButton: { queriedButtons.append($0); return false },
            hasChildren: { queriedChildren += 1; return false }
        ))
        XCTAssertTrue(queriedButtons.isEmpty)
        XCTAssertEqual(queriedChildren, 0)

        var undecoratedFacts = WindowEligibilityFacts()
        undecoratedFacts.closeAbsent = true
        undecoratedFacts.minimizeAbsent = true
        undecoratedFacts.zoomAbsent = true
        XCTAssertFalse(WindowEligibility.hasConfirmedClearPositiveStructure(
            minimized: false,
            subrole: kAXStandardWindowSubrole,
            facts: undecoratedFacts,
            hasButton: { queriedButtons.append($0); return true },
            hasChildren: { queriedChildren += 1; return false }
        ))
        XCTAssertTrue(queriedButtons.isEmpty)
        XCTAssertEqual(queriedChildren, 1)
    }
}
