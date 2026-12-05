import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

@MainActor final class StageManagerPreviewTests: XCTestCase {
    let identity=WindowIdentity(pid:42,launched:1,windowID:10)
    func tracked(_ id: WindowIdentity? = nil, focused: Bool = false) -> TrackedWindow {
        .init(identity:id ?? identity,appName:"Fixture",bundleID:"fixture",title:"Window",frame:CGRect(x:0,y:0,width:800,height:600),spaces:[1],minimized:false,fullScreen:false,appHidden:false,focused:focused)
    }
    func image(coverage: Double = 1, alpha: CGFloat = 1) throws -> NSImage {
        let c=try XCTUnwrap(CGContext(data:nil,width:256,height:256,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(CGColor(gray:0,alpha:alpha)); c.fill(CGRect(x:0,y:0,width:256*coverage,height:256))
        return NSImage(cgImage:try XCTUnwrap(c.makeImage()),size:CGSize(width:800,height:600))
    }
    func testActivationInheritsOnlyVerifiedNormalPixels() async throws {
        for fullSize in [false,true] {
            for verification in ["disabled","missing-before","missing-after","verified"] {
                let good = try image()
                var enabled = false, reads = 0, captures = 0
                let service = SnapshotService(captureImage:{ _ in captures += 1; return good },permission:{ true },
                    serverSize:{ _ in
                        reads += 1
                        if verification == "missing-before" || (verification == "missing-after" && reads == 2) { return nil }
                        return CGSize(width:800,height:600)
                    },stageManagerEnabled:{ enabled })
                service.stageManagerProtection = verification != "disabled"
                service.updateWindowStates([tracked()])
                let ordinary = await service.capture(identity,fresh:true,fullSize:fullSize)
                XCTAssertTrue(ordinary === good,"Ordinary display remains usable: \(verification)")
                if verification == "disabled" { XCTAssertEqual(reads,0) }
                enabled = true; service.stageManagerProtection = true; service.beginPreviewSession()
                if verification == "verified" {
                    XCTAssertTrue(service.cached(identity,fullSize:fullSize) === good)
                    XCTAssertEqual(service.protectedPreviewCount,1)
                    XCTAssertEqual(captures,1,"Verified pixels are inherited without refocusing or recapture")
                } else {
                    XCTAssertEqual(service.cacheEntryCount,0,verification)
                    XCTAssertEqual(service.protectedPreviewCount,0,verification)
                }
            }
        }
    }
    func testProtectedMemorySurvivesZeroBudgetExpiryClearAndPressure() async throws {
        let good=try image(); var candidate: NSImage?=good
        let service=SnapshotService(captureImage:{ _ in candidate },permission:{true},serverSize:{ _ in CGSize(width:800,height:600) },stageManagerEnabled:{true})
        service.stageManagerProtection=true; service.updateWindowStates([tracked()]); service.maximumCacheBytes=0; service.cacheLifespan=0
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
        candidate=nil
        let nilCapture=await service.capture(identity,fresh:true); XCTAssertNotNil(nilCapture)
        service.retain([]); XCTAssertEqual(service.protectedPreviewCount,0)
        let retired=await service.capture(identity,fresh:true); XCTAssertNil(retired)
    }
}
