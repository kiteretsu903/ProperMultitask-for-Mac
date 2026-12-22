import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfCleanupTests: XCTestCase {

    private func fixture(_ root: URL, _ name: String, id: String) throws -> URL {
        let app = root.appendingPathComponent(name+".app"), contents = app.appendingPathComponent("Contents")
        let binary = contents.appendingPathComponent("MacOS/main")
        try FileManager.default.createDirectory(at:binary.deletingLastPathComponent(),withIntermediateDirectories:true)
        let info = ["CFBundleIdentifier":id,"CFBundleName":name,"CFBundlePackageType":"APPL","CFBundleExecutable":"main"]
        try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0).write(to:contents.appendingPathComponent("Info.plist"))
        try Data("test fixture, never execute".utf8).write(to:binary)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:binary.path)
        return app
    }
    @MainActor func testOpenHomeKeepsSequentialInstallPositionsThroughReopenAndRestart() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        _ = try fixture(directory,"Existing",id:"test.existing")
        _ = try fixture(directory,"Later Page",id:"test.later")
        var tree = ShelfArrangement(root:["test.existing","test.later"])
        tree.applePresetApplied = true
        tree.positions = ["test.existing":.init(page:0,column:0,row:0),"test.later":.init(page:2,column:0,row:0)]
        let url = directory.appendingPathComponent("launcher-layout.json")
        try JSONEncoder().encode(tree).write(to:url)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[directory]))
        portal.configure(.init(),alignment:.center,animation:.scale)
        portal.start()
        for _ in 0..<200 where !portal.categoryControlsReady { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertTrue(portal.categoryControlsReady)
        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32)
        portal.toggle(at:anchor,on:screen,style:.init())
        try await Task.sleep(for:.milliseconds(800))
        XCTAssertEqual(portal.canvas?.browseMode,.custom)
        _ = try fixture(directory,"Zulu Photo",id:"test.photo")
        for _ in 0..<700 where portal.persistenceState.layout.positions?["test.photo"] == nil { try await Task.sleep(for:.milliseconds(10)) }
        let photo = try XCTUnwrap(portal.persistenceState.layout.positions?["test.photo"])
        XCTAssertEqual(photo,.init(page:0,column:1,row:0))
        XCTAssertEqual(portal.canvas?.rootPositions["test.photo"],photo)
        _ = try fixture(directory,"Alpha Art",id:"test.art")
        for _ in 0..<700 where portal.persistenceState.layout.positions?["test.art"] == nil { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertTrue(portal.panel?.isVisible == true)
        XCTAssertEqual(portal.categoryApplications.first?.id,"test.art","Catalogue is deliberately alphabetical")
        XCTAssertEqual(portal.persistenceState.layout.positions?["test.photo"],photo)
        XCTAssertEqual(portal.persistenceState.layout.positions?["test.art"],.init(page:0,column:2,row:0))
        XCTAssertEqual(portal.canvas?.rootPositions["test.photo"],photo)
        XCTAssertEqual(portal.canvas?.rootPositions["test.art"],.init(page:0,column:2,row:0))
        XCTAssertEqual(portal.persistenceState.layout.positions?["test.later"],tree.positions?["test.later"])
        await portal.drainSaves()
        let saved = try JSONDecoder().decode(ShelfArrangement.self,from:Data(contentsOf:url))
        XCTAssertEqual(saved,portal.persistenceState.layout)
        portal.toggle(at:anchor,on:screen,style:.init())
        try await Task.sleep(for:.milliseconds(800))
        portal.toggle(at:anchor,on:screen,style:.init())
        try await Task.sleep(for:.milliseconds(800))
        XCTAssertEqual(portal.canvas?.rootPositions["test.photo"],photo)
        try await portal.stop()
        let restarted = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[directory]))
        restarted.configure(.init(),alignment:.center,animation:.scale)
        restarted.start()
        for _ in 0..<200 where !restarted.categoryControlsReady { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertEqual(restarted.persistenceState.layout,saved)
        XCTAssertEqual(restarted.persistenceState.accepted,0,"Unchanged startup does not write the layout again")
        restarted.toggle(at:anchor,on:screen,style:.init())
        try await Task.sleep(for:.milliseconds(800))
        XCTAssertEqual(restarted.canvas?.rootPositions["test.photo"],photo)
        XCTAssertEqual(restarted.canvas?.rootPositions["test.art"],.init(page:0,column:2,row:0))
        try await restarted.stop()
    }
    @MainActor func testFailedScanPreservesUnavailableMembershipAndPositions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        var tree = ShelfArrangement(root:["missing","folder:f"],folders:["folder:f":.init(name:"Keep",apps:["also.missing"])])
        tree.applePresetApplied = true
        tree.positions = ["missing":.init(page:0,column:0,row:0),"folder:f":.init(page:2,column:0,row:0)]
        let url = directory.appendingPathComponent("launcher-layout.json")
        try JSONEncoder().encode(tree).write(to:url)
        let index = ApplicationIndex(directory:directory,roots:[url])
        let portal = ShelfPortal(directory:directory,catalogueProvider:index)
        portal.start();try await Task.sleep(nanoseconds:200_000_000)
        let complete = await index.lastScanComplete;XCTAssertFalse(complete)
        XCTAssertEqual(portal.persistenceState.layout,tree)
        XCTAssertEqual(portal.persistenceState.accepted,0)
        try await portal.stop()
    }

    @MainActor func testIdleReclaimsOffPageViewsWhileKeepingArtworkUntilCriticalMemoryPressure() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for i in 0..<9 {
            _ = try fixture(directory, "FolderApp\(i)", id: "test.folder.\(i)")
        }
        for i in 0..<60 {
            _ = try fixture(directory, String(format: "App%02d", i), id: "test.reclaim.\(i)")
        }
        var tree = ShelfArrangement(
            root: ["folder:sampled"] + (0..<60).map { "test.reclaim.\($0)" },
            folders: ["folder:sampled": .init(name: "Sampled", apps: (0..<9).map { "test.folder.\($0)" }, size: .four)]
        )
        tree.applePresetApplied = true
        try JSONEncoder().encode(tree).write(to: directory.appendingPathComponent("launcher-layout.json"))

        let portal = ShelfPortal(directory: directory, catalogueProvider: ApplicationIndex(directory: directory, roots: [directory]))
        portal.configure(.init(), alignment: .center, animation: .genie)
        portal.start()
        for _ in 0..<400 where (portal.artworkDiagnostics["catalogueEntries"] ?? 0) < 69 ||
            (portal.artworkDiagnostics["cacheEntries"] ?? 0) < 69 ||
            (portal.artworkDiagnostics["active"] ?? 1) != 0 ||
            (portal.artworkDiagnostics["pending"] ?? 1) != 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let folderApp6 = try XCTUnwrap(portal.categoryApplications.first { $0.id == "test.folder.6" })
        let folderApp8 = try XCTUnwrap(portal.categoryApplications.first { $0.id == "test.folder.8" })
        let reclaimApp0 = try XCTUnwrap(portal.categoryApplications.first { $0.id == "test.reclaim.0" })
        let offPageApp59 = try XCTUnwrap(portal.categoryApplications.first { $0.id == "test.reclaim.59" })
        XCTAssertNil(portal.canvas)
        XCTAssertEqual(portal.artworkDiagnostics["cacheEntries"], 69, "Cold preload must retain all catalogue artwork in memory")
        XCTAssertNotNil(portal.cachedCategoryIcon(for: folderApp8))
        XCTAssertNotNil(portal.cachedCategoryIcon(for: folderApp6))
        XCTAssertNotNil(portal.cachedCategoryIcon(for: offPageApp59))

        portal.configure(.init(), alignment: .center, animation: .softFocusFast)
        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY, width: 32, height: 32)
        portal.toggle(at: anchor, on: screen, style: .init())
        for _ in 0..<300 where portal.presentationAnimating {
            try await Task.sleep(for: .milliseconds(20))
        }
        if !portal.intent.wantsVisible {
            portal.toggle(at: anchor, on: screen, style: .init())
            for _ in 0..<100 where portal.presentationAnimating { try await Task.sleep(for: .milliseconds(20)) }
        }
        let canvas = try XCTUnwrap(portal.canvas)
        XCTAssertGreaterThanOrEqual(canvas.pages, 2)
        let page0Count = canvas.pageLayout.geometry.indices(on: 0).count
        XCTAssertGreaterThan(canvas.content.preparedTiles.count, page0Count, "Opening root must prepare adjacent off-page tiles")
        XCTAssertEqual(portal.artworkDiagnostics["cacheEntries"], 69)
        XCTAssertTrue(portal.contentProjection.items.last?.artwork.first !== ShelfTileContent.placeholder)

        let dismissTime = ProcessInfo.processInfo.systemUptime
        portal.dismiss(.spaceChanged)
        XCTAssertFalse(portal.occupied)
        try await Task.sleep(for: .seconds(4))
        portal.dismiss(.spaceChanged)
        try await Task.sleep(for: .seconds(4))
        portal.dismiss(.spaceChanged)
        for _ in 0..<110 where canvas.content.preparedTiles.count > page0Count {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - dismissTime, 19.5, "Repeated closed Space changes must not postpone idle view reclamation")
        XCTAssertEqual(canvas.content.preparedTiles.count, page0Count, "Idle reclamation must collapse off-page views")
        XCTAssertEqual(portal.artworkDiagnostics["cacheEntries"], 69, "Normal idle reclamation must keep decoded artwork resident")
        XCTAssertNotNil(portal.cachedCategoryIcon(for: folderApp6))
        XCTAssertNotNil(portal.cachedCategoryIcon(for: offPageApp59))

        portal.toggle(at: anchor, on: screen, style: .init())
        for _ in 0..<300 where portal.presentationAnimating { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(portal.contentProjection.items.last?.artwork.first !== ShelfTileContent.placeholder, "Reopening after idle must immediately present off-page artwork without reloading")

        canvas.search.text = "App59"
        canvas.queryChanged?("App59")
        for _ in 0..<100 where portal.contentProjection.query != "App59" || portal.contentProjection.items.count != 1 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(portal.contentProjection.items.first?.id, "test.reclaim.59")

        portal.dismiss(.spaceChanged)
        XCTAssertFalse(portal.occupied)
        portal.handleMemoryPressure(.critical)
        let remaining = try XCTUnwrap(portal.artworkDiagnostics["cacheEntries"])
        XCTAssertLessThan(remaining, 69, "Critical memory pressure while closed must trim off-page artwork")
        XCTAssertNotNil(portal.cachedCategoryIcon(for: reclaimApp0), "Unfiltered root entry-page artwork must remain resident under critical memory pressure")
        XCTAssertNotNil(portal.cachedCategoryIcon(for: folderApp8), "Sampled folder preview artwork must remain resident under critical memory pressure")
        XCTAssertNil(portal.cachedCategoryIcon(for: folderApp6), "Unshown folder member artwork must be evicted under critical memory pressure")
        XCTAssertNil(portal.cachedCategoryIcon(for: offPageApp59), "Off-page search result artwork must be evicted under critical memory pressure")
        XCTAssertTrue(portal.contentProjection.items.first?.artwork.first === ShelfTileContent.placeholder, "Off-page projection artwork must release CGImage references under critical memory pressure")

        portal.toggle(at: anchor, on: screen, style: .init())
        XCTAssertEqual(portal.contentProjection.query, "")
        let folderTile = try XCTUnwrap(portal.contentProjection.items.first { $0.id == "folder:sampled" })
        XCTAssertTrue(folderTile.artwork.allSatisfy { $0 !== ShelfTileContent.placeholder }, "Reopening after critical pressure must immediately present entry-page folder previews")
        let firstRootApp = try XCTUnwrap(portal.contentProjection.items.first { $0.id == "test.reclaim.0" })
        XCTAssertTrue(firstRootApp.artwork.first !== ShelfTileContent.placeholder, "Reopening after critical pressure must immediately present entry-page app icons")
        for _ in 0..<400 where (portal.artworkDiagnostics["cacheEntries"] ?? 0) < 69 || portal.presentationAnimating {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(portal.artworkDiagnostics["cacheEntries"], 69, "Reopening after critical memory pressure must re-warm the full catalogue")
        try await portal.stop()
    }

    @MainActor func testListScrollReclamationRetainsScrolledViewportAndEntryRows() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for i in 0..<30 {
            _ = try fixture(directory, String(format: "Alpha%02d", i), id: "test.alpha.\(i)")
            _ = try fixture(directory, String(format: "Middle%02d", i), id: "test.middle.\(i)")
            _ = try fixture(directory, String(format: "Zulu%02d", i), id: "test.zulu.\(i)")
        }
        let portal = ShelfPortal(directory: directory, catalogueProvider: ApplicationIndex(directory: directory, roots: [directory]))
        portal.configure(.init(), alignment: .center, animation: .softFocusFast)
        portal.start()
        for _ in 0..<600 where portal.categoryApplications.count < 90 || (portal.artworkDiagnostics["cacheEntries"] ?? 0) < 90 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let alpha0 = try XCTUnwrap(portal.categoryApplications.first { $0.id == "test.alpha.0" })
        let middle15 = try XCTUnwrap(portal.categoryApplications.first { $0.id == "test.middle.15" })
        let zulu0 = try XCTUnwrap(portal.categoryApplications.first { $0.id == "test.zulu.0" })

        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY, width: 32, height: 32)
        portal.toggle(at: anchor, on: screen, style: .init())
        for _ in 0..<300 where portal.presentationAnimating { try await Task.sleep(for: .milliseconds(20)) }
        if !portal.intent.wantsVisible {
            portal.toggle(at: anchor, on: screen, style: .init())
            for _ in 0..<100 where portal.presentationAnimating { try await Task.sleep(for: .milliseconds(20)) }
        }
        portal.switchBrowseMode(.list)
        let canvas = try XCTUnwrap(portal.canvas)
        for _ in 0..<100 where !canvas.verticalList { try await Task.sleep(for: .milliseconds(20)) }
        if !portal.occupied {
            portal.toggle(at: anchor, on: screen, style: .init())
            for _ in 0..<100 where portal.presentationAnimating { try await Task.sleep(for: .milliseconds(20)) }
            if !canvas.verticalList {
                portal.switchBrowseMode(.list)
                for _ in 0..<100 where !canvas.verticalList { try await Task.sleep(for: .milliseconds(20)) }
            }
        }
        canvas.scrollToListItem("section:Z")
        XCTAssertTrue(portal.occupied)
        XCTAssertGreaterThan(canvas.listScrollY, 0)
        XCTAssertEqual(portal.artworkDiagnostics["cacheEntries"], 90)

        portal.dismiss(.spaceChanged)
        portal.handleMemoryPressure(.warning)
        XCTAssertEqual(portal.artworkDiagnostics["cacheEntries"], 90, "Non-critical memory pressure must keep list artwork resident")

        portal.handleMemoryPressure(.critical)
        XCTAssertLessThan(portal.artworkDiagnostics["cacheEntries"] ?? 90, 90)
        XCTAssertNotNil(portal.cachedCategoryIcon(for: alpha0), "Top list rows must remain resident")
        XCTAssertNotNil(portal.cachedCategoryIcon(for: zulu0), "Scrolled list viewport rows must remain resident")
        XCTAssertNil(portal.cachedCategoryIcon(for: middle15), "Off-viewport middle list rows must be reclaimed")

        portal.toggleFromShortcut(at: anchor, on: screen, style: .init())
        let restoredZulu = try XCTUnwrap(portal.contentProjection.items.first { $0.id == "test.zulu.0" })
        XCTAssertTrue(restoredZulu.artwork.first !== ShelfTileContent.placeholder, "Shortcut reopen must immediately render restored scrolled list artwork")
        try await portal.stop()
    }
}
