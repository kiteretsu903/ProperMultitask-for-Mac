import AppKit

enum PreviewImageValidation {
    /// Reject degenerate surfaces and large transparent canvases containing only
    /// a small corner of the window. Inspect fresh captures before caching.
    static func hasUsableImage(_ image: CGImage, requestedSize: CGSize? = nil) -> Bool {
        let minimumWidth = min(10, requestedSize?.width ?? 10)
        let minimumHeight = min(10, requestedSize?.height ?? 10)
        guard image.width > 0, image.height > 0,
              CGFloat(image.width) >= minimumWidth, CGFloat(image.height) >= minimumHeight else { return false }
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return true
        default: break
        }
        let side = 16, stride = side * 4
        var pixels = [UInt8](repeating:0,count:side * stride)
        return pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data:bytes.baseAddress,width:side,height:side,
                                          bitsPerComponent:8,bytesPerRow:stride,space:CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
                return true
            }
            context.interpolationQuality = .none
            context.setBlendMode(.copy)
            context.draw(image,in:CGRect(x:0,y:0,width:side,height:side))
            let visible = Swift.stride(from:3,to:bytes.count,by:4).filter { bytes[$0] > 16 }.count
            return Double(visible) / Double(side * side) >= 0.05
        }
    }
    static func previewImage(_ image: CGImage, size: CGSize) -> NSImage? {
        guard hasUsableImage(image) else { return nil }
        return NSImage(cgImage:image,size:size)
    }
}
