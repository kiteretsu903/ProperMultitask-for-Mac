import AppKit

/// Fit the opaque icon face, excluding the system artwork’s soft outer shadow.
/// Keep genuinely translucent artwork intact; cache once per immutable icon.
@MainActor enum EdgeIconArtwork {
    private static let cache: NSCache<NSImage,NSImage> = {
        let result = NSCache<NSImage,NSImage>(); result.countLimit = 256; return result
    }()
    static func image(_ source: NSImage?) -> NSImage? {
        guard let source else { return nil }
        if let cached = cache.object(forKey: source) { return cached }
        let size = 128
        guard let context = CGContext(data: nil,width: size,height: size,bitsPerComponent: 8,bytesPerRow: size*4,
            space: CGColorSpaceCreateDeviceRGB(),bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return source }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context,flipped: false)
        source.draw(in: NSRect(x: 0,y: 0,width: size,height: size),from: .zero,operation: .copy,fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        var peakAlpha: UInt8 = 0
        for offset in stride(from: 3,to: size*size*4,by: 4) { peakAlpha = max(peakAlpha,bytes[offset]) }
        // An opaque app tile has a solid face; antialiasing and its low-alpha
        // drop shadow must not reserve padding in the edge-to-edge layout.
        let cutoff: UInt8 = peakAlpha >= 250 ? 240 : 1
        var left = size, right = -1, top = size, bottom = -1
        for y in 0..<size { for x in 0..<size where bytes[(y*size+x)*4+3] >= cutoff {
            left = min(left,x); right = max(right,x); top = min(top,y); bottom = max(bottom,y)
        } }
        guard right >= left, bottom >= top, let bitmap = context.makeImage(),
              let crop = bitmap.cropping(to: CGRect(x: left,y: top,width: right-left+1,height: bottom-top+1)) else {
            cache.setObject(source,forKey: source); return source
        }
        let image = NSImage(cgImage: crop,size: NSSize(width: crop.width,height: crop.height))
        image.isTemplate = source.isTemplate
        cache.setObject(image,forKey: source); return image
    }
}
