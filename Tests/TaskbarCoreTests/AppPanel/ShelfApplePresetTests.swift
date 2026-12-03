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
        XCTAssertEqual(result.root, [safari, mail, other, "own.z", "folder:work", "missing", "folder:empty", "own.a"])
        XCTAssertEqual(result.folders[other], .init(name: "Other", apps: [terminal]))
        for (id, folder) in original.folders { XCTAssertEqual(result.folders[id], folder) }
        XCTAssertEqual(appCounts(result), appCounts(original))
        try result.validate()
    }

    func testUtilitiesHaveCuratedOrderAndUnknownAppleIDsStayWithUserApps() {
        let original = ShelfArrangement(root: [calculator, "com.apple.unknown", "own", terminal, "com.apple.SafariTechnologyPreview", "com.apple.terminal"])
        let result = ShelfApplePreset.apply(to: original, installedIDs: original.root)
        XCTAssertEqual(result.root, [other, "com.apple.unknown", "own", "com.apple.SafariTechnologyPreview", "com.apple.terminal"])
        XCTAssertEqual(result.folders[other]?.apps, [terminal, calculator])
        XCTAssertEqual(appCounts(result), appCounts(original))
    }

    func testEmptyLayoutDoesNotPopulateFromInventoryOrCreateEmptyOther() {
        let result = ShelfApplePreset.apply(to: .init(), installedIDs: [safari, terminal, "own"])
        XCTAssertEqual(result, ShelfArrangement())
    }

    func testMissingInventoryPreservesLayoutAndUnavailableRootOrder() {
        let original = ShelfArrangement(root: ["own", mail, terminal, safari])
        let missing = ShelfApplePreset.apply(to: original, installedIDs: [])
        XCTAssertEqual(missing, original)
        let partial = ShelfApplePreset.apply(to: original, installedIDs: [safari])
        XCTAssertEqual(partial.root, [safari, "own", mail, terminal])
        XCTAssertTrue(partial.folders.isEmpty)
    }

    func testCollisionIncludesOrphansAndUsesStableUniqueSuffix() throws {
        for name in ["My tools", "Other"] {
            let original = ShelfArrangement(
                root: ["folder:apple-other", "own", terminal, safari],
                folders: [
                    "folder:apple-other": .init(name: name, apps: [calculator]),
                    "folder:apple-other:2": .init(name: "Orphan", apps: ["orphan.app"])
                ]
            )
            let installed = [safari, terminal, calculator, "folder:apple-other:3"]
            let result = ShelfApplePreset.apply(to: original, installedIDs: installed)
            XCTAssertEqual(result.root, [safari, "folder:apple-other:4", other, "own"])
            for (id, folder) in original.folders { XCTAssertEqual(result.folders[id], folder) }
            XCTAssertEqual(result, ShelfApplePreset.apply(to: original, installedIDs: installed.reversed()))
            let repeated = ShelfApplePreset.apply(to: result, installedIDs: installed)
            XCTAssertEqual(repeated, result)
            XCTAssertEqual(appCounts(result), appCounts(original))
            try result.validate()
        }
    }

    func testOrphanMembershipDoesNotReclassifyLooseApplications() throws {
        let original = ShelfArrangement(
            root: ["own", terminal, safari],
            folders: ["folder:orphan": .init(name: "Saved", apps: [terminal, mail])]
        )
        try original.validate()
        let result = ShelfApplePreset.apply(to: original, installedIDs: [safari, terminal, mail])
        XCTAssertEqual(result.root, [safari, "own", terminal])
        XCTAssertEqual(result.folders, original.folders)
        XCTAssertEqual(appCounts(result), appCounts(original))
        try result.validate()
    }

    private func appCounts(_ layout: ShelfArrangement) -> [String: Int] {
        let apps = layout.root.filter { layout.folders[$0] == nil }
            + layout.folders.values.flatMap { $0.apps }
        return apps.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }
}
