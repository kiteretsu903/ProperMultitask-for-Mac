import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

@MainActor final class StageManagerPreviewTests: XCTestCase {
    let identity=WindowIdentity(pid:42,launched:1,windowID:10)
    func tracked() -> TrackedWindow {
        .init(identity:identity,appName:"Fixture",bundleID:"fixture",title:"Window",frame:CGRect(x:0,y:0,width:800,height:600),spaces:[1],minimized:false,appHidden:false,focused:false)
    }
    func image() throws -> NSImage {
        let c=try XCTUnwrap(CGContext(data:nil,width:256,height:256,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(CGColor(gray:0,alpha:1)); c.fill(CGRect(x:0,y:0,width:256,height:256))
        return NSImage(cgImage:try XCTUnwrap(c.makeImage()),size:CGSize(width:800,height:600))
    }
    func testStageManagerGatingSkipsGeometryChecksWhenDisabledAndProtectsVerifiedWhenEnabled() async throws {
        for fullSize in [false,true] {
            for scenario in ["disabled","compressed","missing-before","missing-after","verified"] {
                let good = try image()
                var enabled = scenario != "disabled", reads = 0, captures = 0
                let service = SnapshotService(captureImage:{ _,_ in captures += 1; return good },permission:{ true },
                    serverSize:{ _ in
                        reads += 1
                        if scenario == "missing-before" || (scenario == "missing-after" && reads == 2) { return nil }
                        if scenario == "compressed" { return CGSize(width:240,height:180) }
                        return CGSize(width:800,height:600)
                    },stageManagerEnabled:{ enabled })
                service.stageManagerProtection = true
                service.updateWindowStates([tracked()])
                let result = await service.capture(identity,fresh:true,fullSize:fullSize)

                if scenario == "disabled" {
                    XCTAssertEqual(reads,0,"Stage Manager disabled must execute zero readServerSize checks")
                    XCTAssertTrue(result === good)
                    XCTAssertEqual(service.protectedPreviewCount,0)
                    XCTAssertEqual(service.placeholder(identity),"Preview unavailable")
                    // Unverified captures taken while Stage Manager was off are not inherited on enable.
                    enabled = true; service.beginPreviewSession()
                    XCTAssertEqual(service.cacheEntryCount,0)
                    XCTAssertEqual(service.protectedPreviewCount,0)
                } else if scenario == "verified" {
                    XCTAssertEqual(reads,2)
                    XCTAssertTrue(result === good)
                    XCTAssertTrue(service.cached(identity,fullSize:fullSize) === good)
                    XCTAssertEqual(service.protectedPreviewCount, fullSize ? 0 : 1)
                    XCTAssertEqual(captures,1)
                    XCTAssertEqual(service.placeholder(identity),"Preview unavailable")
                } else {
                    XCTAssertNil(result,scenario)
                    XCTAssertEqual(service.cacheEntryCount,0,scenario)
                    XCTAssertEqual(service.protectedPreviewCount,0,scenario)
                    XCTAssertEqual(service.placeholder(identity),"Bring this window to the front once",scenario)
                }
            }
        }
    }
    func testProtectedMemorySurvivesZeroBudgetExpiryClearAndCriticalPressureAndBounds() async throws {
        let good=try image(); var candidate: NSImage?=good
        var currentNow = Date()
        let service=SnapshotService(captureImage:{ _,_ in candidate },permission:{true},serverSize:{ _ in CGSize(width:800,height:600) },stageManagerEnabled:{true},now:{ currentNow })
        service.stageManagerProtection=true; service.updateWindowStates([tracked()]); service.maximumCacheBytes=0; service.cacheLifespan=0
        XCTAssertEqual(service.maximumProtectedBytes, 20 * 1024 * 1024)
        _=await service.capture(identity,fresh:true)
        XCTAssertEqual(service.cacheEntryCount,0); XCTAssertEqual(service.protectedPreviewCount,1)
        XCTAssertGreaterThan(service.protectedPreviewBytes,0)
        let reused=await service.capture(identity,fresh:true)
        XCTAssertTrue(try XCTUnwrap(reused) === good,"Protected cache reuses the original image without encoding or decoding")
        candidate=nil
        for clear in [false,true] {
            if clear { service.clearCachedImages() }
            service.releaseUnusedImages()
            let captured=await service.capture(identity,fresh:true)
            let fallback=try XCTUnwrap(captured)
            let cg=try XCTUnwrap(fallback.cgImage(forProposedRect:nil,context:nil,hints:nil))
            XCTAssertTrue(PreviewImageValidation.hasUsableImage(cg)); XCTAssertEqual(cg.width,256)
            XCTAssertEqual(fallback.size,good.size); XCTAssertEqual(service.cachedBytes,0)
        }
        let noFallback=await service.capture(identity,fresh:true,allowStale:false); XCTAssertNil(noFallback)
        let nilCapture=await service.capture(identity,fresh:true); XCTAssertNotNil(nilCapture)

        // 50% cap enforcement & critical pressure eviction keeping displayedThumbnails only
        let id2 = WindowIdentity(pid:43,launched:1,windowID:11)
        let id3 = WindowIdentity(pid:44,launched:1,windowID:12)
        func trackedFor(_ id: WindowIdentity) -> TrackedWindow {
            .init(identity:id,appName:"Fixture",bundleID:"fixture",title:"W",frame:CGRect(x:0,y:0,width:800,height:600),spaces:[1],minimized:false,appHidden:false,focused:false)
        }
        service.updateWindowStates([tracked(), trackedFor(id2), trackedFor(id3)])
        service.maximumCacheBytes = 512 * 1024 // 50% protected cap = 256 KiB = exactly 1x 256x256 RGBA image
        XCTAssertEqual(service.maximumProtectedBytes, 256 * 1024)
        candidate = try image()
        service.displayedThumbnails = [identity]
        _ = await service.capture(id2, fresh: true)
        XCTAssertLessThanOrEqual(service.protectedPreviewBytes, 256 * 1024)
        XCTAssertNotNil(service.cached(id2))
        service.maximumCacheBytes = 4 * 1024 * 1024
        service.cacheLifespan = 10
        _ = await service.capture(identity, fresh: true)
        _ = await service.capture(id3, fresh: true)
        XCTAssertEqual(service.protectedPreviewCount, 2)
        XCTAssertGreaterThan(service.cacheEntryCount, 0)
        currentNow = currentNow.addingTimeInterval(12)
        service.purgeExpiredCache()
        XCTAssertEqual(service.cacheEntryCount, 0)
        XCTAssertEqual(service.protectedPreviewCount, 2)
        service.handleMemoryPressure(.critical)
        XCTAssertEqual(service.protectedPreviewCount, 1)

        service.retain([]); XCTAssertEqual(service.protectedPreviewCount,0)
        let retired=await service.capture(identity,fresh:true); XCTAssertNil(retired)
    }
}
