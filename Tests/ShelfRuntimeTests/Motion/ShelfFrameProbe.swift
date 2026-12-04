import AppKit
import ScreenCaptureKit
import CoreImage
import CoreMedia

/// Own-window, bounded WindowServer frame evidence shared by renderer probes.
final class ShelfFrameProbe: NSObject, SCStreamOutput, @unchecked Sendable {
    struct Sample: Codable {
        let pts: Double
        let received: Double
        let displayTicks: UInt64?
        let centroid: Double?
        let pixels: Int
    }
    private let scanTop: Int
    // Cadence-only consumers need timestamps, not a per-frame pixel scan/CI image.
    private let capturePixels: Bool
    init(scanTop:Int = 100,capturePixels:Bool = true) { self.scanTop = scanTop;self.capturePixels = capturePixels }
    private let lock = NSLock()
    private var samples: [Sample] = []
    private var receivedBuffers = 0
    private var frameStatuses: [Int:Int] = [:]
    func diagnostics() -> [String:Any] {
        lock.lock(); defer { lock.unlock() }
        return ["receivedBuffers":receivedBuffers,"frameStatuses":Dictionary(uniqueKeysWithValues:frameStatuses.map { (String($0.key),$0.value) }),"completeSamples":samples.count]
    }
    private var images: [(Double,CGImage)] = []
    private let context = CIContext(options:[.cacheIntermediates:false])
    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        let status = (CMSampleBufferGetSampleAttachmentsArray(buffer,createIfNecessary:false) as? [[SCStreamFrameInfo:Any]])?.first?[.status] as? Int ?? -1
        lock.lock(); receivedBuffers += 1; frameStatuses[status,default:0] += 1; lock.unlock()
        guard type == .screen, let image = CMSampleBufferGetImageBuffer(buffer),
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer,createIfNecessary:false) as? [[SCStreamFrameInfo:Any]],
              let status = attachments.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
        let received = CACurrentMediaTime()
        var sum = 0.0, count = 0
        if capturePixels {
            CVPixelBufferLockBaseAddress(image,.readOnly)
            let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
            let stride = CVPixelBufferGetBytesPerRow(image)
            if let data = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to:UInt8.self) {
                for y in Swift.stride(from:scanTop,to:height,by:3) {
                    for x in Swift.stride(from:0,to:width,by:3) {
                        let index = y*stride+x*4
                        // A bounded tolerance allows color-managed SDR conversion;
                        // the authored solid marker dominates these hue samples.
                        if data[index] > 220 && data[index+1] < 110 && data[index+2] > 210 {
                            sum += Double(x); count += 1
                        }
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(image,.readOnly)
        }
        let displayTicks = attachments.first?[.displayTime] as? UInt64
        let sample = Sample(pts:CMSampleBufferGetPresentationTimeStamp(buffer).seconds,received:received,displayTicks:displayTicks,
                            centroid:count > 20 ? sum/Double(count) : nil,pixels:count)
        let rendered = capturePixels ? context.createCGImage(CIImage(cvPixelBuffer:image),from:CGRect(x:0,y:0,width:CVPixelBufferGetWidth(image),height:CVPixelBufferGetHeight(image))) : nil
        lock.lock()
        samples.append(sample)
        if images.count < 80, let rendered, let displayTicks {
            images.append((CMClockMakeHostTimeFromSystemUnits(displayTicks).seconds,rendered))
        }
        lock.unlock()
    }
    func result() -> ([Sample],[(Double,CGImage)]) {
        lock.lock(); defer { lock.unlock() }; return (samples,images)
    }
}
