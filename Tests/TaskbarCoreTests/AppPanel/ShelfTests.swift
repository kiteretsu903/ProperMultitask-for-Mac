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
    func testSearchBookmarkAndFolderReturnPreserveFocus() {
        var state = ShelfIntent(); state.start(); state.toggle(display: 1)
        state.page = 3; state.focus = "folder:one"; state.openFolder("folder:one")
        state.page = 2; state.focus = "app-z"; state.search("全角")
        XCTAssertEqual(state.page,0); state.search("another")
        state.dismiss(immediate: false); state.toggle(display: 1,preservingContent: true)
        XCTAssertEqual(state.query,"another")
        state.search("")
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
        let original = #"{"version":1,"root":["opaque:id","folder:A","missing"],"folders":{"folder:A":{"name":"工具","apps":["child"],"size":1},"folder:orphan":{"name":"Empty","apps":[],"size":1}},"placementContext":{"columns":8,"rows":5,"folderSizes":{"folder:A":1}}}"#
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
        var state = ShelfArrangement(root: (0..<12).map { "a\($0)" })
        let expected = Set(state.root)
        let edits: [ShelfArrangement.Change] = [
            .combine("a0","a1",folderID: "folder:one",name: "One"),
            .move("a0",folder: nil,index: 11),
            .combine("a2","a3",folderID: "folder:two",name: "Two"),
            .move("a4",folder: "folder:two",index: 1),
            .move("a1",folder: "folder:two",index: 0),
            .dissolve("folder:two"),
            .move("a0",folder: nil,index: 0)
        ]
        for edit in edits {
            try state.apply(edit); try state.validate()
            let active = state.root.flatMap { state.folders[$0]?.apps ?? [$0] }
            XCTAssertEqual(Set(active),expected); XCTAssertEqual(active.count,12)
        }
        let accepted = state
        XCTAssertThrowsError(try state.apply(.move("missing",folder: nil,index: 0)))
        XCTAssertEqual(state,accepted)
    }
    func testSearchUnicodeWidthAccentAndRanks() {
        let keys = ["Ｃａｆé", "日本語", "中文", "한국어"].map(ShelfSearch.normalize)
        let cases: [(String,Int?)] = [("CAFÉ",0),("日",1),("국",2),("unmatched",nil),("",0)]
        for (query,expected) in cases {
            XCTAssertEqual(ShelfSearch.rank(query: query,keys: keys),expected)
            XCTAssertEqual(ShelfSearch.rank(normalizedQuery: ShelfSearch.normalize(query),keys: keys),expected)
        }
    }
    func testEveryOpeningStartsAtRootPageZeroIncludingInterruptedCloseAndOtherDisplay() {
        let scenarios: [(Bool?,UInt32)] = [(false,1),(true,1),(false,2),(true,2),(nil,2)]
        for (finishClose,display) in scenarios {
            var state = ShelfIntent(); state.start(); state.toggle(display: 1)
            state.page = 3; state.rootPage = 3; state.rootFocus = "old"
            state.openFolder("folder:test"); state.search("old query")
            if let finishClose { state.dismiss(immediate: finishClose) }
            state.toggle(display: display)
            XCTAssertTrue(state.wantsVisible)
            XCTAssertEqual(state.page,0); XCTAssertEqual(state.target,0); XCTAssertEqual(state.offset,0)
            XCTAssertEqual(state.rootPage,0); XCTAssertNil(state.focus); XCTAssertNil(state.rootFocus)
            XCTAssertNil(state.folder); XCTAssertTrue(state.query.isEmpty)
            state.search(""); XCTAssertNil(state.folder); XCTAssertEqual(state.page,0)
        }
    }

}

final class ShelfSnapshotTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("shelf-writer-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url,withIntermediateDirectories: true); return url
    }
    func testReadDoesNotWriteAndSaveUpdatesLastGoodWithoutLeakingOriginals() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("launcher-layout.json")
        let original = Data(#"{ "version":1, "root":["missing","folder:one"], "folders":{"folder:one":{"name":"Tools","apps":["a"],"size":1}}, "placementContext":{"columns":8,"rows":5,"folderSizes":{"folder:one":1}} }"#.utf8)
        try original.write(to: url)
        let writer = ShelfSnapshotWriter(url: url); let loaded = await writer.load()
        XCTAssertNil(loaded.error); XCTAssertEqual(try Data(contentsOf: url),original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count,1)
        var next = loaded.layout; try next.apply(.rename("folder:one","仕事"))
        let seq = try await writer.save(next,sequence: 1); XCTAssertEqual(seq,1)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("launcher-layout.last-good.json")),original)
        let second = ShelfSnapshotWriter(url: url); let secondLoaded = await second.load()
        XCTAssertEqual(secondLoaded.layout,next)
        var updated = secondLoaded.layout; try updated.apply(.rename("folder:one","Work"))
        _ = try await second.save(updated,sequence: 1)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertFalse(files.contains { $0.hasPrefix("launcher-layout.original-") })
        let reloaded = await ShelfSnapshotWriter(url: url).load()
        XCTAssertEqual(reloaded.layout,updated)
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
