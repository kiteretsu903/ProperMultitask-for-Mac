import XCTest
@testable import TaskbarCore

final class ShelfTests: XCTestCase {
    func testTenTogglesIgnoreReverseCompletionDelivery() {
        var state = ShelfIntent(); state.start()
        var epochs: [UInt64] = []
        for _ in 0..<10 { state.toggle(display: 1); epochs.append(state.presentationEpoch) }
        XCTAssertFalse(state.wantsVisible); XCTAssertTrue(state.occupied)
        for epoch in epochs.reversed() { _ = state.presented(epoch: epoch) }
        XCTAssertFalse(state.occupied); XCTAssertNil(state.display)
        state.toggle(display: 1); let opening = state.presentationEpoch
        state.toggle(display: 1); let closing = state.presentationEpoch
        state.toggle(display: 1)
        XCTAssertFalse(state.presented(epoch: closing)); XCTAssertFalse(state.presented(epoch: opening))
        XCTAssertTrue(state.wantsVisible); XCTAssertTrue(state.occupied)
    }
    func testTransferWhileClosingClaimsNewDisplayAndInvalidatesLaunch() {
        var state = ShelfIntent(); state.start(); state.toggle(display: 10)
        let launch = state.beginLaunch()!; XCTAssertNil(state.beginLaunch())
        state.toggle(display: 10); let close = state.presentationEpoch
        state.toggle(display: 20)
        XCTAssertFalse(state.presented(epoch: close)); XCTAssertTrue(state.wantsVisible)
        XCTAssertEqual(state.display,20); XCTAssertFalse(state.finishLaunch(launch))
        let current = state.beginLaunch()!; XCTAssertTrue(state.finishLaunch(current)); XCTAssertFalse(state.finishLaunch(current))
    }
    func testNavigationReverseNewGestureAndStaleMomentum() {
        var state = ShelfIntent(); state.start(); state.toggle(display: 1)
        state.navigate(to: 2,pages: 4,visual: 0); let old = state.navigationEpoch
        state.navigate(to: 0,pages: 4,visual: 0.7); XCTAssertEqual(state.offset,0.7)
        let gesture = state.beginGesture(visual: 0.5)
        state.updateGesture(gesture,offset: 0.9,pages: 4)
        state.updateGesture(gesture,offset: 0.1,pages: 4)
        state.endGesture(gesture,velocity: -0.2,cancelled: false,pages: 4)
        XCTAssertEqual(state.target,0)
        state.settle(epoch: old); XCTAssertEqual(state.offset,0.1)
        state.updateGesture(gesture,offset: 3,pages: 4); XCTAssertEqual(state.offset,0.1)
        state.settle(epoch: state.navigationEpoch); XCTAssertEqual(state.page,0)
    }
    func testCancelledGestureAlwaysReturnsToStartAndEdgesClamp() {
        var state = ShelfIntent(); state.page = 2; state.target = 2; state.offset = 2
        let gesture = state.beginGesture(visual: 2)
        state.updateGesture(gesture,offset: 3.8,pages: 5)
        state.endGesture(gesture,velocity: 10,cancelled: true,pages: 5)
        XCTAssertEqual(state.target,2)
        state.navigate(to: 999,pages: 5,visual: 3); XCTAssertEqual(state.target,4)
        state.navigate(to: -999,pages: 5,visual: 3); XCTAssertEqual(state.target,0)
    }
    func testSearchBookmarkAndFolderReturnPreserveFocus() {
        var state = ShelfIntent(); state.start(); state.toggle(display: 1)
        state.page = 3; state.focus = "folder:one"; state.openFolder("folder:one")
        state.page = 2; state.focus = "app-z"; state.search("全角")
        XCTAssertEqual(state.page,0); state.search("another"); state.search("")
        XCTAssertEqual(state.folder,"folder:one"); XCTAssertEqual(state.page,2); XCTAssertEqual(state.focus,"app-z")
        state.back(); XCTAssertEqual(state.page,3); XCTAssertEqual(state.focus,"folder:one")
    }
    func testStopAndExplicitDismissInvalidatePointerAndEpochs() {
        var state = ShelfIntent(); state.start(); state.toggle(display: 1)
        let generation = state.generation; let epoch = state.presentationEpoch
        state.drag = UUID(); state.armed = "app"; state.dismiss(immediate: true)
        XCTAssertNil(state.drag); XCTAssertNil(state.armed); XCTAssertFalse(state.occupied)
        XCTAssertFalse(state.presented(epoch: epoch))
        state.beginStop(); state.toggle(display: 2); XCTAssertFalse(state.wantsVisible)
        state.finishStop(); state.start(); XCTAssertGreaterThan(state.generation,generation)
    }
    func testOpaqueVersionOneRoundTripMissingAndOrphanReferences() throws {
        let original = #"{"version":1,"root":["opaque:id","folder:A","missing"],"folders":{"folder:A":{"name":"工具","apps":["child"]},"folder:orphan":{"name":"Empty","apps":[]}}}"#
        let value = try JSONDecoder().decode(ShelfArrangement.self,from: Data(original.utf8))
        try value.validate()
        let encoded = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(ShelfArrangement.self,from: encoded),value)
        let derived = value.browsing(appending: ["child","new","opaque:id"])
        XCTAssertEqual(derived.root,["opaque:id","folder:A","missing","new"])
        XCTAssertEqual(value.root,["opaque:id","folder:A","missing"])
    }
    func testInvalidMembershipAndVersionsAreRejectedWithoutMutation() throws {
        var duplicate = ShelfArrangement(root: ["a","folder:f"],folders: ["folder:f":.init(name: "F",apps: ["a"])])
        XCTAssertThrowsError(try duplicate.validate())
        let original = duplicate
        XCTAssertThrowsError(try duplicate.apply(.rename("folder:f","Changed"))); XCTAssertEqual(duplicate,original)
        XCTAssertThrowsError(try ShelfArrangement(root: ["folder:missing"]).validate())
        var future = ShelfArrangement(); future.version = 2; XCTAssertThrowsError(try future.validate())
    }
    func testOneChildAndLoadedEmptyFoldersArePreservedUntilExplicitChange() throws {
        var state = ShelfArrangement(root: ["a","folder:f","folder:empty"],folders: ["folder:f":.init(name: "F",apps: ["b"]),"folder:empty":.init(name: "E",apps: [])])
        try state.validate()
        XCTAssertFalse(try state.apply(.move("b",folder: "folder:f",index: 1)))
        XCTAssertNotNil(state.folders["folder:f"])
        try state.apply(.move("b",folder: nil,index: 0))
        XCTAssertEqual(state.root,["b","a","folder:empty"])
        XCTAssertNil(state.folders["folder:f"]); XCTAssertNotNil(state.folders["folder:empty"])
    }
    func testMixedOrganizationMaintainsEveryApplicationAndRollback() throws {
        var state = ShelfArrangement(root: (0..<265).map { "a\($0)" })
        let expected = Set(state.root)
        for i in 0..<500 {
            let rootApps = state.root.filter { state.folders[$0] == nil }
            if i%3 == 0, rootApps.count > 1 {
                let before = state
                var preview = state
                try preview.apply(.combine(rootApps[0],rootApps[1],folderID: "folder:\(i)",name: "工具"))
                XCTAssertEqual(state,before) // cancelled preview does not touch canonical data
                state = preview
            } else if let folder = state.root.first(where: { state.folders[$0] != nil }), let child = state.folders[folder]?.apps.first {
                try state.apply(.move(child,folder: nil,index: state.root.count))
            } else if let first = state.root.first { try state.apply(.move(first,folder: nil,index: state.root.count)) }
            try state.validate()
            let active = state.root.flatMap { state.folders[$0]?.apps ?? [$0] }
            XCTAssertEqual(Set(active),expected); XCTAssertEqual(active.count,265)
        }
    }
    func testSearchUnicodeWidthAccentAndRanks() {
        let keys = ["Ｃａｆé", "日本語", "中文", "한국어"].map(ShelfSearch.normalize)
        XCTAssertEqual(ShelfSearch.rank(query: "cafe",keys: keys),0)
        XCTAssertEqual(ShelfSearch.rank(query: "日",keys: keys),1)
        XCTAssertEqual(ShelfSearch.rank(query: "국",keys: keys),2)
        XCTAssertNil(ShelfSearch.rank(query: "unmatched",keys: keys))
    }
}

final class ShelfSnapshotTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("shelf-writer-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url,withIntermediateDirectories: true); return url
    }
    func testReadDoesNotWriteAndFirstSaveKeepsExactBackupBytes() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("launcher-layout.json")
        let original = Data(#"{ "version":1, "root":["missing","folder:one"], "folders":{"folder:one":{"name":"Tools","apps":["a"]}} }"#.utf8)
        try original.write(to: url)
        let writer = ShelfSnapshotWriter(url: url); let loaded = await writer.load()
        XCTAssertNil(loaded.error); XCTAssertEqual(try Data(contentsOf: url),original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count,1)
        var next = loaded.layout; try next.apply(.rename("folder:one","仕事"))
        let seq = try await writer.save(next,sequence: 1); XCTAssertEqual(seq,1)
        let files = try FileManager.default.contentsOfDirectory(at: directory,includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix("launcher-layout.original-") })
        XCTAssertEqual(try Data(contentsOf: backup),original)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("launcher-layout.last-good.json")),original)
        let restarted = await ShelfSnapshotWriter(url: url).load(); XCTAssertEqual(restarted.layout,next)
    }
    func testFailuresPreserveCanonicalAndRetryNewestAcceptedSnapshot() async throws {
        for stage in [ShelfSnapshotWriter.Stage.backup,.temporary,.replacement] {
            let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent("launcher-layout.json")
            let initial = ShelfArrangement(root: ["a","b"]), bytes = try JSONEncoder().encode(initial)
            try bytes.write(to: url)
            let fault = ShelfFault(stage)
            let writer = ShelfSnapshotWriter(url: url,fail: { try fault.check($0) })
            var next = initial; try next.apply(.move("a",folder: nil,index: 2))
            do { _ = try await writer.save(next,sequence: 1); XCTFail("Expected storage failure") } catch {}
            XCTAssertEqual(try Data(contentsOf: url),bytes)
            let durable = await writer.durableSequence; XCTAssertEqual(durable,0)
            fault.disable(); let result = try await writer.retry(); XCTAssertEqual(result,1)
            let loaded = await writer.load(); XCTAssertEqual(loaded.layout,next)
        }
    }
    func testCorruptOrFutureFileNeverOverwritten() async throws {
        for raw in ["not JSON", #"{"version":9,"root":[],"folders":{}}"#] {
            let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent("launcher-layout.json"), bytes = Data(raw.utf8)
            try bytes.write(to: url)
            let writer = ShelfSnapshotWriter(url: url); let loaded = await writer.load(); XCTAssertNotNil(loaded.error)
            do { _ = try await writer.save(.init(root: ["new"]),sequence: 1); XCTFail("Must preserve original") } catch {}
            XCTAssertEqual(try Data(contentsOf: url),bytes)
        }
    }
    func testAcceptedDropCanDrainAfterImmediateStop() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let writer = ShelfSnapshotWriter(url: directory.appendingPathComponent("launcher-layout.json"))
        var state = ShelfIntent(); state.start(); state.toggle(display: 1); state.drag = UUID()
        var layout = ShelfArrangement(root: ["a","b"])
        try layout.apply(.combine("a","b",folderID: "folder:stable",name: "Folder"))
        let save = Task { try await writer.save(layout,sequence: 1) }
        state.beginStop(); XCTAssertFalse(state.occupied); XCTAssertNil(state.drag)
        let sequence = try await save.value; XCTAssertEqual(sequence,1)
        state.finishStop(); let loaded = await writer.load(); XCTAssertEqual(loaded.layout,layout)
    }
}
private final class ShelfFault: @unchecked Sendable {
    let stage: ShelfSnapshotWriter.Stage
    private let lock = NSLock()
    private var enabled = true
    init(_ stage: ShelfSnapshotWriter.Stage) { self.stage = stage }
    func disable() { lock.lock(); enabled = false; lock.unlock() }
    func check(_ stage: ShelfSnapshotWriter.Stage) throws {
        lock.lock(); defer { lock.unlock() }
        if enabled && stage == self.stage { throw NSError(domain: NSPOSIXErrorDomain,code: Int(ENOSPC)) }
    }
}
