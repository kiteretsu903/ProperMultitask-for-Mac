import AppKit

// Native material is a passive backing. App-drawn color is a separate,
// non-vibrant SDR view below foreground content.
private final class PassiveBlurView: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
@available(macOS 26.0, *) private final class PassiveGlassView: NSGlassEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let contentView else { return nil }
        return contentView.hitTest(convert(point,to:contentView))
    }
}
private final class SurfaceContentView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}
final class SDROverlayView: NSView {
    override var allowsVibrancy: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
final class MaterialSurface: NSView {
    private let blur = PassiveBlurView()
    private let content = SurfaceContentView()
    func addContent(_ view: NSView) {
        // Hover/press updates revisit the same foreground views. Keep their
        // existing attachment and order instead of re-adding the native tree.
        guard view.superview !== content else { return }
        content.addSubview(view)
    }
    // Reparenting an active text field ends its field-editor/IME session.
    // Editable surfaces keep their content attached while the native backing changes.
    var preservesContentAttachment = false
    private var glass: NSView?
    private var controlCornerReference: CGFloat?
    private var controlLeadingInset: CGFloat = 0
    private var shapeReference: CGFloat? { controlCornerReference ?? folderCornerReference }
    private var surfaceOutline: CGPath? {
        shapeReference.map { TaskbarCapsuleContour.path(in:bounds,reference:$0,leadingInset:controlLeadingInset) }
    }
    var nativeTint: NSColor? {
        didSet {
            guard oldValue != nativeTint else { return }
            if #available(macOS 26.0, *) { (glass as? NSGlassEffectView)?.tintColor = nativeTint }
            if let glass = glass as? FolderGlassSurface, let reference = shapeReference {
                glass.configure(cornerReferenceSize:reference,tint:nativeTint,leadingInset:controlLeadingInset)
            }
        }
    }
    func setControlShape(reference: CGFloat?, leadingInset: CGFloat = 0) {
        guard reference != controlCornerReference || leadingInset != controlLeadingInset else { return }
        let changesBackend = (reference == nil) != (controlCornerReference == nil)
        controlCornerReference = reference; controlLeadingInset = leadingInset; maskSize = .zero
        if changesBackend && usesLiquidGlass { updateBackend() }
    }
    var genieOpticalOutline: CGPath {
        surfaceOutline ?? CGPath(roundedRect:bounds,cornerWidth:max(0,maskRadius),cornerHeight:max(0,maskRadius),transform:nil)
    }
    func suspendGenieOptics() -> () -> Void {
        guard let glass else { return {} }
        let hidden = glass.isHidden
        var movedContent = false
        if #available(macOS 26.0, *), let native = glass as? NSGlassEffectView, native.contentView === content {
            native.contentView = nil
            addSubview(content,positioned:.above,relativeTo:glass)
            content.frame = bounds; movedContent = true
        }
        glass.isHidden = true
        return { [weak self, weak glass] in
            guard let self, let glass else { return }
            if movedContent, #available(macOS 26.0, *), let native = glass as? NSGlassEffectView {
                native.contentView = self.content; self.content.frame = self.bounds
            }
            glass.isHidden = hidden
        }
    }
    private var showsBackdrop = true
    var renderingMode: SurfaceRenderingMode = .normal {
        didSet {
            guard oldValue.resolved != renderingMode.resolved else { return }
            updateBackend()
        }
    }
    var usesLiquidGlass: Bool { glass != nil }
    var interactive = false {
        didSet { if #available(macOS 27.0, *) { (glass as? NSGlassEffectView)?.effectIsInteractive = interactive } }
    }
    let overlay = SDROverlayView()
    private var maskSize = CGSize.zero
    private var maskRadius: CGFloat = -1
    private var maskContinuous = true
    private var templateMask = false
    private var clipsExpandedBackdrop = false
    private var concentricArtworkFraction: CGFloat?
    private(set) var folderCornerReference: CGFloat?
    private let folderEdge = CAShapeLayer()
    var folderBorderColor: CGColor? { didSet { folderEdge.strokeColor = folderBorderColor } }
    var folderBorderWidth: CGFloat = 0 { didSet { folderEdge.lineWidth = folderBorderWidth } }
    var folderOutline: CGPath? { folderCornerReference.map { TemplateCapsule.path(in:bounds,cornerReferenceSize:$0) } }
    func setFolderShape(cornerReferenceSize: CGFloat) {
        let changedBackend = folderCornerReference == nil
        folderCornerReference = cornerReferenceSize
        if changedBackend && usesLiquidGlass { updateBackend() }
        setShape(radius:cornerReferenceSize*0.365,template:true)
    }
    override var allowsVibrancy: Bool { false }
    var material: NSVisualEffectView.Material {
        get { blur.material }
        set { blur.material = newValue }
    }
    var maskImage: NSImage? { blur.maskImage }
    var blendingMode: NSVisualEffectView.BlendingMode { blur.blendingMode }
    // A window warp samples the surroundings outside the visual material mask.
    // Keep that same sampling extent at rest, then clip the finished blur on
    // this parent. Otherwise removing the warp brightens the bottom in one frame.
    var backdropSamplingOutset: CGFloat = 0 {
        didSet { if oldValue != backdropSamplingOutset { maskSize = .zero } }
    }
    var backdropVisible: Bool { showsBackdrop }
    func setBackdropVisible(_ visible: Bool) {
        showsBackdrop = visible
        blur.isHidden = !visible || usesLiquidGlass
        glass?.isHidden = !visible
    }
    private func updateBackend() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if #available(macOS 26.0, *), renderingMode.resolved == .liquidGlass {
            if let reference = shapeReference {
                glass?.removeFromSuperview()
                let view = FolderGlassSurface(frame:bounds)
                view.configure(cornerReferenceSize:reference,tint:nativeTint,leadingInset:controlLeadingInset)
                view.autoresizingMask = [.width,.height]
                addSubview(view,positioned:.above,relativeTo:blur); glass = view
                if overlay.superview !== self { addSubview(overlay,positioned:.above,relativeTo:view) }
                if content.superview !== self { addSubview(content,positioned:.above,relativeTo:overlay) }
            } else {
                glass?.removeFromSuperview()
                let view = PassiveGlassView(frame: bounds)
                view.style = .regular
                view.tintColor = nativeTint
                view.clipsToBounds = false
                if !preservesContentAttachment {
                    // Keep the user overlay below foreground content, inside the
                    // native plate so its optical rim remains owned by AppKit.
                    content.addSubview(overlay,positioned:.below,relativeTo:nil)
                    view.contentView = content
                }
                view.autoresizingMask = [.width,.height]
                view.setAccessibilityElement(false)
                if #available(macOS 27.0, *) { view.effectIsInteractive = interactive }
                addSubview(view,positioned: .above,relativeTo: blur)
                glass = view
            }
        } else {
            if #available(macOS 26.0, *) { (glass as? NSGlassEffectView)?.contentView = nil }
            glass?.removeFromSuperview(); glass = nil
            if overlay.superview !== self { addSubview(overlay,positioned:.above,relativeTo:blur) }
            if content.superview !== self { addSubview(content,positioned:.above,relativeTo:overlay) }
        }
        blur.isHidden = !showsBackdrop || usesLiquidGlass
        glass?.isHidden = !showsBackdrop
        overlay.isHidden = usesLiquidGlass && storedTint.alphaComponent == 0
        // Reapply geometry even when the view's size did not change.
        let radius = maskRadius, continuous = maskContinuous, template = templateMask, fraction = concentricArtworkFraction
        maskSize = .zero
        if radius >= 0 { setShape(radius:radius,continuous:continuous,template:template,concentricArtworkFraction:fraction) }
        CATransaction.commit()
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = false; content.clipsToBounds = false
        blur.material = .menu; blur.state = .active; blur.blendingMode = .behindWindow
        for view in [blur,overlay] {
            view.frame = bounds; view.autoresizingMask = [.width,.height]
            view.setAccessibilityElement(false); addSubview(view)
        }
        overlay.wantsLayer = true
        overlay.layer?.contentsFormat = .RGBA8Uint
        if #available(macOS 26.0, *) { overlay.layer?.preferredDynamicRange = .standard }
        content.frame = bounds; content.autoresizingMask = [.width,.height]
        addSubview(content)
    }
    required init?(coder: NSCoder) { fatalError() }
    // Only the drawn overlay is range-limited. HDR from other windows can
    // remain visible through native blur and the antialiased outer boundary.
    var tintColor: NSColor {
        get { storedTint }
        set {
            let rgb = newValue.usingColorSpace(.sRGB) ?? .clear
            func bounded(_ value: CGFloat) -> CGFloat { value.isFinite ? min(1,max(0,value)) : 0 }
            storedTint = NSColor(srgbRed: bounded(rgb.redComponent),green: bounded(rgb.greenComponent),
                                 blue: bounded(rgb.blueComponent),alpha: bounded(rgb.alphaComponent))
            CATransaction.begin(); CATransaction.setDisableActions(true)
            overlay.layer?.backgroundColor = storedTint.cgColor
            overlay.isHidden = usesLiquidGlass && storedTint.alphaComponent == 0
            CATransaction.commit()
        }
    }
    private var storedTint = NSColor.clear
    func setShape(radius: CGFloat, continuous: Bool = true, template: Bool = false, concentricArtworkFraction: CGFloat? = nil) {
        guard bounds.size != maskSize || radius != maskRadius || continuous != maskContinuous || template != templateMask || concentricArtworkFraction != self.concentricArtworkFraction else { return }
        maskSize = bounds.size; maskRadius = radius; maskContinuous = continuous; templateMask = template
        self.concentricArtworkFraction = concentricArtworkFraction
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let outset = max(0,backdropSamplingOutset)
        blur.frame = bounds.insetBy(dx:-outset,dy:-outset); overlay.frame = bounds
        content.frame = bounds
        if let glass = glass as? FolderGlassSurface, let reference = shapeReference {
            glass.frame = bounds; glass.configure(cornerReferenceSize:reference,tint:nativeTint,leadingInset:controlLeadingInset)
        }
        if #available(macOS 26.0, *), let glass = glass as? NSGlassEffectView {
            glass.frame = bounds
            glass.cornerRadius = template || concentricArtworkFraction != nil ? min(bounds.width,bounds.height)*0.375 : radius
        }
        overlay.layer?.mask = surfaceOutline.map { path in
            let mask = CAShapeLayer(); mask.path = path; mask.fillColor = NSColor.white.cgColor; return mask
        } ?? concentricArtworkFraction.map { ConcentricCapsule.mask(in: bounds,artworkFraction: $0) }
            ?? (template ? TemplateCapsule.mask(in: bounds) : nil)
        if let outline = folderOutline {
            wantsLayer = true
            if folderEdge.superlayer == nil { layer?.addSublayer(folderEdge) }
            folderEdge.frame = bounds; folderEdge.path = outline; folderEdge.fillColor = nil
        }
        overlay.layer?.cornerRadius = template || concentricArtworkFraction != nil ? 0 : radius
        overlay.layer?.cornerCurve = continuous ? .continuous : .circular
        if outset > 0 && !usesLiquidGlass {
            wantsLayer = true
            layer?.cornerRadius = radius; layer?.cornerCurve = continuous ? .continuous : .circular
            layer?.masksToBounds = true
            clipsExpandedBackdrop = true
            blur.maskImage = nil
        } else {
            if clipsExpandedBackdrop {
                layer?.cornerRadius = 0; layer?.masksToBounds = false
                clipsExpandedBackdrop = false
            }
            let reference = shapeReference
            let inset = controlLeadingInset
            blur.maskImage = NSImage(size: bounds.size,flipped: false) { rect in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                if let fraction = concentricArtworkFraction {
                    ConcentricCapsule.draw(in: rect,artworkFraction: fraction,context: context)
                    return true
                }
                if template {
                    context.addPath(TaskbarCapsuleContour.path(in:rect,reference:reference ?? min(rect.width,rect.height),leadingInset:inset)); context.setFillColor(NSColor.white.cgColor); context.fillPath()
                    return true
                }
                let shape = CALayer(); shape.frame = rect; shape.backgroundColor = NSColor.white.cgColor
                shape.cornerRadius = radius; shape.cornerCurve = continuous ? .continuous : .circular
                shape.render(in: context)
                return true
            }
        }
        CATransaction.commit()
    }
}

// A quiet separator, matching the low-contrast edge of a native text field.
// All effects and layouts use this same SDR rim and lighter outer transition.
final class SoftEdgeView: NSView {
    private let edge = CAGradientLayer()
    private let ring = CALayer()
    private let fade = CAGradientLayer()
    private let fadeRing = CALayer()
    private let templateRing = CAShapeLayer()
    private let templateFade = CAShapeLayer()
    override init(frame: NSRect) {
        super.init(frame: frame); wantsLayer = true
        edge.startPoint = CGPoint(x: 0,y: 0); edge.endPoint = CGPoint(x: 0,y: 1)
        edge.locations = [0,0.5,1]; edge.mask = ring
        ring.borderColor = NSColor.white.cgColor; ring.backgroundColor = NSColor.clear.cgColor
        clipsToBounds = false
        fade.startPoint = edge.startPoint; fade.endPoint = edge.endPoint
        fade.locations = edge.locations; fade.mask = fadeRing
        fadeRing.borderColor = NSColor.white.cgColor
        layer?.addSublayer(fade); layer?.addSublayer(edge)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func update(size: CGSize, radius: CGFloat, continuous: Bool, dark: Bool, scale: CGFloat, template: Bool = false) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        frame = NSRect(origin: .zero,size: size); edge.frame = bounds
        let pixel = 1/max(1,scale)
        let width = max(pixel,1)
        edge.contentsScale = scale; ring.contentsScale = scale
        ring.frame = bounds
        ring.cornerRadius = radius; ring.cornerCurve = continuous ? .continuous : .circular
        ring.borderWidth = width
        let ink = dark ? NSColor.white : .black
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 2.0 : 1.0
        let strengths = [0.07,0.06,0.06]
        edge.colors = strengths.map { ink.withAlphaComponent(min(1,$0*contrast)).cgColor }
        // One physical pixel of lighter coverage outside the rim softens its
        // transition without darkening the core stroke.
        fade.frame = bounds.insetBy(dx: -pixel,dy: -pixel)
        fade.contentsScale = scale; fadeRing.contentsScale = scale
        fadeRing.frame = fade.bounds; fadeRing.cornerRadius = radius+pixel
        fadeRing.cornerCurve = continuous ? .continuous : .circular
        fadeRing.borderWidth = pixel
        fade.colors = strengths.map { ink.withAlphaComponent(min(1,$0*0.35*contrast)).cgColor }
        if template {
            templateRing.path = TemplateCapsule.path(in: bounds.insetBy(dx: width/2,dy: width/2))
            templateRing.fillColor = nil; templateRing.strokeColor = NSColor.white.cgColor; templateRing.lineWidth = width
            templateFade.path = TemplateCapsule.path(in: fade.bounds.insetBy(dx: pixel/2,dy: pixel/2))
            templateFade.fillColor = nil; templateFade.strokeColor = NSColor.white.cgColor; templateFade.lineWidth = pixel
            edge.mask = templateRing; fade.mask = templateFade
        } else { edge.mask = ring; fade.mask = fadeRing }
        CATransaction.commit()
    }
}

// App artwork must keep its original colors and orientation over vibrant materials.
private final class AppIconView: NSImageView {
    override var allowsVibrancy: Bool { false }
}

// Draw the count at its measured width, without NSTextField cell insets clipping digits.
final class WindowCountView: NSView {
    var fontScale: CGFloat = 1 { didSet { needsDisplay = true } }
    private static func font(_ scale: CGFloat) -> NSFont { .monospacedDigitSystemFont(ofSize: 11 * scale,weight: .semibold) }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    var count = 1 { didSet { needsDisplay = true } }
    var textColor = NSColor.labelColor { didSet { needsDisplay = true } }
    override var allowsVibrancy: Bool { false }
    static func width(for count: Int, fontScale: CGFloat = 1) -> CGFloat {
        max(16,ceil((String(count) as NSString).size(withAttributes: [.font: font(fontScale)]).width) + 6)
    }
    func updateBorder(outerRadius: CGFloat, outerHeight: CGFloat, circular: Bool, dark: Bool) {
        guard let border = layer else { return }
        textColor = NSColor(srgbRed: dark ? 0.84 : 0.36,green: dark ? 0.84 : 0.36,blue: dark ? 0.86 : 0.38,alpha: 1)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let stroke: CGFloat = highContrast ? 1 : 0.5
        // Match the item's corner proportion, rather than subtracting the inset,
        // which makes the small badge noticeably squarer than its parent.
        border.cornerRadius = min(bounds.width,bounds.height) * outerRadius / max(1,outerHeight)
        border.cornerCurve = circular ? .circular : .continuous
        border.borderWidth = stroke
        border.borderColor = textColor.withAlphaComponent(highContrast ? 0.65 : 0).cgColor
        border.backgroundColor = (dark ? NSColor.white : NSColor.black).withAlphaComponent(dark ? 0.10 : 0.06).cgColor
        CATransaction.commit()
    }
    override func draw(_ dirtyRect: NSRect) {
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font(fontScale),.foregroundColor: textColor]
        let text = String(count) as NSString
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: (bounds.width-size.width)/2,y: (bounds.height-size.height)/2),withAttributes: attributes)
    }
}

final class ControlSurface: NSView {
    private struct ContentState: Equatable {
        let bounds: NSRect
        let style: TaskbarStyle
        let icon: ObjectIdentifier?
        let template: Bool
        let text: String
        let count: Int
        let merged: Bool
        let compact: Bool
        let roundedSquare: Bool
        let fillsControlWithIcon: Bool
        let isLaunchpadGrid: Bool
        let selected: Bool
        let windowInactive: Bool
        let hovered: Bool
        let pressed: Bool
        let scale: CGFloat
        let contrast: Bool
        let accent: CGColor
    }
    private var contentState: ContentState?
    let iconView: NSImageView = AppIconView()
    let label = NSTextField(labelWithString: "")
    private let windowCount = WindowCountView()
    private let edge = SoftEdgeView()
    private let fill = CALayer()
    private let softShadow = CALayer()
    private let surfaceOverlay = NSView()
    private var frost: MaterialSurface?
    private var floatingSurface: MaterialSurface?
    override init(frame: NSRect) {
        super.init(frame: frame); wantsLayer = true
        clipsToBounds = false
        layer?.addSublayer(softShadow)
        surfaceOverlay.wantsLayer = true
        surfaceOverlay.layer?.addSublayer(fill)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.wantsLayer = true
        iconView.layer?.shadowOpacity = 0
        label.lineBreakMode = .byTruncatingTail; label.maximumNumberOfLines = 1
        addSubview(surfaceOverlay); addSubview(iconView); addSubview(label); addSubview(windowCount)
        windowCount.setAccessibilityElement(false)
        edge.setAccessibilityElement(false); addSubview(edge)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    var interactionFillVisible: Bool { !surfaceOverlay.isHidden }
    func animateCapsuleWidth(from width: CGFloat) {
        guard abs(width-bounds.width) > 0.5, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        // Animate the background extent, leaving glyphs/icons at their normal scale.
        let targets = [floatingSurface?.layer,frost?.layer,surfaceOverlay.layer].compactMap { $0 }
        for target in targets {
            let extent = CABasicAnimation(keyPath:"bounds.size.width")
            extent.fromValue = width; extent.toValue = target.bounds.width
            extent.duration = 0.18; extent.timingFunction = CAMediaTimingFunction(controlPoints:0.16,1,0.3,1)
            let position = CABasicAnimation(keyPath:"position.x")
            position.fromValue = target.position.x+(width-target.bounds.width)*target.anchorPoint.x
            position.toValue = target.position.x; position.duration = extent.duration; position.timingFunction = extent.timingFunction
            target.add(extent,forKey:"capsule-width"); target.add(position,forKey:"capsule-width-origin")
        }
    }
    private(set) var selectionTintVisible = false
    var usesNativeFrost: Bool {
        let surface = floatingSurface ?? frost
        return surface?.material == .hudWindow && surface?.maskImage != nil
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance(); contentState = nil
    }
    func update(button: TaskButton) {
        let backingScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let state = ContentState(bounds: button.bounds,style: button.style,
            icon: button.icon.map(ObjectIdentifier.init),template: button.icon?.isTemplate == true,
            text: button.text,count: button.count,merged: button.isMergedApp,compact: button.compactContent,roundedSquare: button.roundedSquare,fillsControlWithIcon: button.fillsControlWithIcon,isLaunchpadGrid: button.isLaunchpadGrid,
            selected: button.selected,windowInactive: button.windowInactive,hovered: button.hovered,pressed: button.isHighlighted,
            scale: backingScale,contrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
            accent: NSColor.controlAccentColor.cgColor)
        guard contentState != state else { return }
        frame = button.bounds
        let style = button.style
        // Generate native optical edges at their displayed size. Scaling the
        // entire glass tree also scales AppKit's rim and refraction sampling.
        let contentScale: CGFloat = style.usesLiquidGlass ? style.size.scale : 1
        let coordinateScale: CGFloat = style.usesLiquidGlass ? 1 : style.size.scale
        bounds = NSRect(x: 0,y: 0,width: button.bounds.width/coordinateScale,height: button.bounds.height/coordinateScale)
        let circular = !button.roundedSquare && abs(bounds.width-bounds.height) < 2
        let radius = style.layout.cornerRadius(for: bounds.size,roundedSquare: button.roundedSquare)
        appearance = style.appearance
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let useFloatingMaterial = style.layout.isFloating
        let edgeIcon = style.edgeToEdgeAppIcons && !button.text.isEmpty && !button.isLaunchpadGrid
        let artworkFraction: CGFloat = edgeIcon ? 1 : ConcentricCapsule.paddedArtworkFraction
        softShadow.frame = bounds; softShadow.isHidden = useFloatingMaterial || style.shadowOpacity == 0
        softShadow.shadowPath = TemplateCapsule.path(in: bounds)
        softShadow.shadowColor = NSColor.black.cgColor
        softShadow.shadowOpacity = style.shadowOpacity
        softShadow.shadowRadius = 5.5*contentScale; softShadow.shadowOffset = CGSize(width: 0,height: -1.5*contentScale)
        surfaceOverlay.frame = bounds
        surfaceOverlay.layer?.cornerRadius = 0
        // Keep the interaction tint inside the same contour as the material.
        // The old template extends beyond the padded contour at the corners.
        surfaceOverlay.layer?.mask = useFloatingMaterial
            ? ConcentricCapsule.mask(in: bounds,artworkFraction: artworkFraction)
            : TemplateCapsule.mask(in: bounds)
        surfaceOverlay.layer?.cornerCurve = circular ? .circular : .continuous
        fill.frame = bounds; fill.cornerRadius = 0
        fill.cornerCurve = circular ? .circular : .continuous
        fill.backgroundColor = style.usesLiquidGlass ? nil : style.interactionFill(pressed: button.isHighlighted,hovered: button.hovered).cgColor
        let hasCount = button.count > 1
        let countWidth = hasCount ? WindowCountView.width(for: button.count,fontScale: style.size.textCompensation)*contentScale : 0
        selectionTintVisible = button.selected && !button.windowInactive && !button.isLaunchpadGrid && !button.fillsControlWithIcon && style.selectionStrength > 0
        let selection = selectionTintVisible ? style.selectionColor.withAlphaComponent(style.selectionStrength) : nil
        // The tucked contour is exclusive to fill icons. Padded icons keep
        // the accepted outward-parallel ConcentricCapsule boundary.
        let customContour = edgeIcon && !button.fillsControlWithIcon
        let reference = customContour ? bounds.height : nil
        let leadingInset = customContour && edgeIcon ? 0.5/coordinateScale : 0
        if let reference {
            let mask = CAShapeLayer()
            let path = TaskbarCapsuleContour.path(in:bounds,reference:reference,leadingInset:leadingInset)
            mask.path = path; softShadow.shadowPath = path
            surfaceOverlay.layer?.mask = mask
        }
        func configure(_ surface: MaterialSurface) {
            surface.frame = bounds
            surface.setControlShape(reference:reference,leadingInset:leadingInset)
            surface.nativeTint = selection
            surface.tintColor = style.controlTint(selected:selectionTintVisible)
            surface.renderingMode = style.renderingMode
            surface.interactive = true
            surface.setShape(radius:radius,continuous:!circular,template:customContour || !useFloatingMaterial,
                             concentricArtworkFraction:customContour || !useFloatingMaterial ? nil : artworkFraction)
        }
        CATransaction.commit()
        if useFloatingMaterial {
            frost?.removeFromSuperview(); frost = nil
            if floatingSurface == nil {
                let surface = MaterialSurface(frame: bounds)
                addSubview(surface,positioned: .below,relativeTo: surfaceOverlay)
                floatingSurface = surface
            }
            floatingSurface?.material = style.controlMaterial ?? .hudWindow
            if let surface = floatingSurface { configure(surface) }
        } else if let material = style.controlMaterial {
            floatingSurface?.removeFromSuperview(); floatingSurface = nil
            if frost == nil {
                let surface = MaterialSurface(frame: bounds)
                addSubview(surface,positioned: .below,relativeTo: surfaceOverlay); frost = surface
            }
            frost?.material = material
            if let surface = frost { configure(surface) }
        } else {
            frost?.removeFromSuperview(); frost = nil
        }
        let foreground = [surfaceOverlay,iconView,label,windowCount,edge]
        if style.usesLiquidGlass, !button.fillsControlWithIcon, let surface = floatingSurface ?? frost {
            foreground.forEach { surface.addContent($0) }
        } else {
            foreground.forEach { if $0.superview !== self { addSubview($0) } }
        }
        edge.update(size: bounds.size,radius: radius,continuous: !circular,dark: style.dark,
                    scale: backingScale,template: true)
        iconView.imageScaling = edgeIcon ? .scaleAxesIndependently : .scaleProportionallyUpOrDown
        iconView.image = edgeIcon ? EdgeIconArtwork.image(button.icon) : button.icon
        iconView.alphaValue = button.windowInactive ? 0.6 : 1
        iconView.contentTintColor = button.isLaunchpadGrid ? (style.dark ? .white : .black) : (button.icon?.isTemplate == true ? .labelColor : nil)
        let showsTitle = !button.compactContent && !button.text.isEmpty
        let title = showsTitle ? button.text : ""
        label.stringValue = title
        label.font = .systemFont(ofSize: 12 * style.size.textCompensation,weight: .medium)
        label.textColor = button.windowInactive ? .secondaryLabelColor : .labelColor
        label.isHidden = title.isEmpty
        windowCount.fontScale = style.size.textCompensation
        windowCount.count = button.count
        windowCount.isHidden = !hasCount
        let launcherIconFraction = showsTitle ? 0.60 : 0.65
        let iconSize = bounds.height * (button.isLaunchpadGrid ? launcherIconFraction : (edgeIcon ? 1 : 0.8))
        let iconInset = edgeIcon ? 0 : bounds.height * 0.1
        if showsTitle {
            // Center the native text cell itself; a fixed taller frame leaves
            // its top-aligned text visually above the icon and count badge.
            let titleHeight = ceil(label.cell?.cellSize.height ?? label.intrinsicContentSize.height)*contentScale
            let titleEnd = hasCount ? bounds.width-10*contentScale-countWidth-8*contentScale : bounds.width-10*contentScale
            let gap: CGFloat = (button.isLaunchpadGrid ? 5 : 6)*contentScale
            let available = max(0,titleEnd-iconInset-iconSize-gap)
            let titleWidth = button.isLaunchpadGrid
                ? min(available,ceil(label.cell?.cellSize.width ?? label.intrinsicContentSize.width)*contentScale) : available
            let iconX = button.isLaunchpadGrid ? bounds.midX-(iconSize+gap+titleWidth)/2 : iconInset
            iconView.frame = NSRect(x: iconX,y: (bounds.height-iconSize)/2,width: iconSize,height: iconSize)
            label.frame = NSRect(x: iconX+iconSize+gap,y: (bounds.height-titleHeight)/2,width: titleWidth,height: titleHeight)
            windowCount.frame = NSRect(x: bounds.width-10*contentScale-countWidth,y: (bounds.height-countWidth)/2,width: countWidth,height: countWidth)
        } else {
            let x = button.text.isEmpty && !hasCount ? (bounds.width-iconSize)/2 : iconInset
            iconView.frame = NSRect(x: x,y: (bounds.height-iconSize)/2,width: iconSize,height: iconSize)
            windowCount.frame = NSRect(x: bounds.width-10*contentScale-countWidth,y: (bounds.height-countWidth)/2,width: countWidth,height: countWidth)
        }
        // Text cells retain their original coordinate system (including native
        // padding); only the optical material must avoid ancestor scaling.
        label.bounds = NSRect(origin:.zero,size:NSSize(width:label.frame.width/contentScale,height:label.frame.height/contentScale))
        windowCount.bounds = NSRect(origin:.zero,size:NSSize(width:windowCount.frame.width/contentScale,height:windowCount.frame.height/contentScale))
        if button.fillsControlWithIcon {
            iconView.frame = bounds
            iconView.layer?.mask = TemplateCapsule.mask(in: iconView.bounds)
            label.isHidden = true; windowCount.isHidden = true
        } else { iconView.layer?.mask = nil } // Cropped artwork retains its own four corners.
        frost?.isHidden = button.fillsControlWithIcon
        edge.isHidden = style.usesLiquidGlass || useFloatingMaterial || customContour || button.fillsControlWithIcon
        surfaceOverlay.isHidden = style.usesLiquidGlass || button.fillsControlWithIcon ||
            (useFloatingMaterial && !(button.isHighlighted || button.hovered))
        floatingSurface?.isHidden = button.fillsControlWithIcon
        windowCount.updateBorder(outerRadius: radius,outerHeight: bounds.height,circular: circular,dark: style.dark)
        contentState = state
    }
}
