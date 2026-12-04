import AppKit
import TaskbarCore
import XCTest
@testable import MacTaskbar

@MainActor final class ShelfCategoryRuntimeTests: XCTestCase {
    func testNativeCategoryMemberDragTransfersCancelsAndRollsBackFailedSave() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let root = try fixture(at:dir), gate = CategoryWriteGate(), categoryURL = dir.appendingPathComponent("category-groups.json")
        var home = ShelfArrangement(root:["test.category.a","test.category.b","test.category.c"]); home.applePresetVersion = 1
        let homeURL = dir.appendingPathComponent("launcher-layout.json"), homeBytes = try JSONEncoder().encode(home)
        try homeBytes.write(to:homeURL)
        let portal = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[root]),categoryStorage:ShelfCategoryStore(url:categoryURL,write:gate.write))
        portal.configure(.init(),alignment:.center,animation:.scale)
        portal.start(); try await wait { portal.categoryControlsReady }
        portal.switchBrowseMode(.categories)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32),on:screen,style:.init())
        try await wait { !portal.presentationAnimating }
        let canvas = try XCTUnwrap(portal.canvas)
        XCTAssertNil(canvas.beginDrag?("test.category.a"),"Automatic category membership stays fixed")
        let enabled = await portal.changeCategories(.grouping(.custom)); XCTAssertTrue(enabled)
        func open(_ group: String) async throws {
            canvas.activate?(group); try await Task.sleep(for:.milliseconds(450))
            XCTAssertEqual(canvas.scope,group)
        }
        func startAndBack(_ id: String) throws -> ShelfNativeDragSource {
            let nonce = try XCTUnwrap(canvas.beginDrag?(id))
            let source = canvas.nativeDragSource(id:id,nonce:nonce)
            canvas.dragBack(); XCTAssertNil(canvas.scope)
            return source
        }
        func dropOn(_ group: String) throws {
            let i = try XCTUnwrap(canvas.items.firstIndex { $0.id == group })
            let frame = try XCTUnwrap(canvas.pageLayout.frame(at:i))
            let tile = ShelfTile(frame:frame); tile.content = canvas.items[i]
            let art = tile.visibleArtworkFrame.offsetBy(dx:frame.minX,dy:frame.minY)
            _ = canvas.updateDrop(source:"test.category.a",point:NSPoint(x:art.midX,y:art.midY),time:1)
            XCTAssertEqual(canvas.dropFolderTarget,group)
            XCTAssertTrue(canvas.commitPreparedDrop(source:"test.category.a"))
            XCTAssertFalse(canvas.commitPreparedDrop(source:"test.category.a"))
        }
        try await open("category:Music")
        let canceled = try startAndBack("test.category.a"); canceled.finished()
        XCTAssertEqual(canvas.scope,"category:Music")
        XCTAssertEqual(portal.categorySnapshot.state.custom?.assignments["test.category.a"],"category:Music")
        let transferred = try startAndBack("test.category.a"); try dropOn("category:Utilities"); transferred.finished()
        try await wait { !portal.categoryBusy }
        XCTAssertEqual(portal.categorySnapshot.state.custom?.assignments["test.category.a"],"category:Utilities")
        let accepted = portal.categorySnapshot.state, bytes = try Data(contentsOf:categoryURL)
        try await open("category:Utilities")
        gate.failNext()
        let failed = try startAndBack("test.category.a"); try dropOn("category:Music"); failed.finished()
        try await wait { !portal.categoryBusy }
        XCTAssertEqual(portal.categorySnapshot.state,accepted)
        XCTAssertEqual(try Data(contentsOf:categoryURL),bytes)
        XCTAssertNotNil(portal.categoryError)
        try await portal.stop()
        XCTAssertEqual(try Data(contentsOf:homeURL),homeBytes)
    }
    func testNativeCategoryInsertionKeepsHiddenMembersAndAcceptsNameGroupAfterSpringOpen() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let root = try fixture(at:dir)
        let portal = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[root]))
        portal.configure(.init(),alignment:.center,animation:.scale)
        portal.start(); try await wait { portal.categoryControlsReady }
        let enabled = await portal.changeCategories(.grouping(.custom)); XCTAssertTrue(enabled)
        portal.switchBrowseMode(.categories)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32),on:screen,style:.init())
        try await wait { !portal.presentationAnimating }
        let canvas = try XCTUnwrap(portal.canvas)
        canvas.activate?("category:Music"); try await Task.sleep(for:.milliseconds(450))
        let nonce = try XCTUnwrap(canvas.beginDrag?("test.category.a")), native = canvas.nativeDragSource(id:"test.category.a",nonce:nonce)
        canvas.dragBack(); canvas.activate?("category:Utilities"); try await Task.sleep(for:.milliseconds(450))
        let frame = try XCTUnwrap(canvas.pageLayout.frame(at:0))
        _ = canvas.updateDrop(source:"test.category.a",point:NSPoint(x:frame.midX,y:frame.midY),time:1)
        XCTAssertTrue(canvas.commitPreparedDrop(source:"test.category.a")); native.finished()
        try await wait { !portal.categoryBusy }
        XCTAssertEqual(portal.categorySnapshot.state.custom?.assignments["test.category.a"],"category:Utilities")
        let moved = await portal.changeCategories(.edit(.moveApps(["test.category.c"],to:"category:Utilities"))); XCTAssertTrue(moved)
        let custom = await portal.changeCategories(.edit(.sortApps("category:Utilities",.custom))); XCTAssertTrue(custom)
        let hidden = await portal.changeCategories(.visibility(["test.category.b"],hidden:true)); XCTAssertTrue(hidden)
        XCTAssertEqual(canvas.items.map(\.id),["test.category.a","test.category.c"])
        let reorderNonce = try XCTUnwrap(canvas.beginDrag?("test.category.c")), reordered = canvas.nativeDragSource(id:"test.category.c",nonce:reorderNonce)
        let first = try XCTUnwrap(canvas.pageLayout.frame(at:0))
        let point = NSPoint(x:first.minX+2,y:first.midY)
        _ = canvas.updateDrop(source:"test.category.c",point:point,time:2)
        _ = canvas.updateDrop(source:"test.category.c",point:point,time:2.21)
        XCTAssertTrue(canvas.commitPreparedDrop(source:"test.category.c")); reordered.finished()
        try await wait { !portal.categoryBusy }
        XCTAssertEqual(portal.categorySnapshot.state.custom?.groups.first { $0.id == "category:Utilities" }?.appOrder,["test.category.c","test.category.a","test.category.b"])
        let shown = await portal.changeCategories(.visibility(["test.category.b"],hidden:false)); XCTAssertTrue(shown)
        XCTAssertEqual(canvas.items.map(\.id),["test.category.c","test.category.a","test.category.b"])
        try await portal.stop()
    }
    func testManagerDragProviderMovesBatchOnceAndClosingInvalidatesPendingDrop() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = try fixture(at:dir), suite = "app.mactaskbar.manager-drag."+UUID().uuidString
        let controller = TaskbarController(stateDirectory:dir,e2e:false,settingsSuite:suite,shelfProof:true,shelfProofAppRoot:root)
        let settings = SettingsWindow(controller:controller); controller.settingsWindow = settings
        controller.shelf.start()
        defer {
            settings.categoryManager?.close(); settings.window.orderOut(nil)
            controller.settings.defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:dir)
        }
        try await wait { controller.shelf.categoryControlsReady }
        let enabled = await controller.shelf.changeCategories(.grouping(.custom)); XCTAssertTrue(enabled)
        settings.show(page:.launchpad)
        settings.confirmCategoryReset()
        XCTAssertNotNil(settings.navigation.prompt)
        settings.showCategoryManager()
        XCTAssertNil(settings.categoryManager,"A queued SwiftUI confirmation must block another sheet before it attaches")
        settings.navigation.answer?(.resetCategories,false)
        settings.showCategoryManager()
        let drag = try XCTUnwrap(settings.categoryManager).drag
        var completed = 0
        let provider = drag.provider(["test.category.a","test.category.c"])
        XCTAssertTrue(drag.accept([provider],to:"category:Utilities",model:settings.model) { completed += 1 })
        XCTAssertTrue(drag.pending)
        drag.finishSession()
        try await wait { completed == 1 }
        XCTAssertFalse(drag.pending,"Accepted delivery survives the native drag-ended callback")
        XCTAssertEqual(controller.shelf.categorySnapshot.state.custom?.assignments["test.category.a"],"category:Utilities")
        XCTAssertEqual(controller.shelf.categorySnapshot.state.custom?.assignments["test.category.c"],"category:Utilities")
        XCTAssertFalse(drag.accept([provider],to:"category:Music",model:settings.model) { completed += 1 })
        let stale = drag.provider(["test.category.a"])
        _ = drag.provider(["test.category.a"])
        XCTAssertTrue(drag.accept([stale],to:"category:Music",model:settings.model) { completed += 1 })
        try await wait { !drag.pending }
        XCTAssertEqual(completed,1,"An earlier same-batch provider must not reuse a newer drag’s nonce")
        XCTAssertEqual(controller.shelf.categorySnapshot.state.custom?.assignments["test.category.a"],"category:Utilities")
        XCTAssertEqual(controller.shelf.categorySnapshot.state.custom?.assignments["test.category.c"],"category:Utilities")
        let pending = drag.provider(["test.category.a"])
        XCTAssertTrue(drag.accept([pending],to:"category:Music",model:settings.model) { completed += 1 })
        settings.categoryManager?.close()
        try await Task.sleep(for:.milliseconds(150))
        XCTAssertEqual(completed,1)
        XCTAssertEqual(controller.shelf.categorySnapshot.state.custom?.assignments["test.category.a"],"category:Utilities")
        try await controller.shelf.stop()
    }
    func testCategoryMemberOrderSharesPreviewManagerAndExpandedProjectionAndPersists() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let root = try fixture(at:dir), homeURL = dir.appendingPathComponent("launcher-layout.json")
        var home = ShelfArrangement(root:["test.category.a","test.category.b","test.category.c"]); home.applePresetVersion = 1
        let bytes = try JSONEncoder().encode(home); try bytes.write(to:homeURL)
        let portal = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[root]))
        portal.configure(.init(),alignment:.center,animation:.scale)
        portal.start(); try await wait { portal.categoryControlsReady }
        let enabled = await portal.changeCategories(.grouping(.custom)); XCTAssertTrue(enabled)
        let moved = await portal.changeCategories(.edit(.moveApps(["test.category.b"],to:"category:Music"))); XCTAssertTrue(moved)
        let sorted = await portal.changeCategories(.edit(.sortApps("category:Music",.custom))); XCTAssertTrue(sorted)
        let reordered = await portal.changeCategories(.edit(.reorderApps("category:Music",["test.category.b","test.category.a"]))); XCTAssertTrue(reordered)
        portal.switchBrowseMode(.categories)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32),on:screen,style:.init())
        try await wait { !portal.presentationAnimating }
        let canvas = try XCTUnwrap(portal.canvas)
        XCTAssertEqual(canvas.items.first { $0.id == "category:Music" }?.previewIDs,["test.category.b","test.category.a"])
        let snapshot = ShelfCategoryManagerData(applications:portal.categoryApplications,layout:try XCTUnwrap(portal.categorySnapshot.state.custom))
        XCTAssertEqual(snapshot.members["category:Music"]?.map(\.id),["test.category.b","test.category.a"])
        canvas.activate?("category:Music"); try await Task.sleep(for:.milliseconds(450))
        XCTAssertEqual(canvas.items.map(\.id),["test.category.b","test.category.a"])
        let name = await portal.changeCategories(.edit(.sortApps("category:Music",.name))); XCTAssertTrue(name)
        XCTAssertEqual(canvas.items.map(\.id),["test.category.a","test.category.b"])
        let hidden = await portal.changeCategories(.visibility(["test.category.b"],hidden:true)); XCTAssertTrue(hidden)
        let custom = await portal.changeCategories(.edit(.sortApps("category:Music",.custom))); XCTAssertTrue(custom)
        let show = await portal.changeCategories(.visibility(["test.category.b"],hidden:false)); XCTAssertTrue(show)
        XCTAssertEqual(canvas.items.map(\.id),["test.category.b","test.category.a"])
        let appended = await portal.changeCategories(.edit(.moveApps(["test.category.c"],to:"category:Music"))); XCTAssertTrue(appended)
        XCTAssertEqual(canvas.items.map(\.id),["test.category.b","test.category.a","test.category.c"])
        try await portal.stop()
        XCTAssertEqual(try Data(contentsOf:homeURL),bytes)
        let resumed = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[root]))
        resumed.start(); try await wait { resumed.categoryControlsReady }
        XCTAssertEqual(resumed.categorySnapshot.state.custom?.groups.first { $0.id == "category:Music" }?.appOrder,["test.category.b","test.category.a","test.category.c"])
        try await resumed.stop()
    }
    func testFailedCategoryDragRollsBackProjectionAndPreservesDisk() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let root = try fixture(at:dir), gate = CategoryWriteGate()
        let url = dir.appendingPathComponent("category-groups.json")
        let portal = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[root]),categoryStorage:ShelfCategoryStore(url:url,write:gate.write))
        portal.start(); try await wait { portal.categoryControlsReady }
        let enabled = await portal.changeCategories(.grouping(.custom)); XCTAssertTrue(enabled)
        portal.switchBrowseMode(.categories)
        let accepted = portal.categorySnapshot.state, bytes = try Data(contentsOf:url)
        gate.failNext()
        XCTAssertTrue(portal.reorderCategories([
            "category:Utilities":.init(page:0,column:0,row:0),
            ShelfCategoryLayout.otherID:.init(page:0,column:2,row:0),
            "category:Music":.init(page:0,column:4,row:0)
        ],columns:10,rows:6))
        try await wait { !portal.categoryBusy }
        XCTAssertEqual(portal.categorySnapshot.state,accepted)
        XCTAssertEqual(try Data(contentsOf:url),bytes)
        XCTAssertNotNil(portal.categoryError)
        let retried = await portal.changeCategories(.edit(.rename("category:Music","Leisure")))
        XCTAssertTrue(retried); XCTAssertNil(portal.categoryError)
        try await portal.stop()
    }
    func testResetScansCurrentInstalledAppsBeforeReplacingTheScheme() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let root = try fixture(at:dir)
        let portal = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[root]))
        portal.start(); try await wait { portal.categoryControlsReady }
        let enabled = await portal.changeCategories(.grouping(.custom)); XCTAssertTrue(enabled)
        // Update metadata at the same path without a workspace notification.
        // A fresh Bundle object still caches the old Info.plist at this URL.
        let changed = root.appendingPathComponent("Alpha.app")
        let info = changed.appendingPathComponent("Contents/Info.plist")
        var values = try XCTUnwrap(PropertyListSerialization.propertyList(from:Data(contentsOf:info),format:nil) as? [String:String])
        values["LSApplicationCategoryType"] = "public.app-category.business"
        try PropertyListSerialization.data(fromPropertyList:values,format:.xml,options:0).write(to:info)
        try FileManager.default.removeItem(at:root.appendingPathComponent("Beta.app"))
        let reset = await portal.changeCategories(.reset); XCTAssertTrue(reset)
        XCTAssertEqual(portal.categorySnapshot.state.custom?.assignments["test.category.a"],"category:Business")
        XCTAssertNil(portal.categorySnapshot.state.custom?.assignments["test.category.b"])
        XCTAssertEqual(Set(portal.categoryApplications.map(\.id)),["test.category.a","test.category.c"])
        try await portal.stop()
    }

    func testStopDrainsBlockedCategorySaveWithoutStartingDeferredReconciliation() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let root = try fixture(at:dir), gate = CategoryWriteGate()
        let store = ShelfCategoryStore(url:dir.appendingPathComponent("category-groups.json"),write:gate.write)
        let portal = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[root]),categoryStorage:store)
        portal.start(); try await wait { portal.categoryControlsReady }
        let enabled = await portal.changeCategories(.grouping(.custom)); XCTAssertTrue(enabled)
        gate.blockNext()
        let edit = Task { await portal.changeCategories(.edit(.rename("category:Music","Leisure"))) }
        try await wait { gate.entered }
        let app = ShelfApplication(id:"test.category.new",name:"New",url:root.appendingPathComponent("New.app"),alternatives:[],revision:"1",keys:["new"],category:"public.app-category.business")
        portal.applyCatalogue(portal.categoryApplications+[app],confirmed:true)
        let stopping = Task { try await portal.stop() }
        try await wait { portal.intent.lifecycle == .stopping }
        gate.release()
        let edited = await edit.value; XCTAssertTrue(edited); try await stopping.value
        XCTAssertEqual(gate.count,2)
        XCTAssertNil(portal.categorySnapshot.state.custom?.assignments[app.id])
        let bytes = try Data(contentsOf:dir.appendingPathComponent("category-groups.json"))
        try await Task.sleep(for:.milliseconds(100))
        XCTAssertEqual(gate.count,2)
        XCTAssertEqual(try Data(contentsOf:dir.appendingPathComponent("category-groups.json")),bytes)
    }
    private func fixture(at directory: URL) throws -> URL {
        let root = directory.appendingPathComponent("Apps")
        for (id,name,category) in [("test.category.a","Alpha","music"),("test.category.b","Beta","utilities"),("test.category.c","Gamma","")] {
            let contents = root.appendingPathComponent(name+".app/Contents")
            try FileManager.default.createDirectory(at:contents.appendingPathComponent("MacOS"),withIntermediateDirectories:true)
            var plist = ["CFBundleIdentifier":id,"CFBundleName":name,"CFBundlePackageType":"APPL","CFBundleExecutable":"fixture"]
            if !category.isEmpty { plist["LSApplicationCategoryType"] = "public.app-category."+category }
            try PropertyListSerialization.data(fromPropertyList:plist,format:.xml,options:0).write(to:contents.appendingPathComponent("Info.plist"))
            let executable = contents.appendingPathComponent("MacOS/fixture")
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to:executable)
            try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:executable.path)
        }
        return root
    }
    private func wait(_ condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime+5
        while !condition(), ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(for:.milliseconds(20)) }
        XCTAssertTrue(condition(),"Native category operation did not settle")
    }
    func testNativeCategoriesCopyEditSwitchResumeResetAndRelaunchInBothModes() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:dir) }
            let root = try fixture(at:dir), layoutURL = dir.appendingPathComponent("launcher-layout.json")
            var home = ShelfArrangement(root:["test.category.b","test.category.a","test.category.c"])
            home.applePresetVersion = 1
            let homeBytes = try JSONEncoder().encode(home); try homeBytes.write(to:layoutURL)
            let portal = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[root]))
            portal.configure(.init(),alignment:.center,animation:.scale,style:.init(renderingMode:mode))
            portal.start(); try await wait { portal.categoryControlsReady }
            portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32),on:screen,style:.init(renderingMode:mode))
            try await wait { !portal.presentationAnimating }
            portal.switchBrowseMode(.categories)
            try await Task.sleep(for:.milliseconds(300))
            let canvas = try XCTUnwrap(portal.canvas)
            XCTAssertFalse(canvas.categoryManagerButton.isHidden)
            let automatic = canvas.items.map(\.id)
            XCTAssertEqual(Set(automatic),["category:Music","category:Utilities",ShelfCategoryLayout.otherID])
            XCTAssertFalse(canvas.contextMenuForItem?("test.category.a").items.contains { $0.title == "Move to Group" } ?? true)
            let enabled = await portal.changeCategories(.grouping(.custom))
            XCTAssertTrue(enabled); XCTAssertEqual(canvas.items.map(\.id),automatic)
            XCTAssertFalse(canvas.categoryManagerButton.isHidden)
            var managerCalls = 0
            portal.onManageCategories = { _ in managerCalls += 1 }
            canvas.categoryManagerButton.activate(); XCTAssertEqual(managerCalls,1)
            let created = await portal.changeCategories(.edit(.create("Work",id:"category:custom:work")))
            XCTAssertTrue(created); XCTAssertTrue(canvas.items.contains { $0.id == "category:custom:work" })
            let renamed = await portal.changeCategories(.edit(.rename("category:Music","Leisure")))
            XCTAssertTrue(renamed); XCTAssertEqual(canvas.items.first { $0.id == "category:Music" }?.name,"Leisure")
            let moveMenu = try XCTUnwrap(canvas.contextMenuForItem?("test.category.a").items.first { $0.title == "Move to Group" }?.children)
            let target = try XCTUnwrap(moveMenu.items.first { $0.title == "Work" })
            XCTAssertTrue(target.enabled); target.perform()
            try await wait { !portal.categoryBusy && portal.categorySnapshot.state.custom?.assignments["test.category.a"] == "category:custom:work" }
            XCTAssertEqual(canvas.items.first { $0.id == "category:custom:work" }?.previewIDs,["test.category.a"])
            let off = await portal.changeCategories(.grouping(.automatic))
            XCTAssertTrue(off); XCTAssertFalse(canvas.categoryManagerButton.isHidden)
            XCTAssertEqual(canvas.items.first { $0.id == "category:Music" }?.name,"Music")
            let on = await portal.changeCategories(.grouping(.custom))
            XCTAssertTrue(on); XCTAssertEqual(canvas.items.first { $0.id == "category:Music" }?.name,"Leisure")
            XCTAssertEqual(portal.categorySnapshot.state.custom?.assignments["test.category.a"],"category:custom:work")
            let old = portal.categorySnapshot.state
            try await portal.stop()
            let resumed = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[root]))
            resumed.start(); try await wait { resumed.categoryControlsReady }
            XCTAssertEqual(resumed.categorySnapshot.state,old)
            let reset = await resumed.changeCategories(.reset)
            XCTAssertTrue(reset); XCTAssertTrue(resumed.customCategories)
            XCTAssertEqual(resumed.categorySnapshot.state.custom?.assignments["test.category.a"],"category:Music")
            XCTAssertFalse(resumed.categorySnapshot.state.custom?.groups.contains { $0.id == "category:custom:work" } ?? true)
            try await resumed.stop()
            XCTAssertEqual(try Data(contentsOf:layoutURL),homeBytes,"Category edits must not rewrite Home")
        }
    }
    func testSettingsBindingsAndManagerShareTheSameDurableScheme() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = try fixture(at:dir), suite = "app.mactaskbar.category-settings."+UUID().uuidString
        let controller = TaskbarController(stateDirectory:dir,e2e:false,settingsSuite:suite,shelfProof:true,shelfProofAppRoot:root)
        let settings = SettingsWindow(controller:controller); controller.settingsWindow = settings
        controller.shelf.onCategoriesChanged = { [weak settings] in settings?.updateStatus() }
        controller.shelf.start()
        defer {
            settings.categoryManager?.window.orderOut(nil); settings.window.orderOut(nil)
            controller.settings.defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:dir)
        }
        try await wait { controller.shelf.categoryControlsReady }
        settings.show(page:.launchpad)
        let automaticHeight = settings.window.frame.height
        settings.model.categoryGrouping.wrappedValue = .custom
        try await wait { controller.shelf.customCategories && !controller.shelf.categoryBusy }
        XCTAssertGreaterThan(settings.window.frame.height,automaticHeight)
        settings.showCategoryManager(selecting:"category:Music")
        let manager = try XCTUnwrap(settings.categoryManager)
        XCTAssertTrue(manager.window.sheetParent === settings.window)
        XCTAssertEqual(manager.selection.group,"category:Music")
        XCTAssertEqual(settings.model.categoryApps(in:"category:Music").map(\.id),["test.category.a"])
        let renamed = await controller.shelf.changeCategories(.edit(.rename("category:Music","Leisure")))
        XCTAssertTrue(renamed); XCTAssertEqual(settings.model.categoryGroups.first { $0.id == manager.selection.group }?.name,"Leisure")
        manager.close(); XCTAssertNil(manager.window.sheetParent)
        settings.model.newApplicationGrouping.wrappedValue = .other
        try await wait { controller.shelf.categorySnapshot.state.newApplications == .other && !controller.shelf.categoryBusy }
        settings.model.categoryGrouping.wrappedValue = .automatic
        try await wait { !controller.shelf.customCategories && !controller.shelf.categoryBusy }
        XCTAssertEqual(settings.window.frame.height,automaticHeight,accuracy:1)
        try await controller.shelf.stop()
    }
    func testHiddenAppsStayInCanonicalHomeAndDisappearFromEveryBrowseAndSearch() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let root = try fixture(at:dir), url = dir.appendingPathComponent("launcher-layout.json")
        var home = ShelfArrangement(root:["folder:test","test.category.c"],folders:["folder:test":.init(name:"Work",apps:["test.category.a","test.category.b"])])
        home.applePresetVersion = 1
        let bytes = try JSONEncoder().encode(home); try bytes.write(to:url)
        let portal = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[root]))
        portal.configure(.init(),alignment:.center,animation:.scale,style:.init())
        portal.start(); try await wait { portal.categoryControlsReady }
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32),on:screen,style:.init())
        try await wait { !portal.presentationAnimating }
        let hidden = await portal.changeCategories(.visibility(["test.category.a"],hidden:true)); XCTAssertTrue(hidden)
        let canvas = try XCTUnwrap(portal.canvas)
        XCTAssertEqual(canvas.items.first { $0.id == "folder:test" }?.previewIDs,["test.category.b"])
        portal.switchBrowseMode(.list)
        XCTAssertFalse(canvas.items.contains { $0.id == "test.category.a" })
        XCTAssertTrue(canvas.items.contains { $0.id == "test.category.b" })
        canvas.queryChanged?("Alpha"); try await Task.sleep(for:.milliseconds(250))
        XCTAssertTrue(canvas.items.isEmpty)
        canvas.queryChanged?(""); try await Task.sleep(for:.milliseconds(250))
        portal.switchBrowseMode(.categories)
        XCTAssertFalse(canvas.items.contains { $0.id == "category:Music" })
        portal.switchBrowseMode(.custom)
        let both = await portal.changeCategories(.visibility(["test.category.b"],hidden:true)); XCTAssertTrue(both)
        XCTAssertFalse(canvas.items.contains { $0.id == "folder:test" })
        let show = await portal.changeCategories(.visibility(["test.category.a"],hidden:false)); XCTAssertTrue(show)
        XCTAssertEqual(canvas.items.first { $0.id == "folder:test" }?.previewIDs,["test.category.a"])
        try await portal.stop()
        XCTAssertEqual(try Data(contentsOf:url),bytes,"Hide/show must never rewrite Home membership or positions")
        let resumed = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[root]))
        resumed.start(); try await wait { resumed.categoryControlsReady }
        XCTAssertEqual(resumed.hiddenApplications,["test.category.b"])
        try await resumed.stop()
    }
    func testEditingVisibleHomeDoesNotEraseHiddenAppsOrFolderMembers() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let root = try fixture(at:dir), url = dir.appendingPathComponent("launcher-layout.json")
        var home = ShelfArrangement(root:["test.category.c","folder:test"],folders:["folder:test":.init(name:"Work",apps:["test.category.a","test.category.b"])])
        home.applePresetVersion = 1
        try JSONEncoder().encode(home).write(to:url)
        let portal = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[root]))
        portal.start(); try await wait { portal.categoryControlsReady }
        let hidden = await portal.changeCategories(.visibility(["test.category.b","test.category.c"],hidden:true)); XCTAssertTrue(hidden)
        XCTAssertTrue(portal.change(.placeRoot(["folder:test":.init(page:0,column:2,row:0)],columns:8,rows:5)))
        XCTAssertTrue(portal.change(.rename("folder:test","Renamed")))
        try await portal.stop()
        let saved = try JSONDecoder().decode(ShelfArrangement.self,from:Data(contentsOf:url))
        XCTAssertEqual(Set(saved.root),["test.category.c","folder:test"])
        XCTAssertEqual(saved.folders["folder:test"]?.apps,["test.category.a","test.category.b"])
        XCTAssertEqual(saved.folders["folder:test"]?.name,"Renamed")
        XCTAssertEqual(saved.positions?["folder:test"],.init(page:0,column:2,row:0))
        XCTAssertEqual(portal.hiddenApplications,["test.category.b","test.category.c"])
    }
    func testHiddenLeadingHomeItemUsesSameCoordinatesForExtractionPreviewAndCommit() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        for anchored in [false,true] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:dir) }
            let root = try fixture(at:dir), url = dir.appendingPathComponent("launcher-layout.json")
            var home = ShelfArrangement(root:["test.category.c","test.category.a","folder:test"],folders:["folder:test":.init(name:"Work",apps:["test.category.b"])])
            home.applePresetVersion = 1
            if anchored { home.positions = ["test.category.a":.init(page:0,column:3,row:0)] }
            try JSONEncoder().encode(home).write(to:url)
            let portal = ShelfPortal(directory:dir,catalogueProvider:ApplicationIndex(directory:dir,roots:[root]))
            portal.configure(.init(),alignment:.center,animation:.scale)
            portal.start(); try await wait { portal.categoryControlsReady }
            portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32),on:screen,style:.init())
            try await wait { !portal.presentationAnimating }
            let hidden = await portal.changeCategories(.visibility(["test.category.c"],hidden:true)); XCTAssertTrue(hidden)
            let canvas = try XCTUnwrap(portal.canvas)
            let anchor = try XCTUnwrap(canvas.rootPositions["test.category.a"])
            XCTAssertGreaterThan(anchor.column,0,"The hidden Home item keeps its reserved cell")
            XCTAssertNotNil(canvas.beginDrag?("test.category.b"))
            let destination = ShelfGrid.Position(page:anchor.page,column:anchor.column+1,row:anchor.row)
            let preview = try XCTUnwrap(canvas.rootInsertionPlan?("test.category.b",destination))
            XCTAssertGreaterThan(try XCTUnwrap(preview["test.category.b"]).column,try XCTUnwrap(preview["test.category.a"]).column)
            XCTAssertTrue(canvas.commitRootInsertion?("test.category.b",destination) == true)
            canvas.endDrag?()
            try await portal.stop()
            let saved = try JSONDecoder().decode(ShelfArrangement.self,from:Data(contentsOf:url))
            XCTAssertEqual(saved.positions?["test.category.b"],preview["test.category.b"])
            XCTAssertEqual(Set(saved.root),["test.category.a","test.category.b","test.category.c"])
        }
    }
    func testManagerAllAppsUsesActiveGroupingAndPreservesScopeAcrossBatchMoves() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = try fixture(at:dir), suite = "app.mactaskbar.all-apps."+UUID().uuidString
        let controller = TaskbarController(stateDirectory:dir,e2e:false,settingsSuite:suite,shelfProof:true,shelfProofAppRoot:root)
        let settings = SettingsWindow(controller:controller); controller.settingsWindow = settings
        controller.shelf.onCategoriesChanged = { [weak settings] in settings?.updateStatus() }
        controller.shelf.start()
        defer {
            settings.categoryManager?.close(); settings.window.orderOut(nil)
            controller.settings.defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:dir)
        }
        try await wait { controller.shelf.categoryControlsReady }
        settings.show(page:.launchpad)
        settings.showCategoryManager()
        let manager = try XCTUnwrap(settings.categoryManager)
        XCTAssertTrue(manager.window.sheetParent === settings.window)
        XCTAssertEqual(manager.selection.group,ShelfCategoryManagerSelection.allAppsID)
        XCTAssertEqual(settings.model.categoryManagerApplications.map(\.id),["test.category.a","test.category.b","test.category.c"])
        XCTAssertEqual(settings.model.categoryGroupName(for:"test.category.a"),"Music")
        let enabled = await controller.shelf.changeCategories(.grouping(.custom)); XCTAssertTrue(enabled)
        let created = await controller.shelf.changeCategories(.edit(.create("Work",id:"category:custom:work"))); XCTAssertTrue(created)
        let moved = await controller.shelf.changeCategories(.edit(.moveApps(["test.category.a","test.category.b"],to:"category:custom:work")))
        XCTAssertTrue(moved); settings.model.refresh()
        manager.selection.reconcile(groups:settings.model.categoryGroups)
        XCTAssertEqual(manager.selection.group,ShelfCategoryManagerSelection.allAppsID)
        XCTAssertEqual(settings.model.categoryApps(in:"category:custom:work").map(\.id),["test.category.a","test.category.b"])
        manager.close(); settings.showCategoryManager(selecting:"category:custom:work")
        XCTAssertEqual(manager.selection.group,"category:custom:work")
        let automatic = await controller.shelf.changeCategories(.grouping(.automatic)); XCTAssertTrue(automatic)
        manager.selection.reconcile(groups:settings.model.categoryGroups)
        XCTAssertEqual(manager.selection.group,ShelfCategoryManagerSelection.allAppsID)
        XCTAssertEqual(settings.model.categoryGroupName(for:"test.category.a"),"Music","Automatic mode must not display inactive custom assignments")
        manager.close(); settings.showCategoryManager()
        XCTAssertEqual(manager.selection.group,ShelfCategoryManagerSelection.allAppsID)
        try await controller.shelf.stop()
    }
}

private final class CategoryWriteGate: @unchecked Sendable {
    private let lock = NSLock()
    private let barrier = DispatchSemaphore(value:0)
    private var shouldBlock = false
    private var shouldFail = false
    private var didEnter = false
    private var writes = 0
    var entered: Bool { lock.withLock { didEnter } }
    var count: Int { lock.withLock { writes } }
    func blockNext() { lock.withLock { shouldBlock = true } }
    func failNext() { lock.withLock { shouldFail = true } }
    func release() { barrier.signal() }
    func write(_ url: URL, _ data: Data) throws {
        let block = lock.withLock {
            writes += 1
            if shouldBlock { shouldBlock = false; didEnter = true; return true }
            return false
        }
        if block { _ = barrier.wait(timeout:.now()+5) }
        if lock.withLock({ let value = shouldFail; shouldFail = false; return value }) {
            throw CocoaError(.fileWriteNoPermission)
        }
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try data.write(to:url,options:.atomic)
    }
}
