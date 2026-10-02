import XCTest
import CoreMedia
import CoreVideo
import ScreenCaptureKit
@testable import MacTaskbar

final class WindowSnapshotBackendTests: XCTestCase {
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
