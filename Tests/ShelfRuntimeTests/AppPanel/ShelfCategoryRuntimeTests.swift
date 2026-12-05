import AppKit
import TaskbarCore
import XCTest
@testable import MacTaskbar

@MainActor final class ShelfCategoryRuntimeTests: XCTestCase {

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
}

