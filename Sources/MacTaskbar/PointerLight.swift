import AppKit

enum PointerLight {
    enum RimStyle: Hashable {
        case crisp(lineWidth: CGFloat, alpha: CGFloat)
        case softBevel(depth: CGFloat, peakAlpha: CGFloat)

        static let darkSoftBevel = RimStyle.softBevel(depth: 4.0, peakAlpha: 0.20)
    }

    struct BakedEdges {
        let image: CGImage
        let origin: CGPoint
        let size: CGSize
    }

    private struct CanonicalPath: Hashable {
        let types: [Int32]
        let coords: [Int]
    }

    private struct StampKey: Hashable {
        let style: RimStyle
        let scaleHundredths: Int
        let pixelWidth: Int
        let pixelHeight: Int
        let path: CanonicalPath
    }

    @MainActor private static var stampCache: [StampKey: CGImage] = [:]
    @MainActor private static var stampCacheOrder: [StampKey] = []

    static func enabled(_ style: TaskbarStyle) -> Bool {
        style.pointerLight && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    private static func canonicalizePath(_ path: CGPath, scale: CGFloat) -> CanonicalPath {
        var types: [Int32] = []
        var coords: [Int] = []
        let quant = scale * 64
        path.applyWithBlock { elementPtr in
            let element = elementPtr.pointee
            types.append(element.type.rawValue)
            let count: Int
            switch element.type {
            case .moveToPoint, .addLineToPoint: count = 1
            case .addQuadCurveToPoint: count = 2
            case .addCurveToPoint: count = 3
            case .closeSubpath: count = 0
            @unknown default: count = 0
            }
            for i in 0..<count {
                let point = element.points[i]
                coords.append(Int((point.x * quant).rounded()))
                coords.append(Int((point.y * quant).rounded()))
            }
        }
        return CanonicalPath(types: types, coords: coords)
    }

    @MainActor private static func innerRimStamp(
        for outline: CGPath,
        scale: CGFloat,
        style: RimStyle,
        passes: [(lineWidth: CGFloat, alpha: CGFloat)],
        space: CGColorSpace
    ) -> (image: CGImage, origin: CGPoint, size: CGSize)? {
        let rawBox = outline.boundingBoxOfPath
        guard !rawBox.isNull, !rawBox.isEmpty else { return nil }
        let originX = floor(rawBox.minX * scale) / scale
        let originY = floor(rawBox.minY * scale) / scale
        let maxX = ceil(rawBox.maxX * scale) / scale
        let maxY = ceil(rawBox.maxY * scale) / scale
        let pixelW = max(1, Int(((maxX - originX) * scale).rounded()))
        let pixelH = max(1, Int(((maxY - originY) * scale).rounded()))
        var shift = CGAffineTransform(translationX: -originX, y: -originY)
        guard let normalized = outline.copy(using: &shift) else { return nil }
        let key = StampKey(
            style: style,
            scaleHundredths: Int((scale * 100).rounded()),
            pixelWidth: pixelW,
            pixelHeight: pixelH,
            path: canonicalizePath(normalized, scale: scale)
        )
        if let existing = stampCache[key] {
            return (existing, CGPoint(x: originX, y: originY), CGSize(width: CGFloat(pixelW) / scale, height: CGFloat(pixelH) / scale))
        }
        guard let stampContext = CGContext(
            data: nil, width: pixelW, height: pixelH, bitsPerComponent: 8, bytesPerRow: pixelW * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        stampContext.setAllowsAntialiasing(true)
        stampContext.setShouldAntialias(true)
        stampContext.setLineJoin(.round)
        stampContext.translateBy(x: 0, y: CGFloat(pixelH))
        stampContext.scaleBy(x: scale, y: -scale)
        stampContext.addPath(normalized)
        stampContext.clip()
        for pass in passes {
            stampContext.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: pass.alpha))
            stampContext.setLineWidth(pass.lineWidth)
            stampContext.addPath(normalized)
            stampContext.strokePath()
        }
        guard let image = stampContext.makeImage() else { return nil }
        if stampCache.count >= 128, let evicted = stampCacheOrder.first {
            stampCacheOrder.removeFirst()
            stampCache.removeValue(forKey: evicted)
        }
        stampCache[key] = image
        stampCacheOrder.append(key)
        return (image, CGPoint(x: originX, y: originY), CGSize(width: CGFloat(pixelW) / scale, height: CGFloat(pixelH) / scale))
    }

    @MainActor static func bakeInnerRim(outlines: [CGPath], overlayOutlines: [CGPath] = [], scale: CGFloat, style: RimStyle) -> BakedEdges? {
        let passes: [(lineWidth: CGFloat, alpha: CGFloat)]
        switch style {
        case .crisp(let lineWidth, let alpha):
            guard lineWidth > 0, alpha > 0 else { return nil }
            passes = [(lineWidth * 2, min(1, alpha))]
        case .softBevel(let depth, let peakAlpha):
            guard depth > 0, peakAlpha > 0 else { return nil }
            let step: CGFloat = 0.5
            let count = max(1, Int((depth / step).rounded(.up)))
            var built: [(lineWidth: CGFloat, alpha: CGFloat)] = []
            built.reserveCapacity(count)
            var accumulated: CGFloat = 0
            for i in 0..<count {
                let reach = CGFloat(count - i) * step
                let t = max(0, min(1, (depth + step - reach) / depth))
                let target = min(1, peakAlpha * t * t)
                let incremental = (target - accumulated) / max(0.0001, 1 - accumulated)
                built.append((lineWidth: reach * 2, alpha: incremental))
                accumulated = target
            }
            passes = built
        }
        guard !outlines.isEmpty || !overlayOutlines.isEmpty, scale > 0, !passes.isEmpty else { return nil }
        var union = CGRect.null
        for outline in outlines where !outline.isEmpty {
            union = union.union(outline.boundingBoxOfPath)
        }
        for outline in overlayOutlines where !outline.isEmpty {
            union = union.union(outline.boundingBoxOfPath)
        }
        guard !union.isNull, !union.isEmpty else { return nil }
        let box = union.integral
        let pixelWidth = Int((box.width * scale).rounded(.up))
        let pixelHeight = Int((box.height * scale).rounded(.up))
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }

        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8, bytesPerRow: pixelWidth * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setLineJoin(.round)
        context.translateBy(x: 0, y: CGFloat(pixelHeight))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -box.minX, y: -box.minY)

        func drawInnerPasses(_ path: CGPath) {
            if let stamp = innerRimStamp(for: path, scale: scale, style: style, passes: passes, space: space) {
                context.saveGState()
                context.translateBy(x: stamp.origin.x, y: stamp.origin.y + stamp.size.height)
                context.scaleBy(x: 1, y: -1)
                context.draw(stamp.image, in: CGRect(origin: .zero, size: stamp.size))
                context.restoreGState()
            }
        }

        for outline in outlines where !outline.isEmpty {
            drawInnerPasses(outline)
        }
        if !overlayOutlines.isEmpty {
            context.saveGState()
            context.setBlendMode(.clear)
            for outline in overlayOutlines where !outline.isEmpty {
                context.addPath(outline)
                context.fillPath()
            }
            context.restoreGState()

            for outline in overlayOutlines where !outline.isEmpty {
                drawInnerPasses(outline)
            }
        }
        guard let image = context.makeImage() else { return nil }
        return BakedEdges(
            image: image,
            origin: box.origin,
            size: CGSize(width: CGFloat(pixelWidth) / scale, height: CGFloat(pixelHeight) / scale)
        )
    }
}

@MainActor final class PointerLightView: NSView {
    struct SurfaceTarget {
        let id: String
        let outline: CGPath
        let radius: CGFloat?
        let ambient: Bool

        init(id: String, outline: CGPath, radius: CGFloat? = nil, ambient: Bool = false) {
            self.id = id
            self.outline = outline
            self.radius = radius
            self.ambient = ambient
        }
    }
    enum EdgeContent {
        case stroke(CGPath)
        case bitmap(PointerLight.BakedEdges)
    }
    private final class SurfaceSlot {
        let container = CALayer()
        let mask = CAShapeLayer()
        let glow = CALayer()
        var targetID: String?
        var outline: CGPath?
        var radius: CGFloat?
        var ambient = false
        var generation = 0

        init() {
            container.opacity = 0
            container.isHidden = true
            container.mask = mask
            glow.contentsGravity = .resize
            glow.contentsFormat = .RGBA8Uint
            if #available(macOS 26.0, *) { glow.preferredDynamicRange = .standard }
            container.addSublayer(glow)
        }
    }

    private static let surfaceGlowDark = makeRadialImage(stops: [
        (0.0, CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.27)),
        (0.50, CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.12)),
        (1.0, CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.0)),
    ])
    private static let surfaceGlowLight = makeRadialImage(stops: [
        (0.0, CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.36)),
        (0.50, CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.16)),
        (1.0, CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.0)),
    ])
    private static let ambientGlowDark = makeAmbientRadialImage(peakAlpha: 0.08)
    private static let ambientGlowLight = makeAmbientRadialImage(peakAlpha: 0.16)
    private static let edgeMaskLight = makeRadialImage(stops: [
        (0.0, CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1.0)),
        (0.50, CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.48)),
        (1.0, CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.0)),
    ])
    private static let edgeMaskDark = makeRadialImage(stops: [
        (0.0, CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1.0)),
        (0.25, CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.62)),
        (0.55, CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.22)),
        (0.80, CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.05)),
        (1.0, CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.0)),
    ])

    private static func makeRadialImage(size: Int = 128, stops: [(CGFloat, CGColor)]) -> CGImage? {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let colors = stops.map(\.1) as CFArray
        let locations = stops.map(\.0)
        guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: locations) else { return nil }
        let center = CGPoint(x: CGFloat(size) / 2, y: CGFloat(size) / 2)
        context.drawRadialGradient(
            gradient, startCenter: center, startRadius: 0,
            endCenter: center, endRadius: CGFloat(size) / 2, options: []
        )
        return context.makeImage()
    }

    private static func makeAmbientRadialImage(size: Int = 256, peakAlpha: CGFloat) -> CGImage? {
        guard size > 0, peakAlpha > 0 else { return nil }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let raw = context.data else { return nil }
        let pixels = raw.bindMemory(to: UInt8.self, capacity: size * size * 4)
        let half = Double(size) * 0.5
        let peak = Double(peakAlpha)
        for py in 0..<size {
            let dy = (Double(py) + 0.5 - half) / half
            for px in 0..<size {
                let dx = (Double(px) + 0.5 - half) / half
                let r = hypot(dx, dy)
                let offset = (py * size + px) * 4
                if r >= 1.0 {
                    pixels[offset] = 0
                    pixels[offset + 1] = 0
                    pixels[offset + 2] = 0
                    pixels[offset + 3] = 0
                    continue
                }
                let falloff = pow(0.5 * (1.0 + cos(Double.pi * r)), 1.4)
                let alpha = peak * falloff
                let hash = (52.9829189 * ((0.06711056 * Double(px) + 0.00583715 * Double(py)).truncatingRemainder(dividingBy: 1.0))).truncatingRemainder(dividingBy: 1.0) - 0.5
                let v = UInt8(max(0, min(255, Int((alpha * 255.0 + hash).rounded()))))
                pixels[offset] = v
                pixels[offset + 1] = v
                pixels[offset + 2] = v
                pixels[offset + 3] = v
            }
        }
        return context.makeImage()
    }

    private let slots = [SurfaceSlot(), SurfaceSlot(), SurfaceSlot()]
    private var activeSlotIndex = 0
    private var slotGeneration = 0
    private let edgeContainer = CALayer()
    private let edgeStroke = CAShapeLayer()
    private let edgeImage = CALayer()
    private let edgeMask = CALayer()
    private var edgePath: CGPath?
    private var edgeBitmapImage: CGImage?
    private var edgeBox = CGRect.null
    private var edgeRadius: CGFloat = 0
    private var isDarkAppearance = false
    private var backingScale: CGFloat = 2
    private var lastEdgePointer = CGPoint.zero
    private var edgeStrokeVectorPath: CGPath?
    private var edgeStrokeBox = CGRect.null
    private var edgeStrokeBaked: (scale: CGFloat, edges: PointerLight.BakedEdges)?

    private(set) var target: String?
    private(set) var edgesVisible = false

    override var isFlipped: Bool { true }
    override var allowsVibrancy: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = false
        setAccessibilityElement(false)
        setAccessibilityHidden(true)

        if let backing = layer {
            backing.contentsFormat = .RGBA8Uint
            if #available(macOS 26.0, *) { backing.preferredDynamicRange = .standard }
            for slot in slots {
                backing.addSublayer(slot.container)
            }
            edgeContainer.opacity = 0
            edgeContainer.isHidden = true
            edgeStroke.anchorPoint = .zero
            edgeStroke.fillColor = nil
            edgeStroke.lineWidth = 1.0
            edgeStroke.strokeColor = NSColor(srgbRed: 0.28, green: 0.28, blue: 0.28, alpha: 0.34).cgColor
            edgeImage.anchorPoint = .zero
            edgeImage.contentsGravity = .resize
            edgeImage.contentsFormat = .RGBA8Uint
            if #available(macOS 26.0, *) { edgeImage.preferredDynamicRange = .standard }
            edgeImage.isHidden = true
            edgeMask.contents = Self.edgeMaskLight
            edgeMask.contentsGravity = .resize
            edgeMask.contentsFormat = .RGBA8Uint
            edgeContainer.mask = edgeMask
            edgeContainer.addSublayer(edgeStroke)
            edgeContainer.addSublayer(edgeImage)
            backing.addSublayer(edgeContainer)
        }
        applyAppearance()
        updateBackingScale()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBackingScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateBackingScale()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    func present(pointer: CGPoint, surface: SurfaceTarget?, edges: EdgeContent?, edgeRadius: CGFloat) {
        let clampedRadius = max(0, edgeRadius)
        let hasEdges: Bool
        switch edges {
        case .stroke(let path): hasEdges = !path.isEmpty
        case .bitmap: hasEdges = true
        case nil: hasEdges = false
        }
        if surface == nil && target == nil && !hasEdges && !edgesVisible { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if hasEdges, let edges {
            if clampedRadius != self.edgeRadius {
                self.edgeRadius = clampedRadius
                let maskRect = CGRect(x: 0, y: 0, width: clampedRadius * 2, height: clampedRadius * 2)
                if edgeContainer.bounds != maskRect { edgeContainer.bounds = maskRect }
                if edgeMask.frame != maskRect { edgeMask.frame = maskRect }
            }
            edgeContainer.position = pointer
            switch edges {
            case .stroke(let path):
                lastEdgePointer = pointer
                if edgeBitmapImage != nil {
                    edgeBitmapImage = nil
                }
                if !(path === edgePath || path == edgePath) {
                    edgePath = path
                    edgeStrokeVectorPath = nil
                    edgeStrokeBaked = nil
                }
                syncStrokeEdgeLayer()
            case .bitmap(let baked):
                if edgeImage.isHidden { edgeImage.isHidden = false }
                if !edgeStroke.isHidden { edgeStroke.isHidden = true }
                if edgePath != nil {
                    edgePath = nil
                    edgeStrokeVectorPath = nil
                    edgeStroke.path = nil
                    edgeStrokeBaked = nil
                    edgeStrokeBox = .null
                }
                if edgeBitmapImage !== baked.image {
                    edgeBitmapImage = baked.image
                    edgeBox = CGRect(origin: baked.origin, size: baked.size)
                    edgeImage.contents = baked.image
                    let imageBounds = CGRect(origin: .zero, size: baked.size)
                    if edgeImage.bounds != imageBounds { edgeImage.bounds = imageBounds }
                }
                edgeImage.position = CGPoint(
                    x: edgeBox.minX - (pointer.x - clampedRadius),
                    y: edgeBox.minY - (pointer.y - clampedRadius)
                )
            }
        }
        if let surface, surface.id == target {
            slotGeneration += 1
            slots[activeSlotIndex].generation = slotGeneration
            configureSurfaceSlot(slots[activeSlotIndex], target: surface, pointer: pointer)
        }
        CATransaction.commit()

        if surface?.id != target {
            if target != nil {
                fade(slots[activeSlotIndex].container, to: 0, duration: 0.30, animated: true)
            }
            if let surface {
                let reusedSameTarget: Bool
                if let returningIndex = slots.firstIndex(where: { $0.targetID == surface.id }) {
                    activeSlotIndex = returningIndex
                    reusedSameTarget = true
                } else if let inactiveIndex = slots.firstIndex(where: { $0.container.isHidden }) {
                    activeSlotIndex = inactiveIndex
                    reusedSameTarget = false
                } else {
                    activeSlotIndex = slots.indices.filter { $0 != activeSlotIndex }.min { slots[$0].generation < slots[$1].generation }!
                    reusedSameTarget = false
                }
                let next = slots[activeSlotIndex]
                slotGeneration += 1
                next.generation = slotGeneration
                next.targetID = surface.id
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                if !reusedSameTarget {
                    next.container.removeAnimation(forKey: "opacity")
                    next.container.opacity = 0
                }
                configureSurfaceSlot(next, target: surface, pointer: pointer)
                CATransaction.commit()
                fade(next.container, to: 1, duration: 0.12, animated: true)
            }
            target = surface?.id
        } else if surface != nil, slots[activeSlotIndex].container.opacity != 1 {
            slotGeneration += 1
            slots[activeSlotIndex].generation = slotGeneration
            fade(slots[activeSlotIndex].container, to: 1, duration: 0.12, animated: true)
        }

        if hasEdges != edgesVisible {
            edgesVisible = hasEdges
            fade(edgeContainer, to: hasEdges ? 1 : 0, duration: hasEdges ? 0.12 : 0.30, animated: true)
        }
    }

    func clear(animated: Bool = true) {
        if target == nil && !edgesVisible &&
           slots.allSatisfy({ $0.container.isHidden && $0.container.opacity == 0 }) &&
           edgeContainer.isHidden && edgeContainer.opacity == 0 &&
           (animated || (edgePath == nil && edgeBitmapImage == nil && edgeStrokeBaked == nil)) {
            return
        }
        target = nil
        edgesVisible = false
        for slot in slots {
            fade(slot.container, to: 0, duration: 0.30, animated: animated)
        }
        fade(edgeContainer, to: 0, duration: 0.30, animated: animated)
        if !animated {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for slot in slots {
                slot.targetID = nil
            }
            edgePath = nil
            edgeStrokeVectorPath = nil
            edgeStroke.path = nil
            edgeStrokeBaked = nil
            edgeStrokeBox = .null
            edgeBitmapImage = nil
            edgeImage.contents = nil
            edgeBox = .null
            CATransaction.commit()
        }
    }

    private func syncStrokeEdgeLayer() {
        guard let path = edgePath else { return }
        if isDarkAppearance {
            if edgeStrokeBaked?.scale != backingScale {
                if let baked = PointerLight.bakeInnerRim(outlines: [path], scale: backingScale, style: .darkSoftBevel) {
                    edgeStrokeBaked = (backingScale, baked)
                } else {
                    edgeStrokeBaked = nil
                }
            }
            if !edgeStroke.isHidden { edgeStroke.isHidden = true }
            if let baked = edgeStrokeBaked?.edges {
                if edgeImage.isHidden { edgeImage.isHidden = false }
                edgeImage.contents = baked.image
                edgeBox = CGRect(origin: baked.origin, size: baked.size)
                let imageBounds = CGRect(origin: .zero, size: baked.size)
                if edgeImage.bounds != imageBounds { edgeImage.bounds = imageBounds }
                edgeImage.position = CGPoint(
                    x: edgeBox.minX - (lastEdgePointer.x - edgeRadius),
                    y: edgeBox.minY - (lastEdgePointer.y - edgeRadius)
                )
            } else {
                if !edgeImage.isHidden { edgeImage.isHidden = true }
                edgeImage.contents = nil
                edgeBox = .null
            }
        } else {
            if !edgeImage.isHidden { edgeImage.isHidden = true }
            if edgeStroke.isHidden { edgeStroke.isHidden = false }
            if !(path === edgeStrokeVectorPath || path == edgeStrokeVectorPath) {
                edgeStrokeVectorPath = path
                edgeStrokeBox = path.boundingBoxOfPath.insetBy(dx: -2, dy: -2).integral
                var translation = CGAffineTransform(translationX: -edgeStrokeBox.minX, y: -edgeStrokeBox.minY)
                edgeStroke.path = path.copy(using: &translation)
                let strokeBounds = CGRect(origin: .zero, size: edgeStrokeBox.size)
                if edgeStroke.bounds != strokeBounds { edgeStroke.bounds = strokeBounds }
            }
            edgeBox = edgeStrokeBox
            if !edgeBox.isNull {
                edgeStroke.position = CGPoint(
                    x: edgeBox.minX - (lastEdgePointer.x - edgeRadius),
                    y: edgeBox.minY - (lastEdgePointer.y - edgeRadius)
                )
            }
        }
    }

    private func surfaceGlowImage(ambient: Bool) -> CGImage? {
        if ambient {
            return isDarkAppearance ? Self.ambientGlowDark : Self.ambientGlowLight
        }
        return isDarkAppearance ? Self.surfaceGlowDark : Self.surfaceGlowLight
    }

    func reconcileSlotOutlines(_ outlines: [String: CGPath]) {
        guard slots.contains(where: { !$0.container.isHidden }) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for slot in slots where !slot.container.isHidden {
            guard let id = slot.targetID else { continue }
            if let updated = outlines[id] {
                if !(slot.outline === updated || slot.outline == updated) {
                    let oldOrigin = slot.container.frame.origin
                    configureSlotGeometry(slot, outline: updated, radius: slot.radius)
                    let newOrigin = slot.container.frame.origin
                    if oldOrigin != newOrigin {
                        slot.glow.position = CGPoint(
                            x: slot.glow.position.x + oldOrigin.x - newOrigin.x,
                            y: slot.glow.position.y + oldOrigin.y - newOrigin.y
                        )
                    }
                }
            } else {
                slot.container.opacity = 0
                slot.container.isHidden = true
                slot.targetID = nil
                slot.outline = nil
                if id == target { target = nil }
            }
        }
        CATransaction.commit()
    }

    private func configureSlotGeometry(_ slot: SurfaceSlot, outline: CGPath, radius explicitRadius: CGFloat?) {
        slot.outline = outline
        slot.radius = explicitRadius
        let rawBox = outline.boundingBoxOfPath
        let box = rawBox.insetBy(dx: -1, dy: -1).integral
        if slot.container.frame != box { slot.container.frame = box }
        let maskFrame = CGRect(origin: .zero, size: box.size)
        if slot.mask.frame != maskFrame { slot.mask.frame = maskFrame }
        var translation = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        slot.mask.path = outline.copy(using: &translation)
        let short = min(rawBox.width, rawBox.height)
        let long = max(rawBox.width, rawBox.height)
        let radius = explicitRadius ?? min(85, max(0.95 * short, min(1.70 * short, 0.45 * long)))
        let diameter = max(1, radius * 2)
        let glowBounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        if slot.glow.bounds != glowBounds { slot.glow.bounds = glowBounds }
    }

    private func configureSurfaceSlot(_ slot: SurfaceSlot, target surface: SurfaceTarget, pointer: CGPoint) {
        if slot.ambient != surface.ambient || slot.glow.contents == nil {
            slot.ambient = surface.ambient
            slot.glow.contents = surfaceGlowImage(ambient: surface.ambient)
        }
        if !(slot.outline === surface.outline || slot.outline == surface.outline) || slot.radius != surface.radius {
            configureSlotGeometry(slot, outline: surface.outline, radius: surface.radius)
        }
        slot.glow.position = CGPoint(
            x: pointer.x - slot.container.frame.minX,
            y: pointer.y - slot.container.frame.minY
        )
    }

    private func fade(_ targetLayer: CALayer, to opacity: Float, duration: CFTimeInterval, animated: Bool) {
        let actual = (!animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) ? 0 : duration
        if opacity > 0 && targetLayer.isHidden {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            targetLayer.isHidden = false
            CATransaction.commit()
        }
        guard targetLayer.opacity != opacity else {
            if opacity == 0 && !targetLayer.isHidden && actual == 0 {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                targetLayer.isHidden = true
                CATransaction.commit()
            }
            return
        }
        CATransaction.begin()
        if actual == 0 {
            CATransaction.setDisableActions(true)
            if opacity == 0 { targetLayer.isHidden = true }
        } else {
            CATransaction.setAnimationDuration(actual)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            if opacity == 0 {
                CATransaction.setCompletionBlock {
                    guard targetLayer.opacity == 0 else { return }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    targetLayer.isHidden = true
                    CATransaction.commit()
                }
            }
        }
        targetLayer.opacity = opacity
        CATransaction.commit()
    }

    private func updateBackingScale() {
        let scale = window?.backingScaleFactor ?? 2
        backingScale = scale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = scale
        for slot in slots {
            slot.container.contentsScale = scale
            slot.mask.contentsScale = scale
            slot.glow.contentsScale = scale
        }
        edgeContainer.contentsScale = scale
        edgeStroke.contentsScale = scale
        edgeImage.contentsScale = scale
        edgeMask.contentsScale = scale
        if edgePath != nil && isDarkAppearance {
            syncStrokeEdgeLayer()
        }
        CATransaction.commit()
    }

    private func applyAppearance() {
        isDarkAppearance = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let maskImage = isDarkAppearance ? Self.edgeMaskDark : Self.edgeMaskLight

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for slot in slots {
            slot.glow.contents = surfaceGlowImage(ambient: slot.ambient)
        }
        edgeMask.contents = maskImage
        syncStrokeEdgeLayer()
        CATransaction.commit()
    }
}

@MainActor final class PointerLightOverlay {
    let view = PointerLightView()
    private let panel: NSPanel
    private weak var attachedParent: NSWindow?

    init() {
        let p = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.isFloatingPanel = true
        p.becomesKeyOnlyIfNeeded = true
        p.animationBehavior = .none
        p.isMovable = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.setAccessibilityElement(false)
        view.clipsToBounds = true
        view.layer?.masksToBounds = true
        view.autoresizingMask = [.width, .height]
        p.contentView = view
        panel = p
    }

    func attach(to parent: NSWindow, screenFrame: NSRect, appearance: NSAppearance) {
        if panel.appearance !== appearance { panel.appearance = appearance }
        if panel.frame != screenFrame { panel.setFrame(screenFrame, display: false) }
        if parent.isVisible {
            if panel.level != parent.level { panel.level = parent.level }
            if attachedParent !== parent {
                if let old = attachedParent { old.removeChildWindow(panel) }
                parent.addChildWindow(panel, ordered: .above)
                attachedParent = parent
            }
            if !panel.isVisible { panel.order(.above, relativeTo: parent.windowNumber) }
        } else {
            detachWindowOnly()
        }
    }

    func clear(animated: Bool = true) {
        view.clear(animated: animated)
    }

    func detach(animated: Bool = false) {
        view.clear(animated: animated)
        if !animated { detachWindowOnly() }
    }

    private func detachWindowOnly() {
        if let parent = attachedParent {
            parent.removeChildWindow(panel)
            attachedParent = nil
        }
        if panel.isVisible { panel.orderOut(nil) }
    }
}
