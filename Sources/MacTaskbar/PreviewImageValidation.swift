import AppKit

enum PreviewImageValidation {
    /// A successful screenshot call can still return a completely transparent
    /// image for a minimized window. Check alpha, not color or visual complexity.
    static func hasVisiblePixels(_ image: CGImage) -> Bool {
        guard image.width > 0, image.height > 0 else { return false }
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return true
        default: break
        }
        // Scan exact pixels in bounded strips rather than allocating a second
        // full-size image or sampling away a small piece of legitimate content.
        let height = min(64,image.height), stride = (image.width*4+63)/64*64
        var alpha = [UInt8](repeating:0,count:stride*height)
        return alpha.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data:bytes.baseAddress,width:image.width,height:height,
                                          bitsPerComponent:8,bytesPerRow:stride,space:CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return true // Preserve the image if this format cannot be inspected.
            }
            context.interpolationQuality = .none
            context.setBlendMode(.copy)
            for row in Swift.stride(from:0,to:image.height,by:height) {
                context.clear(CGRect(x:0,y:0,width:image.width,height:height))
                context.draw(image,in:CGRect(x:0,y:-row,width:image.width,height:image.height))
                for offset in Swift.stride(from:3,to:bytes.count,by:4) where bytes[offset] != 0 { return true }
            }
            return false
        }
    }
    static func previewImage(_ image: CGImage, size: CGSize) -> NSImage? {
        guard hasVisiblePixels(image) else { return nil }
        return NSImage(cgImage:image,size:size)
    }
}
