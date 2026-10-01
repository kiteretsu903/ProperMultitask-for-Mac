import AppKit

/// The workspace rendition includes both its opaque icon body and its soft
/// shadow. Calibrate once to the same 128px rendition used by the artwork queue.
@MainActor enum ShelfIconGeometry {
    static let rendition = 128
    private struct Calibration { let body: CGRect; let shadow: CGImage? }
    private static let calibration: Calibration = {
        let fallback = Calibration(body:CGRect(x:12.5,y:12.5,width:103,height:103),shadow:nil)
        let url = URL(fileURLWithPath:"/System/Applications/Photos.app")
        guard FileManager.default.fileExists(atPath:url.path),
              let image = ArtworkQueue.prepare(url,pixels:rendition),
              let context = CGContext(data:nil,width:rendition,height:rendition,bitsPerComponent:8,bytesPerRow:rendition*4,
                  space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return fallback }
        context.draw(image,in:CGRect(x:0,y:0,width:rendition,height:rendition))
        let pixels = data.bindMemory(to:UInt8.self,capacity:rendition*rendition*4)
        var minX = rendition, minY = rendition, maxX = -1, maxY = -1
        for y in 0..<rendition { for x in 0..<rendition {
            let i = (y*rendition+x)*4
            if pixels[i+3] >= 240 {
                minX = min(minX,x); minY = min(minY,y); maxX = max(maxX,x); maxY = max(maxY,y)
            }
        } }
        guard maxX >= minX, maxY >= minY else { return fallback }
        let body = CGRect(x:minX,y:minY,width:maxX-minX+1,height:maxY-minY+1)
        guard body.width >= 96, body.width <= 112, body.width == body.height else { return fallback }
        for i in stride(from:0,to:rendition*rendition*4,by:4) {
            // Workspace shadows are neutral black and translucent. Discard all
            // opaque/color artwork; the resulting image never tints the glass.
            let alpha = pixels[i+3]
            let shadow = alpha > 0 && alpha < 128 && pixels[i] == 0 && pixels[i+1] == 0 && pixels[i+2] == 0
            pixels[i] = 0; pixels[i+1] = 0; pixels[i+2] = 0; pixels[i+3] = shadow ? alpha : 0
        }
        return Calibration(body:body,shadow:context.makeImage())
    }()
    static var bodyFraction: CGFloat { calibration.body.width/CGFloat(rendition) }
    static var insetFraction: CGFloat { (1-bodyFraction)/2 }
    static var outsetFraction: CGFloat { insetFraction/bodyFraction }
    static var shadowImage: CGImage? { calibration.shadow }
    // Neutral folder fill makes a source-identical shadow feel heavier. Native
    // Glass also supplies its own optical shadow, so compensate its total weight.
    static func shadowOpacity(liquidGlass: Bool, large: Bool = false) -> Float {
        (liquidGlass ? 0.4 : 0.8)*(large ? 0.9 : 1)
    }
    static func body(in canvas: CGRect) -> CGRect {
        canvas.insetBy(dx:canvas.width*insetFraction,dy:canvas.height*insetFraction)
    }
    static func configureShadow(_ layer: CALayer, body: CGRect, cornerReference: CGFloat) {
        layer.contents = shadowImage
        // Stretch only the straight edges for larger folders; preserve the
        // same corner softness and downward shadow offset as the source icon.
        layer.contentsCenter = CGRect(x:63.5/128,y:63.5/128,width:1/128,height:1/128)
        layer.contentsScale = CGFloat(rendition)*bodyFraction/max(1,cornerReference)
        layer.frame = body.insetBy(dx:-cornerReference*outsetFraction,dy:-cornerReference*outsetFraction)
        layer.contentsGravity = .resize; layer.contentsFormat = .RGBA8Uint
        if #available(macOS 26.0, *) { layer.preferredDynamicRange = .standard }
    }
}
