import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfRemovalTests: XCTestCase {
    @MainActor func testRemovalInputIsTransparentAndPublishesCurrentTrackingState() {
        _ = NSApplication.shared
        let button = ShelfRemoveButton(frame:NSRect(x:0,y:0,width:24,height:24))
        button.isHidden = true; button.renderingMode = .liquidGlass
        XCTAssertFalse(button.presentation.value.visible)
        button.isHidden = false; button.layout()
        XCTAssertTrue(button.presentation.value.visible)
        XCTAssertTrue(button.presentation.value.glass)
        XCTAssertEqual(button.presentation.value.frame,button.frame)
        button.highlight(true)
        XCTAssertTrue(button.presentation.value.pressed)
        button.highlight(false)
        XCTAssertFalse(button.presentation.value.pressed)
        XCTAssertTrue(button.subviews.isEmpty,"System input does not allocate per-badge optical hosts")
    }
    func testAdministratorCancellationPreservesItsMeaning() async throws {
        do {
            _ = try await ShelfAuthorizedTrash.execute("error number -128")
            XCTFail("System cancellation must propagate")
        } catch is CancellationError {
            // The portal can restore interaction without retrying removal.
        } catch {
            XCTFail("Unexpected cancellation error: \(error)")
        }
        do {
            _ = try await ShelfAuthorizedTrash.execute("error \"Denied by macOS\" number -10004")
            XCTFail("Other failures must propagate")
        } catch {
            XCTAssertFalse(error is CancellationError)
            XCTAssertTrue(error.localizedDescription.contains("Denied by macOS"))
        }
    }
    func testAdministratorRequestIsTypedAndScriptHandlesQuotedPaths() throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at:root) }
        let app = try fixture(root,name:"Quote ' \" $(whoami)")
        let request = AuthorizedTrashRequest(source:app,identity:try .read(app),userID:getuid())
        let helper = URL(fileURLWithPath:"/Applications/Quote ' \" Tool.app/Contents/Helpers/TaskbarTrash")
        let source = try ShelfAuthorizedTrash.script(helper:helper,request:request)
        XCTAssertFalse(source.contains("$(whoami)"),"The app path travels only inside the encoded typed request")
        let script = try XCTUnwrap(NSAppleScript(source:source))
        var error: NSDictionary?
        XCTAssertTrue(script.compileAndReturnError(&error),"\(error as Any)")
        XCTAssertFalse(ShelfAuthorizedTrash.supports(app))
        XCTAssertTrue(ShelfAuthorizedTrash.supports(URL(fileURLWithPath:"/Applications/Fixture.app")))
        XCTAssertFalse(ShelfAuthorizedTrash.supports(URL(fileURLWithPath:"/System/Applications/Fixture.app")))
    }
    func testPermissionRecoveryRecognizesUnderlyingErrorsButNotCancellationOrOtherFailures() {
        let denied = NSError(domain:NSPOSIXErrorDomain,code:Int(EACCES))
        let wrapped = NSError(domain:NSCocoaErrorDomain,code:NSFileWriteUnknownError,userInfo:[NSUnderlyingErrorKey:denied])
        XCTAssertTrue(ShelfRemovalFailure.needsPermission(wrapped))
        XCTAssertTrue(ShelfRemovalFailure.needsPermission(NSError(domain:NSCocoaErrorDomain,code:NSFileWriteNoPermissionError)))
        XCTAssertTrue(ShelfRemovalFailure.needsPermission(NSError(domain:NSOSStatusErrorDomain,code:-54)))
        XCTAssertFalse(ShelfRemovalFailure.needsPermission(NSError(domain:NSCocoaErrorDomain,code:NSUserCancelledError,userInfo:[NSUnderlyingErrorKey:denied])))
        XCTAssertFalse(ShelfRemovalFailure.needsPermission(NSError(domain:NSPOSIXErrorDomain,code:Int(ENOENT))))
        XCTAssertFalse(ShelfRemovalFailure.needsPermission(ShelfRemovalError("App is still running")))
    }
    @MainActor func testErrorFooterDoesNotOverlapPagingOrRetryAndDoesNotMoveTheGrid() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:900,height:700))
        let panel = NSPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = canvas; panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        let apps = (0..<100).map { ShelfTileContent(id:"a:\($0)",name:"App \($0)",detail:"",folder:false,available:true) }
        canvas.project(apps,scope:nil,title:"",searching:false,selection:nil)
        let grid = canvas.scroll.frame
        let message = "Could not remove Pichon by Icons8: You do not have permission to move the application to the Trash."
        func check() {
            let dots = canvas.pageIndicators.isHidden ? [] : [canvas.pageIndicators]
            for dot in dots {
                XCTAssertFalse(dot.frame.intersects(canvas.status.messageFrame))
                if canvas.status.retryable { XCTAssertFalse(dot.frame.intersects(canvas.status.retryFrame)) }
                XCTAssertGreaterThanOrEqual(dot.frame.minY,canvas.scroll.frame.maxY)
            }
            if canvas.status.retryable { XCTAssertFalse(canvas.status.retryFrame.intersects(canvas.status.messageFrame)) }
            XCTAssertEqual(canvas.status.message,message)
            XCTAssertLessThanOrEqual(canvas.status.messageFrame.maxX,canvas.bounds.width-24)
        }
        canvas.showError(message,retryable:false); check()
        XCTAssertEqual(canvas.scroll.frame,grid)
        canvas.showError(message,retryable:true); check()
        canvas.frame.size.width = 600; canvas.needsLayout = true; canvas.layoutSubtreeIfNeeded(); check()
        canvas.project(Array(apps.prefix(1)),scope:nil,title:"",searching:false,selection:nil); check()
        canvas.project(apps,scope:"folder:f",title:"Folder",searching:false,selection:nil); check()
        canvas.showError(nil,retryable:false)
        XCTAssertTrue(canvas.status.isHidden); XCTAssertFalse(canvas.status.retryable)
    }
    @MainActor func testFeedbackProjectionAndQueuedRetryRespectCurrentFailure() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:900,height:700))
        var attempts = 0
        canvas.retryAction = { attempts += 1 }
        canvas.showError("Save failed",retryable:true)
        canvas.status.state.retrySave()
        XCTAssertEqual(attempts,1)
        canvas.showError(nil,retryable:false)
        canvas.status.state.retrySave()
        XCTAssertEqual(attempts,1,"A queued action must not retry a cleared failure")
        XCTAssertTrue(canvas.status.isHidden)
        canvas.project([],scope:nil,title:"",searching:true,selection:nil)
        XCTAssertFalse(canvas.empty.isHidden)
        XCTAssertEqual(canvas.empty.text,"No matching applications")
        canvas.project([],scope:"folder:f",title:"Folder",searching:false,selection:nil)
        XCTAssertEqual(canvas.empty.text,"No applications in this view")
        canvas.project([.init(id:"app:a",name:"A",detail:"",folder:false,available:true)],
                       scope:nil,title:"",searching:false,selection:nil)
        XCTAssertTrue(canvas.empty.isHidden)
    }
    @MainActor func testSharedEditingProfileAndEntrySettleReversal() throws {
        let first = ShelfEditingMotion.profile(id:"app.one"), second = ShelfEditingMotion.profile(id:"app.two")
        let av = first.samples.map(\.rotation), bv = second.samples.map(\.rotation)
        XCTAssertNotEqual(av,bv)
        XCTAssertGreaterThan(av.map(abs).max() ?? 0,0.023)
        XCTAssertLessThan(av.map(abs).max() ?? 1,0.036)
        XCTAssertEqual(av.first!,av.last!,accuracy:0.000001)
        guard !ShelfInteractionMotion.reduced else { return }
        let motion = ShelfTileMotionState(); motion.configureIdentity("app.one")
        motion.setEditing(true,animated:true,at:10)
        XCTAssertEqual(motion.pose(at:10),.zero)
        XCTAssertEqual(motion.pose(at:10.14).rotation,first.first.rotation,accuracy:0.000001)
        let before = motion.pose(at:10.7)
        motion.configureIdentity("app.one")
        XCTAssertEqual(motion.pose(at:10.7),before,"A retained identity must keep its epoch")
        motion.setEditing(false,animated:true,at:10.7)
        XCTAssertEqual(motion.pose(at:10.7),before)
        XCTAssertEqual(motion.pose(at:10.88),.zero)
        let settling = motion.pose(at:10.76)
        motion.setEditing(true,animated:true,at:10.76)
        XCTAssertEqual(motion.pose(at:10.76),settling,"Re-entry starts from the current settling pose")
    }
    @MainActor func testDragConcealEntryKeepsItsVisibleFadeWhileHidingSystemInput() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:1000,height:720))
        canvas.project([.init(id:"a",name:"A",detail:"",folder:false,available:true)],scope:nil,title:"",searching:false,selection:nil)
        let tile = canvas.content.tile(at:0)!
        let start = CACurrentMediaTime()
        tile.setDragConcealed(true,animated:true)
        XCTAssertEqual(tile.alphaValue,0,"System input is concealed immediately")
        let fading = tile.visual.motion.opacity(at:start+0.04)
        XCTAssertGreaterThan(fading,0); XCTAssertLessThan(fading,1,"The native alpha mirror must not cancel the visible SwiftUI fade")
        tile.setDragConcealed(false,animated:false)
        XCTAssertEqual(tile.visual.motion.opacity(at:CACurrentMediaTime()),1)
    }
    @MainActor func testSharedReflowConcealAndFolderTargetReversal() {
        let motion = ShelfTileMotionState()
        motion.setOffset(CGSize(width:80,height:20),animated:false,at:10)
        motion.setOffset(.zero,animated:true,at:10)
        let intermediate = motion.offset(at:10.1)
        XCTAssertGreaterThan(intermediate.width,0); XCTAssertLessThan(intermediate.width,80)
        motion.setOffset(CGSize(width:-20,height:0),animated:true,at:10.1)
        XCTAssertEqual(motion.offset(at:10.1),intermediate)
        motion.setOpacity(0,animated:true,at:10)
        XCTAssertEqual(motion.opacity(at:10),1)
        XCTAssertGreaterThan(motion.opacity(at:10.05),0); XCTAssertLessThan(motion.opacity(at:10.05),1)
        motion.setFolderScale(1.035,animated:true,at:10)
        let scale = motion.folderScale(at:10.1)
        XCTAssertGreaterThan(scale,1); XCTAssertLessThan(scale,1.035)
        motion.setFolderScale(1,animated:true,at:10.1)
        XCTAssertEqual(motion.folderScale(at:10.1),scale)
        XCTAssertEqual(motion.folderScale(at:10.32),1,accuracy:0.000001)
        motion.setOffset(CGSize(width:-20,height:0),animated:false,at:10.1)
        XCTAssertEqual(motion.offset(at:10.1),CGSize(width:-20,height:0),"Forced settlement must cancel the previous local trajectory")
    }
    @MainActor func testRemovalAccessibilityFollowsPageAndEditingState() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:900,height:700))
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:110,height:120))
        canvas.removalKind = { _ in .ordinary }
        tile.configure(.init(id:"a",name:"A",detail:"",folder:false,available:true),canvas:canvas)
        canvas.setEditingApps(true); tile.updateRemovalControl()
        XCTAssertTrue(tile.semantics.value.visible && tile.removeButton.presentation.value.visible)
        tile.setPageAccessible(false)
        XCTAssertFalse(tile.semantics.value.visible)
        XCTAssertTrue(tile.removeButton.isAccessibilityHidden())
        tile.updateRemovalControl()
        XCTAssertFalse(tile.semantics.value.visible,"Layout must not expose off-page controls")
        tile.setPageAccessible(true)
        XCTAssertTrue(tile.semantics.value.visible && tile.removeButton.presentation.value.visible)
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
        XCTAssertTrue(canvas.isAccessibilityHidden())
        XCTAssertTrue(canvas.hitTest(NSPoint(x:canvas.frame.midX,y:canvas.frame.midY)) === overlay,"Waiting for authentication must block underlying app clicks")
        canvas.setModalDimmed(true)
        XCTAssertEqual(canvas.subviews.count,count+1,"Reopening must not accumulate dim layers")
        canvas.setModalDimmed(false)
        XCTAssertEqual(canvas.subviews.count,count)
        XCTAssertFalse(canvas.isAccessibilityHidden())
    }
    @MainActor func testDialogCancelRemovesChildAndCompletesOnce() {
        _ = NSApplication.shared
        let parent = NSPanel(contentRect:NSRect(x:0,y:0,width:1000,height:720),styleMask:.borderless,backing:.buffered,defer:false)
        parent.isReleasedWhenClosed = false; parent.level = .popUpMenu
        let dialog = AppDialog(title:"Move fixture to Trash?",message:"Support files are kept.",details:"/Applications/Fixture.app",
            actions:[.init(id:0,title:"Move to Trash",destructive:true),.init(id:1,title:"Cancel",cancel:true)])
        var responses: [AppDialogResponse] = []
        let confirmation = AppDialogController(dialog:dialog,parent:parent) { responses.append($0) }
        confirmation.present()
        XCTAssertFalse(parent.ignoresMouseEvents)
        XCTAssertEqual(confirmation.window.level,parent.level)
        XCTAssertTrue(parent.childWindows?.contains(confirmation.window) == true)
        confirmation.respond(.action(1))
        XCTAssertEqual(responses,[.action(1)])
        XCTAssertFalse(confirmation.window.isVisible)
        XCTAssertFalse(parent.childWindows?.contains(confirmation.window) == true)
        confirmation.cancel(); XCTAssertEqual(responses.count,1)
        confirmation.present(); XCTAssertFalse(confirmation.window.isVisible)
        parent.orderOut(nil)
    }
    @MainActor func testPermissionDialogKeepsRecoveryActionsDistinctAndRestoresParent() throws {
        _ = NSApplication.shared
        let root = try root(); defer { try? FileManager.default.removeItem(at:root) }
        let target = try ShelfRemovalTarget(url:fixture(root))
        let parent = NSPanel(contentRect:NSRect(x:0,y:0,width:1000,height:720),styleMask:.borderless,backing:.buffered,defer:false)
        parent.isReleasedWhenClosed = false
        defer { parent.orderOut(nil) }
        let dialog = ShelfRemovalFailure.dialog(name:"Fixture",target:target,error:NSError(domain:NSCocoaErrorDomain,code:NSFileWriteNoPermissionError))
        XCTAssertEqual(Set(dialog.actions.map(\.id)).count,dialog.actions.count)
        XCTAssertTrue(dialog.actions.contains { $0.id == ShelfRemovalRecoveryAction.finder.rawValue })
        XCTAssertTrue(dialog.actions.contains { $0.id == ShelfRemovalRecoveryAction.appManagement.rawValue })
        for action in dialog.actions {
            var result: AppDialogResponse?
            let confirmation = AppDialogController(dialog:dialog,parent:parent) { result = $0 }
            confirmation.present(); confirmation.respond(.action(action.id))
            XCTAssertEqual(result,.action(action.id))
            XCTAssertFalse(confirmation.window.isVisible)
            XCTAssertFalse(parent.childWindows?.contains(confirmation.window) == true)
            XCTAssertTrue(FileManager.default.fileExists(atPath:target.url.path))
        }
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
        try FileManager.default.removeItem(at:second)
        let empty = await index.scan(), complete = await index.lastScanComplete
        XCTAssertTrue(empty.isEmpty); XCTAssertTrue(complete)
        let cached = await index.cached(); XCTAssertTrue(cached.isEmpty)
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
    @MainActor func testNativeRecycleOfNonWritableDirectoryNeedsPermission() async throws {
        guard ProcessInfo.processInfo.environment["TASKBAR_TEST_RECYCLE"] == "1" else { throw XCTSkip("Opt-in: exercise an owned read-only disposable app") }
        let root = try root()
        let app = try fixture(root,name:"MacTaskbar Read Only Test " + UUID().uuidString)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:app.path)
            try? FileManager.default.removeItem(at:root)
        }
        try FileManager.default.setAttributes([.posixPermissions:0o555],ofItemAtPath:app.path)
        do {
            try await ShelfRemovalTarget(url:app).recycle()
            XCTFail("Moving a non-writable directory between parents needs permission")
        } catch {
            XCTAssertTrue(ShelfRemovalFailure.needsPermission(error),"Actual error: \(error)")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath:app.path))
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
        tile.mouseDown(with:event(.leftMouseDown)); tile.mouseUp(with:event(.leftMouseUp))
        try await Task.sleep(nanoseconds:700_000_000); XCTAssertFalse(canvas.editingApps)
        tile.mouseDown(with:event(.leftMouseDown))
        tile.configure(.init(id:"b",name:"B",detail:"",folder:false,available:true),canvas:canvas)
        try await Task.sleep(nanoseconds:700_000_000); XCTAssertFalse(canvas.editingApps)
    }
}
