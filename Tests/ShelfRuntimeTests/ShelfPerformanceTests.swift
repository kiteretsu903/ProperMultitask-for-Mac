import XCTest
import AppKit
@testable import MacTaskbar

final class ShelfPerformanceTests: XCTestCase {
    func testStatusFloodEventuallyPersistsLatestSnapshotAndRecreatesDeletedFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("status.json"), writer = StatusSnapshotWriter()
        for revision in 0..<1000 { writer.submit(["revision":revision,"values":Array(0..<100)],to: url) }
        writer.flush()
        let result = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String:Any]
        XCTAssertEqual(result?["revision"] as? Int,999)
        try FileManager.default.removeItem(at: url)
        writer.submit(["revision":999,"values":Array(0..<100)],to: url); writer.flush()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
    @MainActor func testLargeCatalogueUsesOnlyVisiblePageButtonsWithCorrectTargets() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame: NSRect(x: 0,y: 0,width: 1000,height: 720))
        let items = (0..<3000).map { ShelfTileContent(id: "a\($0)",name: "A",detail: "",folder: false,available: true) }
        canvas.project(items,scope: nil,title: "",searching: false,selection: nil)
        for target in [0,30,canvas.pages-1] {
            canvas.targetPage = target; canvas.updatePages()
            let buttons = canvas.subviews.compactMap { $0 as? ShelfPageDot }
            XCTAssertEqual(buttons.count,15)
            XCTAssertTrue(buttons.map(\.tag).contains(target))
            XCTAssertTrue(buttons.allSatisfy { (0..<canvas.pages).contains($0.tag) })
            var selected: Int?; canvas.navigate = { selected = $0 }
            let button = buttons.first { $0.tag == target }!
            _ = button.performClick(nil)
            XCTAssertEqual(selected,target)
        }
    }
    @MainActor func testDiskPruningKeepsInstalledAndUnknownFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ShelfIconStore(directory: directory)
        let image = try XCTUnwrap(CGContext(data: nil,width: 4,height: 4,bitsPerComponent: 8,bytesPerRow: 16,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let keep = ArtworkQueue.Key(id: "installed",revision: "1",pixels: 4)
        let remove = ArtworkQueue.Key(id: "uninstalled",revision: "1",pixels: 4)
        store.save(image,key: keep); store.save(image,key: remove)
        let unknown = directory.appendingPathComponent("unrecognized.json")
        try Data("unrecognized".utf8).write(to: unknown)
        store.prune(retaining: ["installed"])
        XCTAssertNotNil(store.load(keep,current: true))
        XCTAssertNil(store.load(remove,current: false))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unknown.path))
    }
    @MainActor func testSmallDiagnosticSamplesDoNotClaimTailPercentiles() {
        let metrics = ShelfMetrics(enabled: true)
        metrics.record("callback",since: ProcessInfo.processInfo.systemUptime)
        let row = metrics.snapshot["callback"] as? [String:Any]
        XCTAssertNil(row?["p95Milliseconds"])
        XCTAssertEqual(row?["retained"] as? Int,1)
    }
}
