import AppKit
import CoreImage
import ScreenCaptureKit
import TaskbarCore

enum WindowSnapshotBackend: Equatable {
    case skyLight, screenshot, sampleBuffer
    static func select(majorVersion: Int, nativeFullscreen: Bool) -> Self {
        majorVersion < 26 ? .skyLight : nativeFullscreen ? .sampleBuffer : .screenshot
    }
}

/// Routing between legacy window capture and macOS 26+
/// one-shot screenshot API handles ordinary windows. Native fullscreen uses
/// the sample-buffer API because the new API fails on inactive fullscreen Spaces.
enum WindowSnapshotCapture {
    private static let imageContext = CIContext(options:[.cacheIntermediates:false])
    private static let imageQueue = DispatchQueue(label:"app.mactaskbar.snapshot-pixels",qos:.userInitiated)
    /// Screenshot callbacks do not promise a particular executor. Decode and
    /// inspect pixels on this worker before returning an image to the UI actor.
    static func processImage(_ operation: @escaping () -> CGImage?) async -> CGImage? {
        await withCheckedContinuation { continuation in
            imageQueue.async { continuation.resume(returning:operation()) }
        }
    }
    static func capture(window: SCWindow, configuration: SCStreamConfiguration,
                        backend: WindowSnapshotBackend) async -> CGImage? {
        let filter = SCContentFilter(desktopIndependentWindow:window)
        if backend == .screenshot, #available(macOS 26.0, *) {
            let config = SCScreenshotConfiguration()
            config.width = configuration.width; config.height = configuration.height
            config.showsCursor = false; config.ignoreShadows = true; config.dynamicRange = .sdr
            config.includeChildWindows = false
            let image: CGImage? = await withCheckedContinuation { continuation in
                SCScreenshotManager.captureScreenshot(contentFilter:filter,configuration:config) { output,error in
                    continuation.resume(returning:error == nil ? output?.sdrImage : nil)
                }
            }
            return await processImage {
                guard let image, PreviewImageValidation.hasUsableImage(image,requestedSize:CGSize(width:configuration.width,height:configuration.height)) else { return nil }
                return image
            }
        }
        guard backend == .sampleBuffer else { return nil }
        let sample: CMSampleBuffer? = await withCheckedContinuation { continuation in
            SCScreenshotManager.captureSampleBuffer(contentFilter:filter,configuration:configuration) { sample,error in
                continuation.resume(returning:error == nil ? sample : nil)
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

/// Optional symbols and a serial queue keep a missing SPI from breaking startup
/// and keep the synchronous WindowServer call off the UI thread.
final class WindowSnapshotProvider: @unchecked Sendable {
    static let shared = WindowSnapshotProvider()
    private typealias Connection = @convention(c) () -> UInt32
    private typealias Capture = @convention(c) (UInt32,UnsafeMutablePointer<CGWindowID>,UInt32,UInt32) -> Unmanaged<CFArray>?
    private let queue = DispatchQueue(label:"app.mactaskbar.private-snapshots",qos:.userInitiated)
    // PrivateWindowAPI lazily resolves symbols; keep this instance confined to
    // the capture queue rather than sharing lazy storage with inventory scans.
    private let spaceAPI = PrivateWindowAPI()
    private let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",RTLD_LAZY)
    private let connection: Connection?
    private let captureWindows: Capture?
    private init() {
        connection = handle.flatMap { dlsym($0,"CGSMainConnectionID") }.map { unsafeBitCast($0,to:Connection.self) }
        captureWindows = handle.flatMap { dlsym($0,"WindowSnapshotCaptureList") }.map { unsafeBitCast($0,to:Capture.self) }
    }
    func ownsWindow(_ id: WindowIdentity) -> Bool {
        guard let app = NSRunningApplication(processIdentifier:id.pid), ProcessLaunch.matches(id,app:app),
              let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow,id.windowID) as? [[String:Any]] else { return false }
        return rows.contains { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id.windowID &&
            ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == id.pid }
    }
    private func isClippedByTransition(_ image: CGImage, id: WindowIdentity) -> Bool {
        let rows=CGWindowListCopyWindowInfo(.optionIncludingWindow,id.windowID) as? [[String:Any]]
        let row=rows?.first { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id.windowID &&
            ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == id.pid }
        let size=(row?[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation:$0)?.size }
        // Query Spaces only for an anomalous aspect, not on every screenshot.
        guard TransitionImageGuard.hasAbnormalAspect(imageWidth:image.width,imageHeight:image.height,serverSize:size) else { return false }
        return TransitionImageGuard.rejects(imageWidth:image.width,imageHeight:image.height,serverSize:size,
            windowSpaces:spaceAPI.spaces(id.windowID),activeSpaces:Set(spaceAPI.activeSpaces().values))
    }
    func capture(_ id: WindowIdentity, quality: PreviewCaptureQuality) async -> CGImage? {
        let pid = id.pid, launched = id.launched, number = id.windowID
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                let id = WindowIdentity(pid:pid,launched:launched,windowID:number)
                guard CGPreflightScreenCaptureAccess(), ownsWindow(id), let connection, let captureWindows else {
                    continuation.resume(returning:nil); return
                }
                var windowID = id.windowID
                // Flags and ABI for window snapshot capture.
                // fullSize prevents Stage Manager from returning a scaled surface.
                let options: UInt32 = (1 << 11) | (1 << 8) | (1 << 19)
                let images = captureWindows(connection(),&windowID,1,options)?.takeRetainedValue() as? [CGImage]
                guard CGPreflightScreenCaptureAccess(), ownsWindow(id), let image = images?.first,
                      PreviewImageValidation.hasUsableImage(image), !isClippedByTransition(image,id:id) else {
                    continuation.resume(returning:nil); return
                }
                let pixels = quality.pixels(for:CGSize(width:image.width,height:image.height),scale:1)
                guard Int(pixels.width) < image.width || Int(pixels.height) < image.height else {
                    continuation.resume(returning:image); return
                }
                guard let context = CGContext(data:nil,width:Int(pixels.width),height:Int(pixels.height),bitsPerComponent:8,
                                              bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {
                    continuation.resume(returning:nil); return
                }
                context.interpolationQuality = .high
                context.draw(image,in:CGRect(origin:.zero,size:pixels))
                let resized = context.makeImage()
                continuation.resume(returning:resized)
            }
        }
    }
}

/// A clipped inactive-Space surface can contain plenty of opaque pixels. Compare
/// aspect before quality resampling; missing Space evidence never proves clipping.
enum TransitionImageGuard {
    static func hasAbnormalAspect(imageWidth: Int, imageHeight: Int, serverSize: CGSize?) -> Bool {
        guard imageWidth > 0, imageHeight > 0, let size=serverSize,
              size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return false }
        let imageAspect=Double(imageWidth)/Double(imageHeight), serverAspect=Double(size.width/size.height)
        return abs(imageAspect-serverAspect)/serverAspect > 0.02
    }
    static func rejects(imageWidth: Int, imageHeight: Int, serverSize: CGSize?,
                        windowSpaces: [UInt64]?, activeSpaces: Set<UInt64>) -> Bool {
        guard hasAbnormalAspect(imageWidth:imageWidth,imageHeight:imageHeight,serverSize:serverSize),
              let spaces=windowSpaces, !spaces.isEmpty, !activeSpaces.isEmpty else { return false }
        return Set(spaces).isDisjoint(with:activeSpaces)
    }
}
