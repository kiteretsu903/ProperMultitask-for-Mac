import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

@MainActor final class PreviewImageValidationTests: XCTestCase {
    func image(width: Int = 137, height: Int = 193, color: NSColor? = nil, rect: CGRect? = nil) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,
                                              space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        if let color {
            context.setFillColor(color.cgColor)
            context.fill(rect ?? CGRect(x:0,y:0,width:width,height:height))
        }
        return try XCTUnwrap(context.makeImage())
    }
    func testTransparentImagesAreRejectedIncludingOnePixelMinimizedSurface() throws {
        for cg in [try image(),try image(width:1,height:1)] {
            XCTAssertFalse(PreviewImageValidation.hasVisiblePixels(cg))
            XCTAssertNil(PreviewImageValidation.previewImage(cg,size:CGSize(width:940,height:878)))
        }
    }
    func testSolidAndSparseContentIsAcceptedAcrossStripBoundaries() throws {
        for color in [NSColor.black,.white,.gray] {
            XCTAssertTrue(PreviewImageValidation.hasVisiblePixels(try image(color:color)))
        }
        for y in [0,63,64,128,192] {
            let cg = try image(color:NSColor.white.withAlphaComponent(0.01),rect:CGRect(x:136,y:y,width:1,height:1))
            XCTAssertTrue(PreviewImageValidation.hasVisiblePixels(cg),"Do not reject sparse or translucent content at row \(y)")
        }
    }
    func testTransparentCaptureDoesNotReplaceValidFallbackAndOffReturnsFailure() async throws {
        let valid = try image(color:.blue), blank = try image()
        var next = valid
        let cache = SnapshotService(captureImage:{ _ in PreviewImageValidation.previewImage(next,size:CGSize(width:137,height:193)) },permission:{ true })
        let id = WindowIdentity(pid:42,launched:1,windowID:1)
        let first = await cache.capture(id)
        XCTAssertNotNil(first)
        next = blank
        let fallback = await cache.capture(id,fresh:true)
        XCTAssertTrue(fallback === first,"A transparent system image must not replace a valid cached screenshot")
        cache.maximumCacheBytes = 0
        let uncached = await cache.capture(id,fresh:true)
        XCTAssertNil(uncached); XCTAssertEqual(cache.cachedBytes,0)
    }
    func testMinimizedTransparentCaptureShowsUnavailableInsteadOfEmptyCard() async throws {
        let cg = try image(width:1,height:1)
        let cache = SnapshotService(captureImage:{ _ in PreviewImageValidation.previewImage(cg,size:CGSize(width:940,height:878)) },permission:{ true })
        cache.maximumCacheBytes = 0
        let readiness = PreviewReadinessTests(), preview = PreviewController()
        var item = readiness.window(1); item.minimized = true
        defer { preview.hide(animated:false) }
        try readiness.show(preview,[item],cache); await readiness.settle()
        XCTAssertNotNil(preview.panel)
        XCTAssertNil(preview.cards.first?.image.image)
        XCTAssertEqual(preview.cards.first?.badge.isHidden,false)
        XCTAssertEqual(preview.cards.first?.badge.stringValue,"Preview unavailable")
    }
}
