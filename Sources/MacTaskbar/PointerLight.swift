import AppKit

enum PointerLight {
    struct BakedEdges {
        let image: CGImage
        let origin: CGPoint
        let size: CGSize
    }

    static func enabled(_ style: TaskbarStyle) -> Bool {
        style.pointerLight && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    static func bakeInnerRim(outlines: [CGPath], overlayOutlines: [CGPath] = [], lineWidth: CGFloat, scale: CGFloat, alpha: CGFloat) -> BakedEdges? {
        guard !outlines.isEmpty || !overlayOutlines.isEmpty, lineWidth > 0, scale > 0, alpha > 0 else { return nil }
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
        context.translateBy(x: 0, y: CGFloat(pixelHeight))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha))
        context.setLineWidth(lineWidth * 2)

        for outline in outlines where !outline.isEmpty {
            context.saveGState()
            context.addPath(outline)
            context.clip()
            context.addPath(outline)
            context.strokePath()
            context.restoreGState()
        }
        if !overlayOutlines.isEmpty {
            context.saveGState()
            context.setBlendMode(.clear)
            for outline in overlayOutlines where !outline.isEmpty {
                context.addPath(outline)
                context.fillPath()
            }
            context.restoreGState()

            context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha))
            context.setLineWidth(lineWidth * 2)
            for outline in overlayOutlines where !outline.isEmpty {
                context.saveGState()
                context.addPath(outline)
                context.clip()
                context.addPath(outline)
                context.strokePath()
                context.restoreGState()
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
    enum EdgeContent {
        case stroke(CGPath)
        case bitmap(PointerLight.BakedEdges)
    }
    private final class SurfaceSlot {
        let container = CALayer()
        let mask = CAShapeLayer()
        let glow = CALayer()
        var outline: CGPath?
        var radius: CGFloat?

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
    private static let edgeMaskImage = makeRadialImage(stops: [
        (0.0, CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1.0)),
        (0.50, CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.48)),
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

    private let slots = [SurfaceSlot(), SurfaceSlot()]
    private var activeSlotIndex = 0
    private let edgeContainer = CALayer()
    private let edgeStroke = CAShapeLayer()
    private let edgeImage = CALayer()
    private let edgeMask = CALayer()
    private var edgePath: CGPath?
    private var edgeBitmapImage: CGImage?
    private var edgeBox = CGRect.null
    private var edgeRadius: CGFloat = 0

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
            edgeImage.anchorPoint = .zero
            edgeImage.contentsGravity = .resize
            edgeImage.contentsFormat = .RGBA8Uint
            if #available(macOS 26.0, *) { edgeImage.preferredDynamicRange = .standard }
            edgeImage.isHidden = true
            edgeMask.contents = Self.edgeMaskImage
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

    func present(pointer: CGPoint, surface: (id: String, outline: CGPath, radius: CGFloat?)?, edges: EdgeContent?, edgeRadius: CGFloat) {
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
                if edgeStroke.isHidden { edgeStroke.isHidden = false }
                if !edgeImage.isHidden { edgeImage.isHidden = true }
                if edgeBitmapImage != nil {
                    edgeBitmapImage = nil
                    edgeImage.contents = nil
                }
                if !(path === edgePath || path == edgePath) {
                    edgePath = path
                    edgeBox = path.boundingBoxOfPath.insetBy(dx: -2, dy: -2).integral
                    var translation = CGAffineTransform(translationX: -edgeBox.minX, y: -edgeBox.minY)
                    edgeStroke.path = path.copy(using: &translation)
                    let strokeBounds = CGRect(origin: .zero, size: edgeBox.size)
                    if edgeStroke.bounds != strokeBounds { edgeStroke.bounds = strokeBounds }
                }
                if !edgeBox.isNull {
                    edgeStroke.position = CGPoint(
                        x: edgeBox.minX - (pointer.x - clampedRadius),
                        y: edgeBox.minY - (pointer.y - clampedRadius)
                    )
                }
            case .bitmap(let baked):
                if edgeImage.isHidden { edgeImage.isHidden = false }
                if !edgeStroke.isHidden { edgeStroke.isHidden = true }
                if edgePath != nil {
                    edgePath = nil
                    edgeStroke.path = nil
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
            configureSurfaceSlot(slots[activeSlotIndex], outline: surface.outline, radius: surface.radius, pointer: pointer)
        }
        CATransaction.commit()

        if surface?.id != target {
            if target != nil {
                fade(slots[activeSlotIndex].container, to: 0, duration: 0.30, animated: true)
            }
            if let surface {
                activeSlotIndex = 1 - activeSlotIndex
                let next = slots[activeSlotIndex]
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                configureSurfaceSlot(next, outline: surface.outline, radius: surface.radius, pointer: pointer)
                CATransaction.commit()
                fade(next.container, to: 1, duration: 0.12, animated: true)
            }
            target = surface?.id
        } else if surface != nil, slots[activeSlotIndex].container.opacity != 1 {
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
           (animated || (edgePath == nil && edgeBitmapImage == nil)) {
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
            edgePath = nil
            edgeStroke.path = nil
            edgeBitmapImage = nil
            edgeImage.contents = nil
            edgeBox = .null
            CATransaction.commit()
        }
    }

    private func configureSurfaceSlot(_ slot: SurfaceSlot, outline: CGPath, radius explicitRadius: CGFloat?, pointer: CGPoint) {
        if !(slot.outline === outline || slot.outline == outline) || slot.radius != explicitRadius {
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
        CATransaction.commit()
    }

    private func applyAppearance() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let glowImage = dark ? Self.surfaceGlowDark : Self.surfaceGlowLight
        let edgeColor = dark
            ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.46).cgColor
            : NSColor(srgbRed: 0.28, green: 0.28, blue: 0.28, alpha: 0.34).cgColor

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for slot in slots {
            slot.glow.contents = glowImage
        }
        edgeStroke.strokeColor = edgeColor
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
