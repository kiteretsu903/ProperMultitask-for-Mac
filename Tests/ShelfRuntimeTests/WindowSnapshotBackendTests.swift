import XCTest
import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit
@testable import MacTaskbar
@testable import TaskbarCore

final class WindowSnapshotBackendTests: XCTestCase {
    private final class OwnershipFixtureView: NSView {
        var drawCount = 0
        override var isOpaque: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            drawCount += 1
            NSColor.systemBlue.setFill()
            NSBezierPath.fill(bounds)
        }
    }

    @MainActor func testSkyLightOwnershipAcceptsKernelIdentityAndRejectsRetiredOrMissingWindows() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let frame = NSRect(x:screen.visibleFrame.minX+40,y:screen.visibleFrame.minY+40,width:240,height:160)
        let window = NSWindow(contentRect:frame,styleMask:.titled,backing:.buffered,defer:false)
        window.title = "Capture ownership fixture"
        window.isOpaque = true; window.backgroundColor = .systemBlue; window.sharingType = .readOnly
        let content = OwnershipFixtureView(frame:NSRect(origin:.zero,size:frame.size))
        window.contentView = content
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        window.display(); CATransaction.flush()
        XCTAssertGreaterThan(content.drawCount,0,"The native ownership fixture must draw actual opaque content")
        let pid = getpid(), launched = try XCTUnwrap(ProcessLaunch.kernelTime(pid))
        let windowID = UInt32(window.windowNumber)
        let app = try XCTUnwrap(NSRunningApplication(processIdentifier:pid))
        let identity = WindowIdentity(pid:pid,launched:launched,windowID:windowID)
        XCTAssertTrue(ProcessLaunch.matches(identity,app:app),
                      "Fixture process mismatch: pid=\(pid), terminated=\(app.isTerminated), kernel=\(launched), launchServices=\(String(describing:app.launchDate))")
        func windowRows() -> [[String:Any]]? {
            CGWindowListCopyWindowInfo(.optionIncludingWindow,windowID) as? [[String:Any]]
        }
        func containsOwnedWindow(_ rows: [[String:Any]]?) -> Bool {
            rows?.contains { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID &&
                ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid } == true
        }
        // AppKit can report visible before the newly ordered window appears in
        // WindowServer's list. Production captures already inventoried windows.
        let publicationDeadline = ProcessInfo.processInfo.systemUptime+2
        var rows = windowRows()
        while !containsOwnedWindow(rows), ProcessInfo.processInfo.systemUptime < publicationDeadline {
            try await Task.sleep(for:.milliseconds(10))
            rows = windowRows()
        }
        let ownerRows = rows?.map { "window=\(String(describing:$0[kCGWindowNumber as String])), owner=\(String(describing:$0[kCGWindowOwnerPID as String]))" }
        let ownRows = (CGWindowListCopyWindowInfo(.optionAll,kCGNullWindowID) as? [[String:Any]])?
            .filter { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid }
            .map { "window=\(String(describing:$0[kCGWindowNumber as String])), onScreen=\(String(describing:$0[kCGWindowIsOnscreen as String])), sharing=\(String(describing:$0[kCGWindowSharingState as String]))" }
        XCTAssertTrue(containsOwnedWindow(rows),
            "Fixture has not published its owned WindowServer row: id=\(windowID), visible=\(window.isVisible), draws=\(content.drawCount), policy=\(NSApp.activationPolicy().rawValue), occlusion=\(window.occlusionState.rawValue), sharing=\(window.sharingType.rawValue), level=\(window.level.rawValue), rows=\(String(describing:ownerRows)), allOwnRows=\(String(describing:ownRows))")
        let capture = WindowSnapshotProvider.shared
        XCTAssertTrue(capture.ownsWindow(.init(pid:pid,launched:launched,windowID:windowID)),
                      "Direct launches use kernel time even when Launch Services has no matching launch date")
        XCTAssertTrue(capture.ownsWindow(.init(pid:pid,launched:launched+0.001,windowID:windowID)),
                      "Capture must use the same timestamp tolerance as process validation")
        XCTAssertFalse(capture.ownsWindow(.init(pid:pid,launched:launched-60,windowID:windowID)),
                       "A valid window number must not admit a retired process generation")
        XCTAssertFalse(capture.ownsWindow(.init(pid:pid,launched:launched,windowID:UInt32.max)),
                       "A matching process must still own the requested window")
    }

    func sample(visible: Bool) throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault,32,24,kCVPixelFormatType_32BGRA,
                                          [kCVPixelBufferIOSurfacePropertiesKey:[:]] as CFDictionary,&buffer),kCVReturnSuccess)
        let pixels = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pixels,[])
        let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to:UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        for y in 0..<24 { for x in 0..<32 {
            let offset = y*stride+x*4
            bytes[offset] = visible ? 200 : 0; bytes[offset+1] = 0; bytes[offset+2] = 0; bytes[offset+3] = visible ? 255 : 0
        } }
        CVPixelBufferUnlockBaseAddress(pixels,[])
        var format: CMVideoFormatDescription?
        XCTAssertEqual(CMVideoFormatDescriptionCreateForImageBuffer(allocator:kCFAllocatorDefault,imageBuffer:pixels,formatDescriptionOut:&format),noErr)
        var timing = CMSampleTimingInfo(duration:.invalid,presentationTimeStamp:.zero,decodeTimeStamp:.invalid)
        var result: CMSampleBuffer?
        XCTAssertEqual(CMSampleBufferCreateReadyWithImageBuffer(allocator:kCFAllocatorDefault,imageBuffer:pixels,
                       formatDescription:try XCTUnwrap(format),sampleTiming:&timing,sampleBufferOut:&result),noErr)
        return try XCTUnwrap(result)
    }
    func testOneShotBufferWithoutStreamAttachmentsRetainsValidPixels() throws {
        let buffer = try sample(visible:true)
        XCTAssertNil(CMSampleBufferGetSampleAttachmentsArray(buffer,createIfNecessary:false))
        let image = try XCTUnwrap(WindowSnapshotCapture.imageFromSampleBuffer(buffer))
        XCTAssertEqual(image.width,32); XCTAssertEqual(image.height,24)
        XCTAssertTrue(PreviewImageValidation.hasVisiblePixels(image))
    }
    func testTransparentAndExplicitlyInvalidBuffersAreRejected() throws {
        XCTAssertNil(WindowSnapshotCapture.imageFromSampleBuffer(try sample(visible:false)))
        let invalid = try sample(visible:true); CMSampleBufferInvalidate(invalid)
        XCTAssertNil(WindowSnapshotCapture.imageFromSampleBuffer(invalid))
        let blank = try sample(visible:true)
        let attachments = try XCTUnwrap(CMSampleBufferGetSampleAttachmentsArray(blank,createIfNecessary:true) as? [NSMutableDictionary])
        attachments[0][SCStreamFrameInfo.status.rawValue] = SCFrameStatus.blank.rawValue
        XCTAssertNil(WindowSnapshotCapture.imageFromSampleBuffer(blank))
    }
    func testVersionAndNativeFullscreenRouting() {
        for version in [14,15] {
            XCTAssertEqual(WindowSnapshotBackend.select(majorVersion:version,nativeFullscreen:false),.skyLight)
            XCTAssertEqual(WindowSnapshotBackend.select(majorVersion:version,nativeFullscreen:true),.skyLight)
        }
        for version in [26,27] {
            XCTAssertEqual(WindowSnapshotBackend.select(majorVersion:version,nativeFullscreen:false),.screenshot)
            XCTAssertEqual(WindowSnapshotBackend.select(majorVersion:version,nativeFullscreen:true),.sampleBuffer)
        }
    }
}
