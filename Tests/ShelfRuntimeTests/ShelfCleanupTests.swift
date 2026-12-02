import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfCleanupTests: XCTestCase {
    @MainActor func testHiddenGridConfigurationChangeWaitsForTheNextRealPresentation() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let ids = (0..<8).map { "test.grid.\($0)" }
        for id in ids { _ = try fixture(directory,id,id:id) }
        var tree = ShelfArrangement(root:ids); tree.applePresetVersion = 1
        tree.positions = Dictionary(uniqueKeysWithValues:ids.enumerated().map { ($0.element,.init(page:0,column:$0.offset,row:0)) })
        let url = directory.appendingPathComponent("launcher-layout.json")
        try JSONEncoder().encode(tree).write(to:url)
        let p = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[directory]))
        p.configure(.init(columns:8,rows:5,width:1000,height:720),alignment:.center,animation:.scale)
        p.start()
        for _ in 0..<200 where !p.categoryControlsReady { try await Task.sleep(for:.milliseconds(5)) }
        let screen = try XCTUnwrap(NSScreen.main)
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+10,width:32,height:32)
        p.toggle(at:anchor,on:screen,style:.init())
        XCTAssertEqual(p.canvas?.rootGridColumns,8)
        p.dismiss(.hostShutdown)
        p.configure(.init(columns:6,rows:5,width:1000,height:720),alignment:.center,animation:.scale)
        p.prepareGesturePresentation()
        try await Task.sleep(for:.milliseconds(100))
        let newURL = try fixture(directory,"New",id:"test.new-grid")
        let app = ShelfApplication(id:"test.new-grid",name:"New",url:newURL,alternatives:[],revision:"1",keys:["new"])
        let apps = p.categoryApplications+[app]
        p.applyCatalogue(apps,confirmed:true)
        await p.drainSaves()
        XCTAssertNil(p.persistenceState.layout.positions?[app.id],"The previous eight-column grid cannot authorize anchors after a change to six columns")
        XCTAssertEqual(p.persistenceState.layout.pendingApplications,[app.id])
        XCTAssertEqual(try JSONDecoder().decode(ShelfArrangement.self,from:Data(contentsOf:url)),p.persistenceState.layout)
        p.toggle(at:anchor,on:screen,style:.init())
        XCTAssertEqual(p.canvas?.rootGridColumns,6)
        for _ in 0..<200 where p.presentationAnimating { try await Task.sleep(for:.milliseconds(5)) }
        XCTAssertFalse(p.presentationAnimating)
        p.applyCatalogue(apps,confirmed:true)
        await p.drainSaves()
        XCTAssertNotNil(p.persistenceState.layout.positions?[app.id])
        XCTAssertNil(p.persistenceState.layout.pendingApplications)
        try await p.stop()
    }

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
    func testLocalizedTablesSelectMacResourcesBeforeMatchingLanguages() async throws {
        let cases: [(String,[String:[String:String]],String)] = [
            ("Mixed",["en":["CFBundleDisplayName":"System Settings"],"en_AU~appletv":["CFBundleDisplayName":"Sprocket"],"en~applewatch":["CFBundleDisplayName":"Watch Settings"]],"System Settings"),
            ("MacOverride",["en":["CFBundleDisplayName":"Generic Settings"],"en~mac":["CFBundleDisplayName":"Mac Settings"],"en~iphone":["CFBundleDisplayName":"Phone Settings"]],"Mac Settings"),
            ("MacOnly",["en~mac":["CFBundleDisplayName":"Mac Only"],"en~ipad":["CFBundleDisplayName":"Tablet Settings"]],"Mac Only"),
            ("PartialMac",["en":["CFBundleDisplayName":"Localized Settings"],"en~mac":["NSHumanReadableCopyright":"Mac copyright"]],"Localized Settings"),
            ("ForeignOnly",["en~appletv":["CFBundleDisplayName":"Sprocket"],"en~applewatch":["CFBundleDisplayName":"Watch Settings"]],"ForeignOnly")
        ]
        for (name,table,expected) in cases {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            defer { try? FileManager.default.removeItem(at:directory) }
            let app = try fixture(directory,name,id:"test.platform-table")
            let resources = app.appendingPathComponent("Contents/Resources")
            try FileManager.default.createDirectory(at:resources,withIntermediateDirectories:true)
            try PropertyListSerialization.data(fromPropertyList:table,format:.binary,options:0).write(to:resources.appendingPathComponent("InfoPlist.loctable"))
            let index = ApplicationIndex(directory:directory,roots:[directory])
            let result = await index.scan()
            XCTAssertEqual(result.first?.name,expected,name)
            XCTAssertTrue(result.first?.keys.contains(ShelfSearch.normalize(expected)) == true,name)
        }
    }
    func testLocalizedFoldersIgnoreForeignPlatformsAndPreferMacOverride() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let app = try fixture(directory,"Folders",id:"test.platform-folders")
        for (language,name) in [("en","Generic Name"),("en~mac","Mac Name"),("en_AU~appletv","TV Name"),("en~applewatch","Watch Name")] {
            let strings = app.appendingPathComponent("Contents/Resources/"+language+".lproj/InfoPlist.strings")
            try FileManager.default.createDirectory(at:strings.deletingLastPathComponent(),withIntermediateDirectories:true)
            try PropertyListSerialization.data(fromPropertyList:["CFBundleDisplayName":name],format:.binary,options:0).write(to:strings)
        }
        let index = ApplicationIndex(directory:directory,roots:[directory])
        let first = await index.scan()
        XCTAssertEqual(first.first?.name,"Mac Name")
        let macStrings = app.appendingPathComponent("Contents/Resources/en~mac.lproj/InfoPlist.strings")
        try PropertyListSerialization.data(fromPropertyList:["NSHumanReadableCopyright":"Mac copyright"],format:.binary,options:0).write(to:macStrings)
        let partial = await index.scan()
        XCTAssertEqual(partial.first?.name,"Generic Name")
        try FileManager.default.removeItem(at:macStrings)
        let missing = await index.scan()
        XCTAssertEqual(missing.first?.name,"Generic Name")
        try FileManager.default.removeItem(at:app.appendingPathComponent("Contents/Resources/en~mac.lproj"))
        let second = await index.scan()
        XCTAssertEqual(second.first?.name,"Generic Name")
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
    @MainActor func testOpenHomeKeepsSequentialInstallPositionsThroughReopenAndRestart() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        _ = try fixture(directory,"Existing",id:"test.existing")
        _ = try fixture(directory,"Later Page",id:"test.later")
        var tree = ShelfArrangement(root:["test.existing","test.later"])
        tree.applePresetVersion = 1
        tree.positions = ["test.existing":.init(page:0,column:0,row:0),"test.later":.init(page:2,column:0,row:0)]
        let url = directory.appendingPathComponent("launcher-layout.json")
        try JSONEncoder().encode(tree).write(to:url)
        let portal = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[directory]))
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
        let restarted = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[directory]))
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
    @MainActor func testIncompleteCatalogueDoesNotPersistNewPositions() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        _ = try fixture(directory,"Existing",id:"test.existing")
        var tree = ShelfArrangement(root:["test.existing"]); tree.applePresetVersion = 1
        tree.positions = ["test.existing":.init(page:0,column:0,row:0)]
        let url = directory.appendingPathComponent("launcher-layout.json")
        try JSONEncoder().encode(tree).write(to:url)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[directory]))
        portal.start()
        for _ in 0..<200 where !portal.categoryControlsReady { try await Task.sleep(for:.milliseconds(10)) }
        portal.prepareGesturePresentation()
        for _ in 0..<200 where portal.panel == nil { try await Task.sleep(for:.milliseconds(5)) }
        XCTAssertNotNil(portal.canvas)
        XCTAssertFalse(portal.intent.wantsVisible)
        XCTAssertEqual(portal.persistenceState.layout,tree,"Warm canvas geometry is not an authorized placement grid")
        let original = portal.categoryApplications
        let app = ShelfApplication(id:"test.new",name:"New",url:directory.appendingPathComponent("New.app"),alternatives:[],revision:"1",keys:["new"])
        portal.applyCatalogue(original+[app],confirmed:false)
        XCTAssertEqual(portal.persistenceState.layout,tree)
        XCTAssertEqual(portal.persistenceState.accepted,0)
        portal.applyCatalogue(original+[app],confirmed:true)
        await portal.drainSaves()
        XCTAssertEqual(portal.persistenceState.layout.root,["test.existing","test.new"])
        XCTAssertNil(portal.persistenceState.layout.positions?["test.new"],"No anchor before the actual panel geometry exists")
        XCTAssertEqual(portal.persistenceState.layout.pendingApplications,["test.new"])
        XCTAssertEqual(portal.persistenceState.accepted,1)
        XCTAssertEqual(try JSONDecoder().decode(ShelfArrangement.self,from:Data(contentsOf:url)),portal.persistenceState.layout)
        try await portal.stop()
    }
    @MainActor func testStartupAdmissionUsesActualCompactHomeGrid() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let ids = (0..<40).map { "old:\($0)" }
        for id in ids { _ = try fixture(directory,id,id:id) }
        _ = try fixture(directory,"New",id:"test.new")
        var tree = ShelfArrangement(root:ids); tree.applePresetVersion = 1
        let url = directory.appendingPathComponent("launcher-layout.json")
        try JSONEncoder().encode(tree).write(to:url)
        let portal = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[directory]))
        portal.configure(.init(columns:8,rows:5,height:570),alignment:.center)
        portal.start()
        for _ in 0..<200 where !portal.categoryControlsReady { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertEqual(portal.persistenceState.layout.root,ids+["test.new"])
        XCTAssertNil(portal.persistenceState.layout.positions)
        let screen = try XCTUnwrap(NSScreen.main)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:.init())
        for _ in 0..<700 where portal.persistenceState.layout.positions?["test.new"] == nil { try await Task.sleep(for:.milliseconds(10)) }
        let canvas = try XCTUnwrap(portal.canvas)
        XCTAssertEqual(canvas.rootGridRows,4)
        let expected = ShelfGrid(spans:Array(repeating:1,count:40),columns:canvas.rootGridColumns,rows:canvas.rootGridRows)
        for (id,placement) in zip(ids,expected.placements) {
            XCTAssertEqual(portal.persistenceState.layout.positions?[id],placement.position)
            XCTAssertEqual(canvas.rootPositions[id],placement.position)
        }
        XCTAssertEqual(portal.persistenceState.layout.positions?["test.new"],.init(page:1,column:0,row:1))
        await portal.drainSaves()
        XCTAssertEqual(try JSONDecoder().decode(ShelfArrangement.self,from:Data(contentsOf:url)),portal.persistenceState.layout)
        try await portal.stop()
    }
    @MainActor func testDeferredScansKeepDiscoveryOrderDuringDrag() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        _ = try fixture(directory,"Existing",id:"test.existing")
        var tree = ShelfArrangement(root:["test.existing"]); tree.applePresetVersion = 1
        tree.positions = ["test.existing":.init(page:0,column:0,row:0)]
        try JSONEncoder().encode(tree).write(to:directory.appendingPathComponent("launcher-layout.json"))
        let portal = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[directory]))
        portal.start()
        for _ in 0..<200 where !portal.categoryControlsReady { try await Task.sleep(for:.milliseconds(10)) }
        let screen = try XCTUnwrap(NSScreen.main)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:.init())
        try await Task.sleep(for:.milliseconds(800))
        let canvas = try XCTUnwrap(portal.canvas)
        let nonce = canvas.beginDrag?("test.existing")
        XCTAssertNotNil(nonce)
        let original = portal.categoryApplications
        let photo = ShelfApplication(id:"test.photo",name:"Zulu Photo",url:directory.appendingPathComponent("Photo.app"),alternatives:[],revision:"1",keys:["photo"])
        let art = ShelfApplication(id:"test.art",name:"Alpha Art",url:directory.appendingPathComponent("Art.app"),alternatives:[],revision:"1",keys:["art"])
        portal.applyCatalogue(original+[photo],confirmed:true)
        portal.applyCatalogue(original+[photo],confirmed:false)
        XCTAssertEqual(portal.persistenceState.layout,tree)
        canvas.endDrag?()
        try await Task.sleep(for:.milliseconds(100))
        portal.applyCatalogue([art]+original+[photo],confirmed:true)
        for _ in 0..<200 where portal.persistenceState.layout.positions?[art.id] == nil { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertEqual(portal.persistenceState.layout.positions?[photo.id],.init(page:0,column:1,row:0))
        XCTAssertEqual(portal.persistenceState.layout.positions?[art.id],.init(page:0,column:2,row:0))
        XCTAssertEqual(canvas.rootPositions[photo.id],.init(page:0,column:1,row:0))
        await portal.drainSaves()
        try await portal.stop()
    }
    @MainActor func testPendingLegacyAppUsesFirstHoleInProjectionAndRemovalCleanup() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let ids = (0..<25).map { "old:\($0)" }
        var fixtures: [URL] = []
        for id in ids { fixtures.append(try fixture(directory,id,id:id)) }
        _ = try fixture(directory,"Child",id:"child")
        _ = try fixture(directory,"New",id:"new")
        var tree = ShelfArrangement(root:ids+["folder:f"],folders:["folder:f":.init(name:"F",apps:["child"],size:.nine)])
        tree.applePresetVersion = 1
        tree = tree.recordingApplications(["new"])
        try JSONEncoder().encode(tree).write(to:directory.appendingPathComponent("launcher-layout.json"))
        let index = ApplicationIndex(directory:directory,roots:[directory])
        let portal = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:index)
        portal.configure(.init(columns:8,rows:5,height:570),alignment:.center)
        portal.start()
        for _ in 0..<200 where !portal.categoryControlsReady { try await Task.sleep(for:.milliseconds(10)) }
        let screen = try XCTUnwrap(NSScreen.main)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:.init())
        XCTAssertEqual(portal.canvas?.rootPositions["new"],.init(page:0,column:1,row:3),"First projection must resolve pending placement before any new scan")
        try FileManager.default.removeItem(at:fixtures[0])
        let scanned = await index.scan()
        portal.applyCatalogue(scanned,confirmed:true)
        for _ in 0..<200 where portal.persistenceState.layout.pendingApplications != nil { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertEqual(portal.persistenceState.layout.positions?["new"],.init(page:0,column:0,row:3))
        XCTAssertEqual(portal.canvas?.rootPositions["new"],.init(page:0,column:0,row:3))
        XCTAssertEqual(portal.persistenceState.layout.positions?["folder:f"],.init(page:1,column:0,row:0))
        await portal.drainSaves()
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
