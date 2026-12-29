import AppKit
import CoreImage
import ScreenCaptureKit
import TaskbarCore

enum WindowSnapshotBackend: Equatable {
    case screenshot, sampleBuffer
    static func select(majorVersion: Int, nativeFullscreen: Bool) -> Self {
        majorVersion >= 26 && !nativeFullscreen ? .screenshot : .sampleBuffer
    }
}

/// Capture backend routing: macOS 26+ uses the one-shot screenshot API for
/// ordinary windows, while macOS 14/15 and inactive native fullscreen Spaces
/// use the ScreenCaptureKit sample-buffer API.
enum WindowSnapshotCapture {
    private static let imageContext = CIContext(options:[.cacheIntermediates:false])
    private static let imageQueue = DispatchQueue(label:"app.propermultitask.snapshot-pixels",qos:.userInitiated)
    /// Screenshot callbacks do not promise a particular executor. Decode and
    /// inspect pixels on this worker before returning an image to the UI actor.
    static func processImage(_ operation: @escaping () -> CGImage?) async -> CGImage? {
        await withCheckedContinuation { continuation in
            imageQueue.async { continuation.resume(returning:operation()) }
        }
    }
    static func capture(window: SCWindow, configuration: SCStreamConfiguration,
                        backend: WindowSnapshotBackend) async throws -> CGImage? {
        let filter = SCContentFilter(desktopIndependentWindow:window)
        if backend == .screenshot, #available(macOS 26.0, *) {
            let config = SCScreenshotConfiguration()
            config.width = configuration.width; config.height = configuration.height
            config.showsCursor = false; config.ignoreShadows = true; config.dynamicRange = .sdr
            config.includeChildWindows = false
            let image: CGImage? = try await withCheckedThrowingContinuation { continuation in
                SCScreenshotManager.captureScreenshot(contentFilter:filter,configuration:config) { output,error in
                    if let error { continuation.resume(throwing:error) }
                    else { continuation.resume(returning:output?.sdrImage) }
                }
            }
            return await processImage {
                guard let image, PreviewImageValidation.hasUsableImage(image,requestedSize:CGSize(width:configuration.width,height:configuration.height)) else { return nil }
                return image
            }
        }
        guard backend == .sampleBuffer else { return nil }
        let sample: CMSampleBuffer? = try await withCheckedThrowingContinuation { continuation in
            SCScreenshotManager.captureSampleBuffer(contentFilter:filter,configuration:configuration) { sample,error in
                if let error { continuation.resume(throwing:error) }
                else { continuation.resume(returning:sample) }
            }
        }
        return await processImage { sample.flatMap { imageFromSampleBuffer($0,requestedSize:CGSize(width:configuration.width,height:configuration.height)) } }
    }
    static func imageFromSampleBuffer(_ sample: CMSampleBuffer, requestedSize: CGSize? = nil) -> CGImage? {
        guard CMSampleBufferIsValid(sample), CMSampleBufferDataIsReady(sample),
              let pixels = CMSampleBufferGetImageBuffer(sample),
              CVPixelBufferGetWidth(pixels) > 0, CVPixelBufferGetHeight(pixels) > 0 else { return nil }
        // One-shot screenshot buffers can omit SCStream's frame attachments.
        // If the OS supplies a status, honor it; otherwise inspect the actual image.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample,createIfNecessary:false) as? [[SCStreamFrameInfo:Any]],
           let raw = attachments.first?[.status] as? Int,
           raw != SCFrameStatus.complete.rawValue && raw != SCFrameStatus.started.rawValue { return nil }
        let image = CIImage(cvPixelBuffer:pixels)
        guard let cg = imageContext.createCGImage(image,from:image.extent), PreviewImageValidation.hasUsableImage(cg,requestedSize:requestedSize) else { return nil }
        return cg
    }
}
