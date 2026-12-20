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

    @MainActor func testImmediateDismissalReclaimsOffPageProjectionArtworkAfterIdle() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for i in 0..<65 {
            let name = String(format: "App%02d", i)
            _ = try fixture(directory, name, id: "test.reclaim.\(i)")
        }
        let portal = ShelfPortal(directory: directory, catalogueProvider: ApplicationIndex(directory: directory, roots: [directory]))
        portal.configure(.init(), alignment: .center, animation: .softFocusFast)
        portal.start()
        for _ in 0..<300 where portal.categoryApplications.count < 65 { try await Task.sleep(for: .milliseconds(20)) }
        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY, width: 32, height: 32)
        portal.toggle(at: anchor, on: screen, style: .init())
        for _ in 0..<300 where (portal.artworkDiagnostics["cacheEntries"] ?? 0) < 65 || portal.presentationAnimating {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertGreaterThanOrEqual(portal.canvas?.pages ?? 0, 2)
        XCTAssertEqual(portal.artworkDiagnostics["cacheEntries"], 65)
        XCTAssertTrue(portal.contentProjection.items.last?.artwork.first !== ShelfTileContent.placeholder)

        portal.dismiss(.spaceChanged)
        XCTAssertFalse(portal.occupied)
        for _ in 0..<180 where (portal.artworkDiagnostics["cacheEntries"] ?? 65) >= 65 {
            try await Task.sleep(for: .milliseconds(100))
        }
        let remaining = try XCTUnwrap(portal.artworkDiagnostics["cacheEntries"])
        XCTAssertLessThan(remaining, 65, "Immediate dismissal must schedule idle artwork reclamation")
        XCTAssertTrue(portal.contentProjection.items.first?.artwork.first !== ShelfTileContent.placeholder, "Entry-page artwork must remain resident")
        XCTAssertTrue(portal.contentProjection.items.last?.artwork.first === ShelfTileContent.placeholder, "Off-page projection artwork must release CGImage references")
        try await portal.stop()
    }
}
