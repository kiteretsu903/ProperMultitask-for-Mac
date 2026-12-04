import AppKit
import XCTest
import ScreenCaptureKit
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
    func testCapturedPixelsRejectTransparentSparseAndDegenerateSurfaces() throws {
        let cases: [(String,CGImage,CGSize?,Bool)] = [
            ("transparent",try image(),nil,false),
            ("minimized one-pixel",try image(width:1,height:1),nil,false),
            ("opaque black",try image(color:.black),nil,true),
            ("opaque white",try image(color:.white),nil,true),
            ("sparse strip",try image(color:.white,rect:CGRect(x:0,y:0,width:2,height:193)),nil,false),
            ("nearly invisible",try image(color:NSColor.white.withAlphaComponent(0.04)),nil,false),
            ("below five percent",try image(width:16,height:16,color:.white,rect:CGRect(x:0,y:0,width:12,height:1)),nil,false),
            ("above five percent",try image(width:16,height:16,color:.white,rect:CGRect(x:0,y:0,width:13,height:1)),nil,true),
            ("degenerate height",try image(width:1858,height:2,color:.white),nil,false),
            ("degenerate width",try image(width:2,height:1858,color:.white),nil,false),
            ("below minimum width",try image(width:9,height:100,color:.white),nil,false),
            ("below minimum height",try image(width:100,height:9,color:.white),nil,false),
            ("minimum usable",try image(width:10,height:10,color:.black),nil,true),
            ("explicit thin target",try image(width:320,height:2,color:.white),CGSize(width:320,height:2),true),
            ("unexpected thin target",try image(width:320,height:2,color:.white),CGSize(width:320,height:10),false)
        ]
        for (name,pixels,target,expected) in cases {
            XCTAssertEqual(PreviewImageValidation.hasUsableImage(pixels,requestedSize:target),expected,name)
        }
        XCTAssertNil(PreviewImageValidation.previewImage(try image(),size:CGSize(width:940,height:878)))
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
        XCTAssertNil(preview.cards.first?.thumbnail)
        XCTAssertEqual(preview.cards.first.map { $0.thumbnail != nil },false)
        XCTAssertEqual(preview.cards.first?.placeholder,"Preview unavailable")
    }
    func testNativeOpaqueWindowsAcrossDisplaysSizesAndCaptureBackends() async throws {
        guard ProcessInfo.processInfo.environment["TASKBAR_STAGE_MANAGER_NATIVE"] != nil else { throw XCTSkip("Opt-in native screenshot compatibility") }
        guard CGPreflightScreenCaptureAccess() else { throw XCTSkip("Screen Recording required") }
        _ = NSApplication.shared
        let window = NSWindow(contentRect:CGRect(x:200,y:200,width:240,height:180),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false; window.title = "Preview validation compatibility fixture"
        window.level = .screenSaver
        defer { window.close() }
        for screen in NSScreen.screens {
            for size in [CGSize(width:80,height:60),CGSize(width:1000,height:80),CGSize(width:240,height:760)] {
                for color in [NSColor.black,.white] {
                    window.setContentSize(size); window.backgroundColor = color
                    window.setFrameOrigin(CGPoint(x:screen.visibleFrame.midX-window.frame.width/2,y:screen.visibleFrame.midY-window.frame.height/2))
                    window.orderFrontRegardless(); window.displayIfNeeded()
                    try await Task.sleep(for:.milliseconds(120))
                    let id = WindowIdentity(pid:getpid(),launched:try XCTUnwrap(ProcessLaunch.kernelTime(getpid())),windowID:UInt32(window.windowNumber))
                    let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:false)
                    let sc = try XCTUnwrap(content.windows.first { $0.windowID == id.windowID })
                    var backends = [WindowSnapshotBackend.sampleBuffer]
                    if #available(macOS 26.0, *) { backends.append(.screenshot) }
                    for backend in backends {
                        let config = SCStreamConfiguration()
                        let pixels = PreviewCaptureQuality.thumbnail.pixels(for:window.frame.size,scale:screen.backingScaleFactor)
                        config.width = Int(pixels.width); config.height = Int(pixels.height)
                        config.pixelFormat = kCVPixelFormatType_32BGRA; config.showsCursor = false
                        let captured = await WindowSnapshotCapture.capture(window:sc,configuration:config,backend:backend)
                        XCTAssertNotNil(captured,"\(screen.localizedName) \(size) \(backend) opaque \(color)")
                    }
                    let privateCapture = await WindowSnapshotProvider.shared.capture(id,quality:.thumbnail)
                    XCTAssertNotNil(privateCapture,"Private opaque capture \(screen.localizedName) \(size)")
                }
            }
        }
    }

}
