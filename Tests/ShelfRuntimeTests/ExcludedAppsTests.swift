import AppKit
import SwiftUI
import XCTest
import TaskbarCore
@testable import MacTaskbar

@MainActor final class ExcludedAppsTests: XCTestCase {
    func testMetadataLoadsOffMainAndKeepsOnlyLatestRequestedApps() async {
        let entered = expectation(description: "Slow app lookup started")
        let latest = expectation(description: "Latest app metadata published")
        let heartbeat = expectation(description: "Main loop remains responsive")
        let release = DispatchSemaphore(value: 0)
        let loader = ExcludedAppMetadataLoader { id in
            XCTAssertFalse(Thread.isMainThread)
            if id == "old" {
                entered.fulfill()
                XCTAssertEqual(release.wait(timeout: .now()+5),.success)
            }
            return ExcludedTaskbarApp(id: id,name: "Resolved "+id)
        }
        loader.changed = { if loader.entries["new"] != nil { latest.fulfill() } }
        loader.request(["old"])
        await fulfillment(of: [entered],timeout: 2)
        for _ in 0..<1000 { loader.request(["new"]) }
        DispatchQueue.main.async { heartbeat.fulfill() }
        await fulfillment(of: [heartbeat],timeout: 1)
        XCTAssertTrue(loader.entries.isEmpty)
        release.signal()
        await fulfillment(of: [latest],timeout: 2)
        XCTAssertEqual(Set(loader.entries.keys),["new"])
        XCTAssertEqual(loader.entries["new"]?.name,"Resolved new")
        loader.changed = nil
        loader.request([])
        XCTAssertTrue(loader.entries.isEmpty)
    }

    func testAppPickerModelDeduplicatesPersistsAndRejectsInvalidBundles() throws {
        let suite = "app.mactaskbar.exclusions."+UUID().uuidString
        let settings = Settings(suite:suite), model = SettingsPanelModel(settings:settings)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = dir.appendingPathComponent("Owned.app")
        try FileManager.default.createDirectory(at:app.appendingPathComponent("Contents"),withIntermediateDirectories:true)
        try PropertyListSerialization.data(fromPropertyList:["CFBundleIdentifier":"test.owned","CFBundleName":"Owned","CFBundlePackageType":"APPL"],format:.xml,options:0)
            .write(to:app.appendingPathComponent("Contents/Info.plist"))
        defer { settings.defaults.removePersistentDomain(forName:suite); try? FileManager.default.removeItem(at:dir) }
        XCTAssertTrue(settings.excludedTaskbarApps.isEmpty)
        settings.shelfAppearance = .light; settings.groupItemsByApp = false
        var changes = 0; settings.changed = { changes += 1 }
        model.refresh(); let before = model.revision
        model.addExcludedApps([app,app])
        XCTAssertEqual(settings.excludedTaskbarApps,["test.owned"])
        XCTAssertEqual(Settings(suite:suite).excludedTaskbarApps,["test.owned"])
        XCTAssertEqual(changes,1); XCTAssertGreaterThan(model.revision,before)
        model.addExcludedApps([app]); XCTAssertEqual(changes,1)
        model.addExcludedApps([dir]); XCTAssertFalse(model.excludedAppError.isEmpty)
        XCTAssertEqual(settings.excludedTaskbarApps,["test.owned"])
        model.removeExcludedApp("test.owned")
        XCTAssertTrue(Settings(suite:suite).excludedTaskbarApps.isEmpty)
        XCTAssertEqual(changes,2); XCTAssertTrue(model.excludedAppError.isEmpty)
        XCTAssertEqual(settings.shelfAppearance,.light); XCTAssertFalse(settings.groupItemsByApp)
    }

    func testRenderedExclusionKeepsInventoryOrderAndParkedRecovery() throws {
        _ = NSApplication.shared
        let display = try XCTUnwrap(DisplayState.read().first)
        let suite = "app.mactaskbar.exclusion-render."+UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let c = TaskbarController(stateDirectory:dir,e2e:false,settingsSuite:suite,shelfProof:true)
        defer {
            c.panels.values.forEach { $0.stopPresentation() }; c.desktopPanelCache.removeAll()
            c.settings.defaults.removePersistentDomain(forName:suite); try? FileManager.default.removeItem(at:dir)
        }
        c.displays = [display]; c.activeSpaces = [display.uuid:100]
        c.settings.groupItemsByApp = false
        let one = TrackedWindow(identity:.init(pid:42,launched:1,windowID:1),appName:"One",bundleID:"test.one",title:"One",
            frame:display.geometry.frame.insetBy(dx:100,dy:100),spaces:[100],minimized:false,fullScreen:false,appHidden:false,focused:false)
        var two = one; two.identity = .init(pid:42,launched:1,windowID:2); two.bundleID = "test.two"; two.appName = "Two"
        c.windows = [one,two]; c.windowOrder.reconcile(c.windows.map { LayoutItem(app:$0.bundleID,windows:[$0.token]) })
        c.panels[display.geometry.id] = c.makePanel(display:display)
        let panel = try XCTUnwrap(c.panels[display.geometry.id])
        c.render(); XCTAssertEqual(panel.buttons.count,2)
        let order = c.windowOrder
        c.settings.excludedTaskbarApps = ["test.one"]; c.render()
        XCTAssertEqual(panel.buttons.map { $0.accessibilityIdentifier() },["window-2"])
        XCTAssertEqual(c.windows,[one,two]); XCTAssertEqual(c.windows(on:display).count,2)
        XCTAssertEqual(c.windowOrder,order)
        c.parked[one.identity] = ParkedWindow(identity:one.identity,original:one.frame,parked:one.frame,
            displayID:display.geometry.id,spaces:one.spaces,title:one.title)
        c.render(); XCTAssertFalse(panel.rescue.isHidden)
        XCTAssertNotNil(c.parked[one.identity]); XCTAssertEqual(panel.buttons.count,1)
        c.settings.groupItemsByApp = true; c.settings.mergeMode = .always; c.render()
        XCTAssertEqual(panel.buttons.map { $0.accessibilityIdentifier() },["group-test.two"])
        c.settings.excludedTaskbarApps = []; c.render(); XCTAssertEqual(panel.buttons.count,2)
        XCTAssertEqual(c.windowOrder,order)
    }

    func testNativeExcludedListLightAndDark() async throws {
        guard let path = ProcessInfo.processInfo.environment["TASKBAR_EXCLUSIONS_VISUAL"] else { throw XCTSkip("Opt-in native excluded-app list screenshots") }
        _ = NSApplication.shared
        let suite = "app.mactaskbar.exclusion-visual."+UUID().uuidString
        let settings = Settings(suite:suite), model = SettingsPanelModel(settings:settings)
        settings.excludedTaskbarApps = ["com.apple.Safari","com.apple.finder","test.uninstalled.app"]
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:540,height:265),styleMask:[.titled],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.title = "Excluded apps"
        window.contentViewController = NSHostingController(rootView:ExcludedAppsSettings(model:model).padding(20)
            .frame(width:540,height:265,alignment:.topLeading))
        window.center()
        defer { window.orderOut(nil); settings.defaults.removePersistentDomain(forName:suite) }
        let evidence = URL(fileURLWithPath:path)
        try FileManager.default.createDirectory(at:evidence,withIntermediateDirectories:true)
        for (name,appearance) in [("light",NSAppearance.Name.aqua),("dark",.darkAqua)] {
            window.appearance = NSAppearance(named:appearance); window.makeKeyAndOrderFront(nil)
            window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded(); CATransaction.flush()
            try await Task.sleep(nanoseconds:200_000_000)
            let id = WindowIdentity(pid:getpid(),launched:try XCTUnwrap(ProcessLaunch.kernelTime(getpid())),windowID:UInt32(window.windowNumber))
            let result = await SnapshotService().capture(id,fresh:true)
            let image = try XCTUnwrap(result)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(image.tiffRepresentation)))
            XCTAssertGreaterThan(bitmap.pixelsWide,500)
            try bitmap.representation(using:.png,properties:[:])?.write(to:evidence.appendingPathComponent(name+"-excluded-apps.png"))
        }
    }
}
