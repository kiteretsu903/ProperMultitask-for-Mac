import XCTest
@testable import TaskbarCore

final class ShelfApplePresetTests: XCTestCase {
    private let safari = "com.apple.Safari"
    private let mail = "com.apple.mail"
    private let terminal = "com.apple.Terminal"
    private let calculator = "com.apple.calculator"
    private let other = "folder:apple-other"

    func testMixedFoldersKeepMembershipIdentityAndUserOrder() throws {
        let original = ShelfArrangement(
            root: ["own.z", "folder:work", terminal, mail, "missing", safari, "folder:empty", "own.a"],
            folders: [
                "folder:work": .init(name: "仕事", apps: [calculator, "own.child", "com.apple.Notes"]),
                "folder:empty": .init(name: "Empty", apps: []),
                "folder:orphan": .init(name: "Orphan", apps: ["unavailable.child"])
            ]
        )
        let result = ShelfApplePreset.apply(to: original, installedIDs: [calculator, safari, mail, terminal, "com.apple.Notes", "new.app"])
        XCTAssertEqual(result.layout.root, [safari, mail, other, "own.z", "folder:work", "missing", "folder:empty", "own.a"])
        XCTAssertEqual(result.layout.folders[other], .init(name: "Other", apps: [terminal]))
        for (id, folder) in original.folders { XCTAssertEqual(result.layout.folders[id], folder) }
        XCTAssertEqual(result.firstUserID, "own.z")
        XCTAssertEqual(appCounts(result.layout), appCounts(original))
        XCTAssertEqual(original.root.first, "own.z")
        try result.layout.validate()
    }

    func testExplicitNativeOrderDoesNotDependOnInventoryOrRootOrder() throws {
        let expected = [
            safari, mail, "com.apple.FaceTime", "com.apple.MobileSMS", "com.apple.Maps",
            "com.apple.findmy", "com.apple.Photos", "com.apple.AddressBook", "com.apple.iCal",
            "com.apple.reminders", "com.apple.Notes", "com.apple.freeform", "com.apple.TV",
            "com.apple.Music", "com.apple.podcasts", "com.apple.iBooksX", "com.apple.AppStore",
            "com.apple.systempreferences", "com.apple.Passwords", "com.apple.Home",
            "com.apple.ScreenContinuity", "com.apple.news", "com.apple.stocks", "com.apple.weather",
            "com.apple.clock", "com.apple.VoiceMemos", "com.apple.journal", "com.apple.games",
            "com.apple.mobilephone", "com.apple.GenerativePlaygroundApp"
        ]
        let original = ShelfArrangement(root: ["own"] + expected.reversed())
        let result = ShelfApplePreset.apply(to: original, installedIDs: expected + [safari])
        XCTAssertEqual(result.layout.root, expected + ["own"])
        XCTAssertEqual(result.firstUserID, "own")
        XCTAssertTrue(result.layout.folders.isEmpty)
        try result.layout.validate()
    }

    func testUtilitiesHaveCuratedOrderAndUnknownAppleIDsStayWithUserApps() {
        let original = ShelfArrangement(root: [calculator, "com.apple.unknown", "own", terminal, "com.apple.SafariTechnologyPreview"])
        let result = ShelfApplePreset.apply(to: original, installedIDs: original.root)
        XCTAssertEqual(result.layout.root, [other, "com.apple.unknown", "own", "com.apple.SafariTechnologyPreview"])
        XCTAssertEqual(result.layout.folders[other]?.apps, [terminal, calculator])
        XCTAssertEqual(result.firstUserID, "com.apple.unknown")
        XCTAssertEqual(appCounts(result.layout), appCounts(original))
    }

    func testEmptyLayoutDoesNotPopulateFromInventoryOrCreateEmptyOther() {
        let result = ShelfApplePreset.apply(to: .init(), installedIDs: [safari, terminal, "own"])
        XCTAssertEqual(result.layout, ShelfArrangement())
        XCTAssertNil(result.firstUserID)
    }

    func testNativeUtilityIDsUseExactCaseAndSpelling() {
        let utilities = [
            "com.apple.SystemProfiler", "com.apple.MigrateAssistant", "com.apple.audio.AudioMIDISetup",
            "com.apple.screenshot.launcher", "com.apple.ScreenSharing", "com.apple.Magnifier",
            "com.apple.Chess", "com.apple.grapher"
        ]
        let result = ShelfApplePreset.apply(to: .init(root: utilities.reversed()), installedIDs: utilities)
        XCTAssertEqual(result.layout.root, [other])
        XCTAssertEqual(result.layout.folders[other]?.apps, utilities)
        XCTAssertNil(result.firstUserID)
    }

    func testMissingInventoryPreservesLayoutAndUnavailableRootOrder() {
        let original = ShelfArrangement(root: ["own", mail, terminal, safari])
        let missing = ShelfApplePreset.apply(to: original, installedIDs: [])
        XCTAssertEqual(missing.layout, original)
        XCTAssertEqual(missing.firstUserID, "own")
        let partial = ShelfApplePreset.apply(to: original, installedIDs: [safari])
        XCTAssertEqual(partial.layout.root, [safari, "own", mail, terminal])
        XCTAssertTrue(partial.layout.folders.isEmpty)
        XCTAssertEqual(partial.firstUserID, "own")
    }

    func testCollisionIncludesOrphansAndUsesStableUniqueSuffix() throws {
        let original = ShelfArrangement(
            root: ["folder:apple-other", "own", terminal, safari],
            folders: [
                "folder:apple-other": .init(name: "My tools", apps: [calculator]),
                "folder:apple-other:2": .init(name: "Orphan", apps: ["orphan.app"])
            ]
        )
        let installed = [safari, terminal, calculator, "folder:apple-other:3"]
        let result = ShelfApplePreset.apply(to: original, installedIDs: installed)
        XCTAssertEqual(result.layout.root, [safari, "folder:apple-other:4", other, "own"])
        XCTAssertEqual(result.firstUserID, other)
        for (id, folder) in original.folders { XCTAssertEqual(result.layout.folders[id], folder) }
        XCTAssertEqual(result.layout, ShelfApplePreset.apply(to: original, installedIDs: installed.reversed()).layout)
        let repeated = ShelfApplePreset.apply(to: result.layout, installedIDs: installed)
        XCTAssertEqual(repeated.layout, result.layout)
        XCTAssertEqual(repeated.firstUserID, result.firstUserID)
        XCTAssertEqual(appCounts(result.layout), appCounts(original))
        try result.layout.validate()
    }

    func testIdempotenceWithAndWithoutUserItemsAndWithoutPadding() throws {
        for root in [[terminal, "own", safari, calculator], [terminal, safari], [safari], [terminal]] {
            let first = ShelfApplePreset.apply(to: .init(root: root), installedIDs: root)
            let second = ShelfApplePreset.apply(to: first.layout, installedIDs: root.reversed())
            XCTAssertEqual(second.layout, first.layout)
            XCTAssertEqual(second.firstUserID, first.firstUserID)
            XCTAssertEqual(first.firstUserID, root.contains("own") ? "own" : nil)
            XCTAssertEqual(first.layout.root.count, (root.contains(safari) ? 1 : 0) + (root.contains(terminal) ? 1 : 0) + (root.contains("own") ? 1 : 0))
            try first.layout.validate()
        }
    }

    func testExistingOtherFolderIsNeverMergedRenamedOrRepositioned() {
        let original = ShelfArrangement(
            root: ["own", other, terminal, safari],
            folders: [other: .init(name: "Other", apps: [calculator])]
        )
        let result = ShelfApplePreset.apply(to: original, installedIDs: [safari, terminal, calculator])
        XCTAssertEqual(result.layout.root, [safari, "folder:apple-other:2", "own", other])
        XCTAssertEqual(result.layout.folders[other], original.folders[other])
        XCTAssertEqual(result.firstUserID, "own")
    }

    func testVersionAndOrphanMembershipArePreserved() {
        var original = ShelfArrangement(
            root: ["own", terminal, safari],
            folders: ["folder:orphan": .init(name: "Saved", apps: [terminal, mail])]
        )
        original.version = 7
        let result = ShelfApplePreset.apply(to: original, installedIDs: [safari, terminal, mail])
        XCTAssertEqual(result.layout.version, 7)
        XCTAssertEqual(result.layout.root, [safari, "own", terminal])
        XCTAssertEqual(result.layout.folders, original.folders)
        XCTAssertEqual(appCounts(result.layout), appCounts(original))
    }

    private func appCounts(_ layout: ShelfArrangement) -> [String: Int] {
        let apps = layout.root.filter { layout.folders[$0] == nil }
            + layout.folders.values.flatMap { $0.apps }
        return apps.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }
}
