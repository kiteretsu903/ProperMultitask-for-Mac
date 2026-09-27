import XCTest
import AppKit
@testable import MacTaskbar
@testable import TaskbarCore

final class ShelfServiceTests: XCTestCase {
    @MainActor func testDelayedArtworkHideReopenKeepsSameWorkAndBitmap() async throws {
        let gate = DispatchSemaphore(value: 0)
        let worker = DelayedArtwork(gate: gate)
        let queue = ArtworkQueue(prepare: { _,pixels in worker.run(pixels) })
        let app = ShelfApplication(id: "a",name: "A",url: URL(fileURLWithPath: "/fixture.app"),alternatives: [],revision: "1",keys: ["a"])
        queue.request([app],scale: 2)
        for _ in 0..<100 where worker.count == 0 { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(worker.count,1)
        queue.hide(); queue.request([app],scale: 2)
        XCTAssertEqual(queue.diagnostics["active"],1)
        gate.signal()
        for _ in 0..<200 where queue.image(queue.key(app,scale: 2)) == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertNotNil(queue.image(queue.key(app,scale: 2)))
        XCTAssertLessThanOrEqual(worker.maximumActive,2)
        XCTAssertEqual(worker.count,1,"Hide/reopen must not repeat icon work")
        let image = queue.image(queue.key(app,scale: 2))
        queue.hide(); queue.request([app],scale: 1)
        XCTAssertTrue(queue.image(queue.key(app,scale: 1)) === image)
    }
    func testCachedCatalogueSeedsFallbackWhenFirstScanFails() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory,withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = ShelfApplication(id: "cached",name: "Cached",url: directory.appendingPathComponent("a.app"),alternatives: [],revision: "1",keys: ["cached"])
        try JSONEncoder().encode([app]).write(to: directory.appendingPathComponent("shelf-catalogue.json"))
        let invalidRoot = directory.appendingPathComponent("file-not-directory")
        try Data("x".utf8).write(to: invalidRoot)
        let index = ApplicationIndex(directory: directory,roots: [invalidRoot])
        let cached = await index.cached(); XCTAssertEqual(cached.map(\.id),["cached"])
        let scan = await index.scan(); XCTAssertEqual(scan.map(\.id),["cached"])
        let complete = await index.lastScanComplete; XCTAssertFalse(complete)
    }
    func testDiscoveryIncludesAccessoryAppsButExcludesBackgroundAndNonexecutables() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory,withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for (id,accessory,background,executable) in [("ordinary",false,false,true),("accessory",true,false,true),("daemon",false,true,true),("broken",false,false,false)] {
            let app = directory.appendingPathComponent(id+".app/Contents")
            let binary = app.appendingPathComponent("MacOS/main")
            try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(),withIntermediateDirectories: true)
            let info: [String:Any] = ["CFBundleIdentifier":"test."+id,"CFBundleName":id,"CFBundlePackageType":"APPL","CFBundleExecutable":"main","LSUIElement":accessory,"LSBackgroundOnly":background,"LSApplicationCategoryType":"public.app-category.utilities"]
            try PropertyListSerialization.data(fromPropertyList: info,format: .xml,options: 0).write(to: app.appendingPathComponent("Info.plist"))
            if executable {
                try Data("fixture executable, never run".utf8).write(to: binary)
                try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath: binary.path)
            }
        }
        let index = ApplicationIndex(directory: directory,roots: [directory])
        let apps = await index.scan()
        XCTAssertEqual(Set(apps.map(\.id)),Set(["test.ordinary","test.accessory"]))
        XCTAssertTrue(apps.allSatisfy { $0.category == "public.app-category.utilities" })
    }
    @MainActor func testArtworkRequestFloodRemainsBoundedAndDeduplicated() async throws {
        let gate = DispatchSemaphore(value: 0), workerGate = DispatchSemaphore(value: 0)
        let worker = DelayedArtwork(gate: workerGate)
        // Hold the two active jobs while repeatedly reprioritizing a much larger inventory.
        let queue = ArtworkQueue(prepare: { _,pixels in _ = gate.wait(timeout: .now()+2); workerGate.signal(); return worker.run(pixels) })
        let apps = (0..<265).map { ShelfApplication(id: "a\($0)",name: "A",url: URL(fileURLWithPath: "/fixture\($0).app"),alternatives: [],revision: "1",keys: ["a"]) }
        queue.request(apps,scale: 2); queue.request(apps+apps,scale: 2)
        XCTAssertEqual(queue.diagnostics["active"],2); XCTAssertLessThanOrEqual(queue.diagnostics["pending"] ?? 999,96)
        queue.stop(); XCTAssertEqual(queue.diagnostics["pending"],0)
        gate.signal(); gate.signal()
        for _ in 0..<100 where queue.diagnostics["active"] != 0 { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(queue.diagnostics["active"],0); XCTAssertEqual(queue.diagnostics["cacheBytes"],0)
    }
    @MainActor func testPageLayoutAtExactBoundaryRealizesAtMostThreePages() {
        let layout = ShelfPageLayout(); layout.count = 265
        let first = layout.layoutAttributesForElements(in: NSRect(x: 0,y: 0,width: 712,height: 404))
        XCTAssertLessThanOrEqual(first.count,layout.capacity*2)
        let middle = layout.layoutAttributesForElements(in: NSRect(x: 712*3,y: 0,width: 712,height: 404))
        XCTAssertEqual(middle.count,layout.capacity*3)
        XCTAssertEqual(Set(middle.map { $0.indexPath!.item/layout.capacity }),Set([2,3,4]))
        for fraction in stride(from: 0.1,to: 1.0,by: 0.1) {
            let moving = layout.layoutAttributesForElements(in: NSRect(x: 712*(3+fraction),y: 0,width: 712,height: 404))
            XCTAssertLessThanOrEqual(moving.count,layout.capacity*3)
            let pages = Set(moving.map { $0.indexPath!.item/layout.capacity })
            XCTAssertTrue(pages.contains(3)); XCTAssertTrue(pages.contains(4))
        }
    }
    @MainActor func testRenameSurvivesEditorHandoffAndCommitsActualFocusLoss() async throws {
        // This component window is never ordered front, activated, or shown.
        _ = NSApplication.shared
        let panel = ShelfPanel(contentRect: NSRect(x: 0,y: 0,width: 760,height: 570),styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        let canvas = ShelfCanvas(frame: NSRect(x: 0,y: 0,width: 760,height: 570))
        panel.contentView = canvas
        defer { canvas.cancelRename(); panel.contentView = nil }
        var committed: [String] = []
        canvas.renameCommit = { committed.append($0) }
        canvas.project([],scope: "folder:test",title: "Original",searching: false,selection: nil)
        panel.makeFirstResponder(canvas.collection)
        canvas.beginRename("Original")
        XCTAssertFalse(canvas.rename.isHidden)
        XCTAssertNotNil(canvas.rename.currentEditor())
        // A stale notification must not close a newly attached editor for the same field.
        canvas.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification,object: canvas.rename))
        await Task.yield()
        try await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertFalse(canvas.rename.isHidden)
        XCTAssertTrue(committed.isEmpty)
        canvas.rename.stringValue = "Renamed"
        panel.makeFirstResponder(canvas.collection)
        try await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertTrue(canvas.rename.isHidden)
        XCTAssertEqual(committed,["Renamed"])
    }
    @MainActor func testCancelledRenameInvalidatesQueuedEndNotification() async throws {
        _ = NSApplication.shared
        let panel = ShelfPanel(contentRect: NSRect(x: 0,y: 0,width: 760,height: 570),styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        let canvas = ShelfCanvas(frame: NSRect(x: 0,y: 0,width: 760,height: 570)); panel.contentView = canvas
        defer { canvas.cancelRename(); panel.contentView = nil }
        var committed: [String] = []; canvas.renameCommit = { committed.append($0) }
        canvas.beginRename("First")
        canvas.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification,object: canvas.rename))
        canvas.cancelRename(); canvas.beginRename("Second")
        try await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertFalse(canvas.rename.isHidden); XCTAssertEqual(canvas.rename.stringValue,"Second"); XCTAssertTrue(committed.isEmpty)
    }
    @MainActor func testProjectionRetainsRootAndActiveDragCollectionsUntilSessionEnds() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0,y: 0,width: 1000,height: 720))
        let root = (0..<80).map { ShelfTileContent(id: "app:\($0)",name: "App \($0)",detail: "",folder: false,available: true) }
        canvas.project(root,scope: nil,title: "",searching: false,selection: root[0].id)
        let source = canvas.collection
        canvas.draggingProjection = true
        canvas.project(Array(root.prefix(2)),scope: "folder:test",title: "Folder",searching: false,selection: root[0].id)
        // Opening a folder retains the root separately so closing can reuse its
        // prepared cells. The native drag source need not be the active list.
        XCTAssertFalse(canvas.collection === source)
        XCTAssertNotNil(source.superview)
        let folder = canvas.collection
        canvas.project(Array(root.prefix(1)),scope: "folder:test",title: "Folder",searching: false,selection: root[0].id)
        XCTAssertTrue(canvas.collection === folder)
        canvas.draggingProjection = false
        canvas.project(Array(root.prefix(1)),scope: "folder:test",title: "Folder",searching: false,selection: root[0].id)
        XCTAssertFalse(canvas.collection === folder)
        XCTAssertEqual(canvas.collection.numberOfItems(inSection: 0),1)
        canvas.project(root,scope: nil,title: "",searching: false,selection: root[0].id)
        XCTAssertTrue(canvas.collection === source)
        XCTAssertEqual(canvas.collection.numberOfItems(inSection: 0),80)
    }
    func testShelfCustomizationPersistsIndependentlyAndNormalizesBounds() {
        let suite = "app.mactaskbar.test.shelf-config."+UUID().uuidString
        let first = Settings(suite: suite)
        defer { first.defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(first.shelfConfiguration,.init(columns: 8,rows: 5))
        first.shelfConfiguration = .init(columns: 12,rows: 6,width: 1240,height: 850)
        XCTAssertEqual(Settings(suite: suite).shelfConfiguration,.init(columns: 12,rows: 6,width: 1240,height: 850))
        XCTAssertEqual(ShelfConfiguration(columns: 0,rows: 99,width: .nan,height: .infinity),.init(columns: 6,rows: 7))
    }
    @MainActor func testCenteredPlacementIgnoresOpenerMovementAndLeftPlacementTracksIt() {
        let visible = NSRect(x: -1600,y: -900,width: 1600,height: 900)
        let left = NSRect(x: -1550,y: -890,width: 32,height: 32), shifted = NSRect(x: -1300,y: -890,width: 32,height: 32)
        let first = ShelfPortal.frame(anchor: left,visible: visible)
        XCTAssertEqual(first.midX,visible.midX,accuracy: 0.01)
        XCTAssertEqual(first,ShelfPortal.frame(anchor: shifted,visible: visible))
        XCTAssertEqual(ShelfPortal.frame(anchor: left,visible: visible,alignment: .left).minX,left.minX)
        XCTAssertEqual(ShelfPortal.frame(anchor: shifted,visible: visible,alignment: .left).minX,shifted.minX)
        let large = ShelfPortal.frame(anchor: left,visible: visible,configuration: .init(width: 1440,height: 1000))
        XCTAssertTrue(visible.contains(large))
    }
    @MainActor func testAppleAndUserItemsSharePagesWithoutEmptySlots() {
        let layout = ShelfPageLayout(); layout.count = 88
        for columns in [6,8,12] {
            layout.columns = columns; layout.rows = 5
            let ranges = (0..<layout.pageCount).map { layout.indices(on: $0) }
            XCTAssertEqual(ranges.flatMap(Array.init),Array(0..<88))
            for index in 0..<88 {
                let frame = layout.layoutAttributesForItem(at: IndexPath(item: index,section: 0))!.frame
                XCTAssertEqual(Int(frame.minX/layout.width),index/layout.capacity)
                XCTAssertEqual(layout.slot(for: index),index)
            }
        }
        layout.columns = ShelfConfiguration().columns
        XCTAssertEqual(layout.indices(on: 0),Array(0..<40))
        XCTAssertEqual(layout.page(for: 36),0,"User items immediately follow the 36 Apple entries")
        XCTAssertEqual(layout.page(for: 40),1)
    }
    @MainActor func testNegativeOriginPlacementStaysWithinSelectedScreen() {
        let visible = NSRect(x: -1920,y: -200,width: 1920,height: 1080)
        for anchor in [NSRect(x: -1910,y: -195,width: 32,height: 32),NSRect(x: -50,y: 800,width: 32,height: 32)] {
            let rect = ShelfPortal.frame(anchor: anchor,visible: visible)
            XCTAssertTrue(visible.insetBy(dx: 12,dy: 12).contains(rect)); XCTAssertLessThanOrEqual(rect.width,1000)
        }
        let tiny = NSRect(x: -100,y: 0,width: 240,height: 300)
        XCTAssertTrue(tiny.contains(ShelfPortal.frame(anchor: .zero,visible: tiny)))
    }
    @MainActor func testFailedQuitKeepOpenPreservesUnsavedSnapshotAndRetry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory,withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("launcher-layout.json")
        let original = ShelfArrangement(root: ["a","b"])
        try JSONEncoder().encode(original).write(to: url)
        let fault = RuntimeSaveFault()
        let writer = ShelfSnapshotWriter(url: url,fail: { try fault.fail($0) })
        let portal = ShelfPortal(directory: directory,catalogueProvider: ApplicationIndex(directory: directory,roots: [url]),storage: writer)
        portal.start()
        for _ in 0..<200 where !portal.persistenceState.loaded { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(portal.change(.move("a",folder: nil,index: 2)))
        await portal.drainSaves(); XCTAssertNotNil(portal.persistenceState.error)
        do { try await portal.stop(); XCTFail("Failed save must be reported to the host") } catch {}
        portal.start() // same path as Keep App Open
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(portal.persistenceState.layout.root,["b","a"])
        XCTAssertNotNil(portal.persistenceState.error)
        fault.disable(); portal.retrySave(); await portal.drainSaves()
        XCTAssertNil(portal.persistenceState.error); XCTAssertEqual(portal.persistenceState.durable,1)
        let restored = await writer.load(); XCTAssertEqual(restored.layout.root,["b","a"])
        try await portal.stop()
    }
}
private final class DelayedArtwork: @unchecked Sendable {
    private let gate: DispatchSemaphore
    private let lock = NSLock()
    private var started = 0, active = 0, maximum = 0
    init(gate: DispatchSemaphore) { self.gate = gate }
    var count: Int { lock.lock(); defer { lock.unlock() }; return started }
    var maximumActive: Int { lock.lock(); defer { lock.unlock() }; return maximum }
    func run(_ pixels: Int) -> CGImage? {
        lock.lock(); started += 1; active += 1; maximum = max(maximum,active); lock.unlock()
        _ = gate.wait(timeout: .now()+3)
        defer { lock.lock(); active -= 1; lock.unlock() }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        return CGContext(data: nil,width: pixels,height: pixels,bitsPerComponent: 8,bytesPerRow: pixels*4,space: space,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    }
}
private final class RuntimeSaveFault: @unchecked Sendable {
    private let lock = NSLock(); private var enabled = true
    func disable() { lock.lock(); enabled = false; lock.unlock() }
    func fail(_ stage: ShelfSnapshotWriter.Stage) throws {
        lock.lock(); defer { lock.unlock() }
        if enabled && stage == .replacement { throw NSError(domain: NSPOSIXErrorDomain,code: Int(ENOSPC)) }
    }
}
