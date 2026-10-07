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
    func testSuccessfulRescanRemovesDeletedBundleButRetainsItsAlternative() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let first = try fixture(directory,"First",id:"test.same")
        let second = try fixture(directory,"Second",id:"test.same")
        let index = ApplicationIndex(directory:directory,roots:[directory])
        let original = await index.scan(), complete = await index.lastScanComplete
        XCTAssertTrue(complete);XCTAssertEqual(original.count,1);XCTAssertEqual(original.first?.alternatives.count,1)
        try FileManager.default.removeItem(at:first)
        let alternate = await index.scan()
        XCTAssertEqual(alternate.map(\.id),["test.same"]);XCTAssertEqual(alternate.first?.url.path,second.path)
        try FileManager.default.removeItem(at:second)
        let empty = await index.scan(), emptyComplete = await index.lastScanComplete
        XCTAssertTrue(empty.isEmpty);XCTAssertTrue(emptyComplete)
        let cached = await index.cached();XCTAssertTrue(cached.isEmpty)
    }
    func testRescanDiscoversInstallationCompletedAfterIncompleteBundleWasRead() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory.appendingPathComponent("Installing.app/Contents/MacOS"),withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let index = ApplicationIndex(directory:directory,roots:[directory])
        let incomplete = await index.scan()
        XCTAssertTrue(incomplete.isEmpty)
        _ = try fixture(directory,"Installing",id:"test.finished-install")
        let completed = await index.scan()
        XCTAssertEqual(completed.map(\.id),["test.finished-install"])
        let cached = await index.cached()
        XCTAssertEqual(cached,completed)
    }
    func testRescanUsesUpdatedIdentityNameVersionAndCategoryAtSamePath() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let app = try fixture(directory,"Updated",id:"test.previous-id")
        let index = ApplicationIndex(directory:directory,roots:[directory])
        let original = await index.scan()
        XCTAssertEqual(original.first?.id,"test.previous-id")
        let info = ["CFBundleIdentifier":"test.current-id","CFBundleDisplayName":"Current Name","CFBundlePackageType":"APPL","CFBundleExecutable":"main","CFBundleVersion":"2","LSApplicationCategoryType":"public.app-category.photography"]
        try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0).write(to:app.appendingPathComponent("Contents/Info.plist"),options:.atomic)
        let updated = await index.scan()
        XCTAssertEqual(updated.first?.id,"test.current-id")
        XCTAssertEqual(updated.first?.name,"Current Name")
        XCTAssertTrue(updated.first?.revision.hasSuffix(":2") == true)
        XCTAssertEqual(updated.first?.category,"public.app-category.photography")
        XCTAssertTrue(updated.first?.keys.contains(ShelfSearch.normalize("Current Name")) == true)
    }
    func testRescanReadsUpdatedLocalizedNameAndKeepsPlatformBackgroundFilter() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let app = try fixture(directory,"Localized",id:"test.localized")
        let strings = app.appendingPathComponent("Contents/Resources/en.lproj/InfoPlist.strings")
        try FileManager.default.createDirectory(at:strings.deletingLastPathComponent(),withIntermediateDirectories:true)
        func writeName(_ name: String) throws {
            try PropertyListSerialization.data(fromPropertyList:["CFBundleName":name],format:.xml,options:0).write(to:strings,options:.atomic)
        }
        try writeName("Localized First")
        let index = ApplicationIndex(directory:directory,roots:[directory])
        let first = await index.scan(); XCTAssertEqual(first.first?.name,"Localized First")
        try writeName("Localized Second")
        let second = await index.scan(); XCTAssertEqual(second.first?.name,"Localized Second")
        XCTAssertTrue(second.first?.keys.contains(ShelfSearch.normalize("Localized Second")) == true)
        let background = try fixture(directory,"Background",id:"test.background")
        let info: [String:Any] = ["CFBundleIdentifier":"test.background","CFBundleExecutable":"main","LSBackgroundOnly":false,"LSBackgroundOnly-macos":true]
        try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0).write(to:background.appendingPathComponent("Contents/Info.plist"))
        let filtered = await index.scan(); XCTAssertEqual(filtered.map(\.id),["test.localized"])
    }
    func testIncompleteUpdateDoesNotConfirmRemovalOfKnownApp() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let app = try fixture(directory,"main",id:"test.updating")
        let index = ApplicationIndex(directory:directory,roots:[directory])
        let original = await index.scan()
        try Data("incomplete plist".utf8).write(to:app.appendingPathComponent("Contents/Info.plist"))
        let interrupted = await index.scan(), interruptedComplete = await index.lastScanComplete
        XCTAssertEqual(interrupted,original); XCTAssertFalse(interruptedComplete)
        _ = try fixture(directory,"main",id:"test.updating")
        try FileManager.default.removeItem(at:app.appendingPathComponent("Contents/MacOS/main"))
        let missingExecutable = await index.scan(), executableComplete = await index.lastScanComplete
        XCTAssertEqual(missingExecutable,original); XCTAssertFalse(executableComplete)
        _ = try fixture(directory,"main",id:"test.updating")
        let restored = await index.scan(), restoredComplete = await index.lastScanComplete
        XCTAssertEqual(restored.map(\.id),["test.updating"]); XCTAssertTrue(restoredComplete)
    }
    func testWrappedAppRetainsOuterLaunchURLAndFreshLocalizedTable() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let outer = directory.appendingPathComponent("Wrapped.app")
        let inner = try fixture(outer.appendingPathComponent("Wrapper"),"Payload",id:"test.wrapped")
        try FileManager.default.createSymbolicLink(at:outer.appendingPathComponent("WrappedBundle"),withDestinationURL:inner)
        let table = inner.appendingPathComponent("Contents/Resources/InfoPlist.loctable")
        try FileManager.default.createDirectory(at:table.deletingLastPathComponent(),withIntermediateDirectories:true)
        func writeName(_ name: String) throws {
            try PropertyListSerialization.data(fromPropertyList:["en":["CFBundleDisplayName":name]],format:.binary,options:0).write(to:table,options:.atomic)
        }
        try writeName("Wrapped First")
        let index = ApplicationIndex(directory:directory,roots:[directory])
        let first = await index.scan()
        XCTAssertEqual(first.map(\.id),["test.wrapped"])
        XCTAssertEqual(first.first?.url,outer.standardizedFileURL)
        XCTAssertEqual(first.first?.name,"Wrapped First")
        try writeName("Wrapped Second")
        let second = await index.scan(), complete = await index.lastScanComplete
        XCTAssertEqual(second.first?.name,"Wrapped Second"); XCTAssertTrue(complete)
    }
    func testPlatformPlistAndFlatExecutableRemainDiscoverable() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let app = try fixture(directory,"Qualified",id:"test.qualified")
        try FileManager.default.moveItem(at:app.appendingPathComponent("Contents/Info.plist"),to:app.appendingPathComponent("Contents/Info-macos.plist"))
        let flat = directory.appendingPathComponent("Flat.app")
        try FileManager.default.createDirectory(at:flat,withIntermediateDirectories:true)
        try PropertyListSerialization.data(fromPropertyList:["CFBundleIdentifier":"test.flat","CFBundleExecutable":"main"],format:.xml,options:0).write(to:flat.appendingPathComponent("Info.plist"))
        try Data("fixture never execute".utf8).write(to:flat.appendingPathComponent("main"))
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:flat.appendingPathComponent("main").path)
        let strings = flat.appendingPathComponent("en.lproj/InfoPlist.strings")
        try FileManager.default.createDirectory(at:strings.deletingLastPathComponent(),withIntermediateDirectories:true)
        try PropertyListSerialization.data(fromPropertyList:["CFBundleDisplayName":"Flat Localized"],format:.xml,options:0).write(to:strings)
        let index = ApplicationIndex(directory:directory,roots:[directory])
        let result = await index.scan()
        XCTAssertEqual(Set(result.map(\.id)),["test.qualified","test.flat"])
        XCTAssertEqual(result.first { $0.id == "test.flat" }?.name,"Flat Localized")
    }
    @MainActor func testOpenPanelDiscoversCompletedInstallationOnPeriodicScan() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        _ = try fixture(directory,"Existing",id:"test.existing")
        let portal = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[directory]))
        portal.start()
        for _ in 0..<200 where !portal.categoryControlsReady { try await Task.sleep(for:.milliseconds(10)) }
        let screen = try XCTUnwrap(NSScreen.main)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:.init())
        try await Task.sleep(for:.milliseconds(800))
        portal.switchBrowseMode(.list)
        let incomplete = directory.appendingPathComponent("Newly Installed.app/Contents/MacOS")
        try FileManager.default.createDirectory(at:incomplete,withIntermediateDirectories:true)
        // Let the real periodic scan encounter the incomplete app first.
        try await Task.sleep(for:.seconds(5))
        XCTAssertFalse(portal.categoryApplications.contains { $0.id == "test.new-install" })
        _ = try fixture(directory,"Newly Installed",id:"test.new-install")
        for _ in 0..<700 where portal.canvas?.items.contains(where:{ $0.id == "test.new-install" }) != true {
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTAssertTrue(portal.panel?.isVisible == true)
        XCTAssertTrue(portal.canvas?.items.contains { $0.id == "test.new-install" } == true)
        try await portal.stop()
    }
    @MainActor func testConfirmedCleanupFillsGapsWithoutChangingSurvivorPages() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        _ = try fixture(directory,"Keep",id:"test.keep")
        let removed = try fixture(directory,"Remove",id:"test.remove")
        let survivor = ShelfGrid.Position(page:2,column:3,row:1)
        var tree = ShelfArrangement(root:["test.missing","test.keep","folder:f"],folders:["folder:f":.init(name:"Tools",apps:["test.remove","test.gone"],size:.nine)])
        tree.applePresetVersion = 1
        tree.positions = ["test.missing":.init(page:0,column:0,row:0),"test.keep":survivor,"folder:f":.init(page:1,column:0,row:0)]
        let url = directory.appendingPathComponent("launcher-layout.json")
        try JSONEncoder().encode(tree).write(to:url)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[directory]))
        portal.start()
        for _ in 0..<200 where portal.persistenceState.layout.folders["folder:f"]?.apps != ["test.remove"] { try await Task.sleep(nanoseconds:10_000_000) }
        XCTAssertEqual(portal.persistenceState.layout.root,["test.keep","folder:f"])
        XCTAssertEqual(portal.persistenceState.layout.folders["folder:f"]?.apps,["test.remove"])
        XCTAssertEqual(portal.persistenceState.layout.positions?["test.keep"],.init(page:survivor.page,column:0,row:0))
        let screen = try XCTUnwrap(NSScreen.main)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:.init())
        // Let the scan requested by opening complete, then remove a non-running app.
        try await Task.sleep(nanoseconds:800_000_000)
        try FileManager.default.removeItem(at:removed)
        for _ in 0..<650 where portal.persistenceState.layout.root.contains("folder:f") { try await Task.sleep(nanoseconds:10_000_000) }
        XCTAssertEqual(portal.persistenceState.layout.root,["test.keep"])
        XCTAssertNil(portal.persistenceState.layout.folders["folder:f"])
        XCTAssertEqual(portal.persistenceState.layout.positions?["test.keep"],.init(page:survivor.page,column:0,row:0))
        XCTAssertFalse(portal.canvas?.items.contains { $0.id == "folder:f" } ?? true)
        await portal.drainSaves()
        let saved = try JSONDecoder().decode(ShelfArrangement.self,from:Data(contentsOf:url))
        XCTAssertEqual(saved,portal.persistenceState.layout)
        try await portal.stop()
    }
    @MainActor func testUnchangedCataloguePreservesSavedGapsAndPages() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        for id in ["a","b","c"] { _ = try fixture(directory,id,id:id) }
        var tree = ShelfArrangement(root:["a","b","c"])
        tree.applePresetVersion = 1
        tree.positions = ["a":.init(page:0,column:0,row:0),"b":.init(page:0,column:2,row:0),"c":.init(page:1,column:0,row:0)]
        let url = directory.appendingPathComponent("launcher-layout.json")
        try JSONEncoder().encode(tree).write(to:url)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[directory]))
        portal.start()
        for _ in 0..<200 where portal.categoryApplications.count != 3 { try await Task.sleep(nanoseconds:10_000_000) }
        XCTAssertEqual(portal.categoryApplications.count,3)
        await portal.drainSaves()
        let saved = try JSONDecoder().decode(ShelfArrangement.self,from:Data(contentsOf:url))
        XCTAssertEqual(saved,tree)
        XCTAssertEqual(portal.persistenceState.accepted,0)
        try await portal.stop()
    }
    @MainActor func testFailedScanPreservesUnavailableMembershipAndPositions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        var tree = ShelfArrangement(root:["missing","folder:f"],folders:["folder:f":.init(name:"Keep",apps:["also.missing"])])
        tree.applePresetVersion = 1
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
    @MainActor func testFolderHeightAdaptsToContentsAndAvailableWindowHeight() throws {
        _ = NSApplication.shared
        // The compact panel leaves room for three 84pt-or-larger icon rows;
        // additional applications must paginate instead of shrinking the cells.
        for (height,count,expectedRows,expectedPages) in [(570,30,3,2),(720,30,4,1),(720,40,4,2),(720,48,4,2),(1000,48,4,2)] {
            let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:height))
            let items = (0..<count).map { ShelfTileContent(id:"test.\($0)",name:"Application \($0)",detail:"",folder:false,available:true) }
            canvas.project(items,scope:"folder:f",title:"Tools",searching:false,selection:nil)
            canvas.layoutSubtreeIfNeeded()
            XCTAssertEqual(canvas.pageLayout.rows,expectedRows)
            XCTAssertEqual(canvas.pageLayout.pageCount,expectedPages)
            XCTAssertTrue(canvas.bounds.contains(canvas.folderSurface.frame))
            XCTAssertTrue(canvas.folderSurface.frame.contains(canvas.scroll.frame))
            if height >= 720 { XCTAssertGreaterThan(canvas.folderSurface.frame.height,384) }
            for index in canvas.pageLayout.indices(on:0) {
                let frame = try XCTUnwrap(canvas.pageLayout.layoutAttributesForItem(at:IndexPath(item:index,section:0))).frame
                XCTAssertLessThanOrEqual(frame.maxY,canvas.scroll.bounds.height+0.01)
                XCTAssertGreaterThanOrEqual(frame.height,84)
            }
            canvas.project(Array(items.prefix(2)),scope:"folder:f",title:"Tools",searching:false,selection:nil)
            canvas.layoutSubtreeIfNeeded()
            XCTAssertEqual(canvas.pageLayout.rows,1)
            XCTAssertLessThan(canvas.folderSurface.frame.height,250)
        }
    }
}
