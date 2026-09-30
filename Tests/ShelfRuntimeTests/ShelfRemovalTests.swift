import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfRemovalTests: XCTestCase {
    @MainActor func testEditingMotionIsDesynchronizedBoundedAndCompositorDriven() throws {
        let first = ShelfEditingMotion.track(id:"app.one"), second = ShelfEditingMotion.track(id:"app.two")
        let a = try XCTUnwrap(first.animations?.first as? CAKeyframeAnimation)
        let b = try XCTUnwrap(second.animations?.first as? CAKeyframeAnimation)
        let av = try XCTUnwrap(a.values as? [Double]), bv = try XCTUnwrap(b.values as? [Double])
        XCTAssertNotEqual(av,bv)
        XCTAssertGreaterThan(av.map(abs).max() ?? 0,0.023)
        XCTAssertLessThan(av.map(abs).max() ?? 1,0.036)
        XCTAssertEqual(av.first!,av.last!,accuracy:0.000001,"Loop must join without a jump")
        let layer = CALayer()
        ShelfEditingMotion.update(layer,id:"a",active:true,reduced:false)
        XCTAssertNotNil(layer.animation(forKey:ShelfEditingMotion.loopKey))
        ShelfEditingMotion.update(layer,id:"a",active:false,reduced:false)
        XCTAssertNil(layer.animation(forKey:ShelfEditingMotion.loopKey))
        XCTAssertTrue(CATransform3DIsIdentity(layer.transform))
        XCTAssertNotNil(layer.animation(forKey:ShelfEditingMotion.transitionKey))
        ShelfEditingMotion.update(layer,id:"a",active:true,reduced:true)
        XCTAssertNil(layer.animation(forKey:ShelfEditingMotion.loopKey))
        XCTAssertNil(layer.animation(forKey:ShelfEditingMotion.transitionKey))
    }
    @MainActor func testRemovalAccessibilityFollowsPageAndEditingState() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:900,height:700))
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:110,height:120))
        canvas.removalKind = { _ in .ordinary }
        tile.configure(.init(id:"a",name:"A",detail:"",folder:false,available:true),canvas:canvas)
        canvas.setEditingApps(true); tile.updateRemovalControl()
        XCTAssertTrue(tile.removeButton.isAccessibilityElement())
        tile.setPageAccessible(false)
        XCTAssertFalse(tile.removeButton.isAccessibilityElement())
        XCTAssertTrue(tile.removeButton.isAccessibilityHidden())
        tile.updateRemovalControl()
        XCTAssertTrue(tile.removeButton.isAccessibilityHidden(),"Layout must not expose off-page controls")
        tile.setPageAccessible(true)
        XCTAssertTrue(tile.removeButton.isAccessibilityElement())
        canvas.setEditingApps(false); tile.updateRemovalControl()
        XCTAssertTrue(tile.removeButton.isAccessibilityHidden())
    }
    @MainActor func testRemovalDimmingStaysInsideRoundedPanelAndIsRemoved() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:34,y:34,width:1000,height:720))
        let count = canvas.subviews.count
        canvas.setModalDimmed(true)
        let overlay = try XCTUnwrap(canvas.subviews.last)
        XCTAssertEqual(overlay.frame,canvas.bounds,"Transparent animation padding must remain outside the scrim")
        XCTAssertEqual(overlay.layer?.cornerRadius,18)
        XCTAssertTrue(canvas.isAccessibilityHidden())
        canvas.setModalDimmed(true)
        XCTAssertEqual(canvas.subviews.count,count+1,"Reopening must not accumulate dim layers")
        canvas.setModalDimmed(false)
        XCTAssertEqual(canvas.subviews.count,count)
        XCTAssertFalse(canvas.isAccessibilityHidden())
    }
    @MainActor func testNativeConfirmationCancelRestoresInteractionAfterDetailsLayout() throws {
        _ = NSApplication.shared
        let parent = NSPanel(contentRect:NSRect(x:0,y:0,width:1000,height:720),styleMask:.borderless,backing:.buffered,defer:false)
        parent.isReleasedWhenClosed = false; parent.level = .popUpMenu
        let alert = NSAlert(); alert.messageText = "Move fixture to Trash?"
        alert.addButton(withTitle:"Move to Trash"); alert.addButton(withTitle:"Cancel")
        let detail = ShelfRemovalDetails(path:"/Applications/Fixture.app",otherCopies:false)
        alert.accessoryView = detail
        var responses: [NSApplication.ModalResponse] = []
        let confirmation = ShelfRemovalConfirmation(alert:alert,parent:parent) { responses.append($0) }
        detail.resized = { [weak confirmation] in confirmation?.layout() }
        confirmation.present()
        XCTAssertFalse(parent.ignoresMouseEvents,"Ignoring a parent window also blocks its native child")
        XCTAssertEqual(alert.window.level,parent.level)
        XCTAssertTrue(parent.childWindows?.contains(alert.window) == true,"Native child ordering keeps the alert above its parent")
        let toggle = try XCTUnwrap(detail.subviews.compactMap { $0 as? NSButton }.first)
        toggle.performClick(nil)
        alert.buttons[1].performClick(nil)
        XCTAssertEqual(responses,[.alertSecondButtonReturn])
        XCTAssertFalse(parent.ignoresMouseEvents); XCTAssertFalse(alert.window.isVisible)
        confirmation.cancel(); XCTAssertEqual(responses.count,1)
        confirmation.present(); XCTAssertFalse(parent.ignoresMouseEvents)
        parent.orderOut(nil)
    }
    private func fixture(_ root: URL, name: String = "Fixture") throws -> URL {
        let app = root.appendingPathComponent(name + ".app")
        let contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"),withIntermediateDirectories: true)
        let info: [String:Any] = ["CFBundleIdentifier":"test.removal.fixture","CFBundleName":name,"CFBundleExecutable":"fixture","CFBundlePackageType":"APPL"]
        try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0).write(to:contents.appendingPathComponent("Info.plist"))
        let executable = contents.appendingPathComponent("MacOS/fixture")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:executable.path)
        return app.resolvingSymlinksInPath().standardizedFileURL
    }
    private func root() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        return root
    }
    func testProtectedLocationsAndNonAppDirectoriesAreRejected() throws {
        for path in ["/System/Applications/Mail.app","/System/Cryptexes/App/System/Applications/Safari.app","/usr/local/Foo.app"] {
            XCTAssertTrue(ShelfRemovalKind.protectedPath(URL(fileURLWithPath:path)))
            XCTAssertThrowsError(try ShelfRemovalTarget(url:URL(fileURLWithPath:path)))
        }
        let root = try root(); defer { try? FileManager.default.removeItem(at:root) }
        XCTAssertThrowsError(try ShelfRemovalTarget(url:root))
        XCTAssertFalse(ShelfRemovalKind.protectedPath(URL(fileURLWithPath:"/Applications/Pages.app")))
    }
    func testReplacementAndSymlinkCannotRedirectConfirmedDeletion() throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at:root) }
        let app = try fixture(root), target = try ShelfRemovalTarget(url:app)
        try target.validate()
        try FileManager.default.moveItem(at:app,to:root.appendingPathComponent("Original.app"))
        _ = try fixture(root)
        XCTAssertThrowsError(try target.validate())
        let alias = root.appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:app)
        XCTAssertThrowsError(try ShelfRemovalTarget(url:alias))
    }
    @MainActor func testFailedRecycleLeavesApplicationAndDoesNotClaimSuccess() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at:root) }
        let app = try fixture(root), target = try ShelfRemovalTarget(url:app)
        do { try await target.recycle(using: { _ in [:] }); XCTFail("Missing result must fail") } catch {}
        do { try await target.recycle(using: { _ in throw ShelfRemovalError("Denied") }); XCTFail("Error must propagate") } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath:app.path))
    }
    @MainActor func testRecycleOnlyExactCopyAndIndexKeepsAlternative() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at:root) }
        let first = try fixture(root,name:"A"), second = try fixture(root,name:"B")
        let index = ApplicationIndex(directory:root,roots:[root])
        let before = await index.scan()
        XCTAssertEqual(before.count,1); XCTAssertEqual(before.first?.url,first); XCTAssertEqual(before.first?.alternatives,[second])
        let target = try ShelfRemovalTarget(url:first)
        let trash = root.appendingPathComponent("Trash")
        try FileManager.default.createDirectory(at:trash,withIntermediateDirectories:true)
        try await target.recycle(using: { urls in
            XCTAssertEqual(urls,[first])
            let destination = trash.appendingPathComponent("Removed.bundle")
            try FileManager.default.moveItem(at:first,to:destination)
            return [first:destination]
        })
        let after = await index.scan()
        XCTAssertEqual(after.count,1); XCTAssertEqual(after.first?.url,second)
        XCTAssertTrue(FileManager.default.fileExists(atPath:second.path))
    }
    @MainActor func testNativeRecycleOfOwnedDisposableFixture() async throws {
        guard ProcessInfo.processInfo.environment["TASKBAR_TEST_RECYCLE"] == "1" else { throw XCTSkip("Opt-in: move an owned disposable app into the real Trash") }
        let root = try root(); defer { try? FileManager.default.removeItem(at:root) }
        let app = try fixture(root,name:"MacTaskbar Removal Test " + UUID().uuidString)
        var recycled: URL?
        try await ShelfRemovalTarget(url:app).recycle(using: { urls in
            let result = try await NSWorkspace.shared.recycle(urls); recycled = result.first(where: { $0.key.standardizedFileURL.path == app.path })?.value; return result
        })
        XCTAssertFalse(FileManager.default.fileExists(atPath:app.path))
        let destination = try XCTUnwrap(recycled)
        XCTAssertTrue(FileManager.default.fileExists(atPath:destination.path))
        // Restore the owned fixture from Trash for normal temporary-directory cleanup.
        try FileManager.default.moveItem(at:destination,to:app)
    }
    @MainActor func testLongPressEntersEditingWithoutLaunchingAndBadgeRespectsProtection() async throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:900,height:700))
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:110,height:120))
        let panel = NSPanel(contentRect:NSRect(x:100,y:100,width:110,height:120),styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = tile; panel.orderFrontRegardless()
        defer { tile.cancelLongPress(); panel.orderOut(nil) }
        canvas.removalKind = { _ in .ordinary }
        tile.configure(.init(id:"a",name:"A",detail:"",folder:false,available:true),canvas:canvas)
        var launches = 0
        canvas.releaseInput = { _,inside in if inside { launches += 1 } }
        func event(_ type: NSEvent.EventType, _ x: CGFloat = 40) -> NSEvent {
            NSEvent.mouseEvent(with:type,location:NSPoint(x:x,y:40),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
        }
        tile.mouseDown(with:event(.leftMouseDown))
        try await Task.sleep(nanoseconds:700_000_000)
        XCTAssertTrue(canvas.editingApps)
        tile.mouseUp(with:event(.leftMouseUp))
        XCTAssertEqual(launches,0)
        tile.updateRemovalControl(); XCTAssertFalse(tile.removeButton.isHidden)
        canvas.removalKind = { _ in .protected }; tile.updateRemovalControl(); XCTAssertTrue(tile.removeButton.isHidden)
        canvas.setEditingApps(false)
        tile.mouseDown(with:event(.leftMouseDown))
        tile.mouseDragged(with:event(.leftMouseDragged,48)) // Even a disallowed drag cancels the hold.
        try await Task.sleep(nanoseconds:700_000_000)
        XCTAssertFalse(canvas.editingApps)
        tile.mouseUp(with:event(.leftMouseUp,48))
    }
    @MainActor func testReleaseAndCellReuseCancelLongPress() async throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:900,height:700))
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:110,height:120))
        let panel = NSPanel(contentRect:tile.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = tile; panel.orderFrontRegardless(); defer { tile.cancelLongPress(); panel.orderOut(nil) }
        tile.configure(.init(id:"a",name:"A",detail:"",folder:false,available:true),canvas:canvas)
        func event(_ type: NSEvent.EventType) -> NSEvent { NSEvent.mouseEvent(with:type,location:NSPoint(x:40,y:40),modifierFlags:[],timestamp:1,windowNumber:panel.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)! }
        tile.mouseDown(with:event(.leftMouseDown)); tile.mouseUp(with:event(.leftMouseUp))
        try await Task.sleep(nanoseconds:700_000_000); XCTAssertFalse(canvas.editingApps)
        tile.mouseDown(with:event(.leftMouseDown))
        tile.configure(.init(id:"b",name:"B",detail:"",folder:false,available:true),canvas:canvas)
        try await Task.sleep(nanoseconds:700_000_000); XCTAssertFalse(canvas.editingApps)
    }
}
