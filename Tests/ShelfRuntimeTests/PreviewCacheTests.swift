import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

@MainActor final class PreviewCacheTests: XCTestCase {
    func id(_ n: UInt32) -> WindowIdentity { .init(pid:42,launched:1,windowID:n) }
    let size = CGSize(width:100,height:100)
    func testDirectCacheReadsRefreshLRUAndThumbnailReserveSurvivesFullSizeChurn() async {
        var date = Date(timeIntervalSince1970:100)
        let cache = SnapshotService(captureImage:{ _ in NSImage(size:CGSize(width:100,height:100)) },permission:{ true },now:{ date })
        cache.maximumCacheBytes = 80_000
        _ = await cache.capture(id(1),quality:.native,fullSize:true,size:size)
        date += 1; _ = await cache.capture(id(2),quality:.native,fullSize:true,size:size)
        date += 1; XCTAssertNotNil(cache.cached(id(1),quality:.native,fullSize:true,size:size))
        date += 1; _ = await cache.capture(id(3),quality:.native,fullSize:true,size:size)
        XCTAssertNotNil(cache.cached(id(1),quality:.native,fullSize:true,size:size))
        XCTAssertNil(cache.cached(id(2),quality:.native,fullSize:true,size:size))
        cache.clearCachedImages(); cache.maximumCacheBytes = 400_000
        _ = await cache.capture(id(1))
        for n in 2...16 { date += 1; _ = await cache.capture(id(UInt32(n)),quality:.native,fullSize:true,size:size) }
        XCTAssertNotNil(cache.cached(id(1)),"Full-size churn must not displace the thumbnail reserve")
        XCTAssertEqual(cache.thumbnailCacheBytes,40_000)
        XCTAssertEqual(cache.fullSizeCacheBytes,360_000)
        XCTAssertLessThanOrEqual(cache.cachedBytes,cache.maximumCacheBytes)
    }
    func testThumbnailChurnPreservesFullSizeShareAndBothPoolsBorrowUnusedBudget() async {
        var date = Date(timeIntervalSince1970:100)
        let cache = SnapshotService(captureImage:{ id in NSImage(size:id.windowID == 1 ? CGSize(width:320,height:250) : CGSize(width:100,height:100)) },permission:{ true },now:{ date })
        cache.maximumCacheBytes = 400_000
        _ = await cache.capture(id(1),quality:.native,fullSize:true,size:size)
        for n in 2...20 { date += 1; _ = await cache.capture(id(UInt32(n))) }
        XCTAssertNotNil(cache.cached(id(1),quality:.native,fullSize:true,size:size))
        XCTAssertEqual(cache.fullSizeCacheBytes,320_000); XCTAssertEqual(cache.thumbnailCacheBytes,80_000)
        cache.clearCachedImages()
        for n in 2...11 { date += 1; _ = await cache.capture(id(UInt32(n))) }
        XCTAssertEqual(cache.thumbnailCacheBytes,400_000,"Thumbnails borrow unused full-size capacity")
        cache.clearCachedImages()
        for n in 2...11 { date += 1; _ = await cache.capture(id(UInt32(n)),quality:.native,fullSize:true,size:size) }
        XCTAssertEqual(cache.fullSizeCacheBytes,400_000,"Full-size captures borrow unused thumbnail capacity")
    }
    func testSupersededFullVariantsAreRemovedAfterDisplayedImageRetiresEvenWithEqualTimestamps() async {
        let cache = SnapshotService(captureImage:{ _ in NSImage(size:CGSize(width:100,height:100)) },permission:{ true },now:{ Date(timeIntervalSince1970:1) })
        let release = cache.protectFullSize(id(1),quality:.native,size:size)
        _ = await cache.capture(id(1),quality:.native,fullSize:true,size:size)
        let next = CGSize(width:200,height:100)
        _ = await cache.capture(id(1),quality:.retina,fullSize:true,size:next)
        XCTAssertEqual(cache.cacheEntryCount,2,"Keep the old displayed variant until it fades away")
        release(); release()
        XCTAssertEqual(cache.cacheEntryCount,1)
        XCTAssertNil(cache.cached(id(1),quality:.native,fullSize:true,size:size))
        XCTAssertNotNil(cache.cached(id(1),quality:.retina,fullSize:true,size:next))
        cache.retain([]); XCTAssertEqual(cache.cachedBytes,0)
    }
    func testDisplayProtectionHardLimitAndMemoryPressureReclamation() async {
        var date = Date(timeIntervalSince1970:100)
        let cache = SnapshotService(captureImage:{ _ in NSImage(size:CGSize(width:100,height:100)) },permission:{ true },now:{ date })
        cache.maximumCacheBytes = 80_000
        let release = cache.protectFullSize(id(1),quality:.native,size:size)
        _ = await cache.capture(id(1),quality:.native,fullSize:true,size:size)
        date += 1; _ = await cache.capture(id(2),quality:.native,fullSize:true,size:size)
        date += 1; _ = await cache.capture(id(3),quality:.native,fullSize:true,size:size)
        XCTAssertNotNil(cache.cached(id(1),quality:.native,fullSize:true,size:size))
        XCTAssertNil(cache.cached(id(2),quality:.native,fullSize:true,size:size))
        cache.releaseUnusedImages(); XCTAssertEqual(cache.cachedBytes,40_000)
        release(); XCTAssertEqual(cache.cachedBytes,0,"Release the protected image after pressure and panel close")
        let secondRelease = cache.protectFullSize(id(1),quality:.native,size:size)
        _ = await cache.capture(id(1),quality:.native,fullSize:true,size:size)
        cache.maximumCacheBytes = 20_000
        XCTAssertLessThanOrEqual(cache.cachedBytes,20_000,"A budget reduction must remain bounded even with protected keys")
        secondRelease()
    }
    func testClearRetiresSubmittedCapturesAndQualityChangeReclaimsOldThumbnails() async {
        let source = FullSizePreviewTests.Captures()
        let cache = SnapshotService(captureQualityImage:source.capture,permission:{ true })
        let pending = Task { await cache.capture(id(1),quality:.native,fullSize:true,size:size) }
        for _ in 0..<80 { await Task.yield() }
        XCTAssertEqual(source.qualities,[.native])
        cache.clearCachedImages()
        let result = await pending.value; XCTAssertNil(result)
        source.finish(.native,NSImage(size:size))
        for _ in 0..<80 { await Task.yield() }
        XCTAssertEqual(cache.cachedBytes,0,"Late submitted captures must not undo Clear")
        let images = SnapshotService(captureImage:{ _ in NSImage(size:CGSize(width:100,height:100)) },permission:{ true })
        _ = await images.capture(id(1)); _ = await images.capture(id(1),quality:.native,fullSize:true,size:size)
        images.smallQuality = .low
        XCTAssertEqual(images.thumbnailCacheBytes,0); XCTAssertEqual(images.fullSizeCacheBytes,40_000)
        _ = await images.capture(id(1)); XCTAssertEqual(images.cacheEntryCount,2)
    }
    func testBudgetDefaultsBindingsPersistenceAndInvalidStoredValue() {
        let suite = "app.mactaskbar.preview-cache-test."+UUID().uuidString
        let settings = Settings(suite:suite), model = SettingsPanelModel(settings:settings)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        XCTAssertEqual(settings.previewCacheBudget,.balanced)
        XCTAssertEqual(SnapshotService().maximumCacheBytes,256*1024*1024)
        for budget in PreviewCacheBudget.allCases {
            model.binding(\Settings.previewCacheBudget).wrappedValue = budget
            XCTAssertEqual(Settings(suite:suite).previewCacheBudget,budget)
        }
        settings.defaults.set(1024,forKey:"previewCacheBudget")
        XCTAssertEqual(settings.previewCacheBudget,.balanced)
    }
}
