import AppKit

// Shared standard-material surface for capsules and preview panels. No Glass/EDR effects.
final class MaterialSurface: NSVisualEffectView {
    private let tint = NSView()
    private var maskSize = CGSize.zero
    private var maskRadius: CGFloat = -1
    private var maskContinuous = true
    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .menu; state = .active; blendingMode = .behindWindow
        tint.wantsLayer = true; tint.frame = bounds
        tint.autoresizingMask = [.width,.height]; addSubview(tint)
    }
    required init?(coder: NSCoder) { fatalError() }
    var tintColor = NSColor.clear {
        didSet { tint.layer?.backgroundColor = tintColor.cgColor }
    }
    func setShape(radius: CGFloat, continuous: Bool = true) {
        guard bounds.size != maskSize || radius != maskRadius || continuous != maskContinuous else { return }
        maskSize = bounds.size; maskRadius = radius; maskContinuous = continuous
        tint.layer?.cornerRadius = radius
        tint.layer?.cornerCurve = continuous ? .continuous : .circular
        maskImage = NSImage(size: bounds.size,flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let shape = CALayer(); shape.frame = rect; shape.backgroundColor = NSColor.white.cgColor
            shape.cornerRadius = radius; shape.cornerCurve = continuous ? .continuous : .circular
            shape.render(in: context)
            return true
        }
    }
}

// A quiet separator, matching the low-contrast edge of a native text field.
// All effects and layouts use this same SDR rim and lighter outer transition.
final class SoftEdgeView: NSView {
    private let edge = CAGradientLayer()
    private let ring = CALayer()
    private let fade = CAGradientLayer()
    private let fadeRing = CALayer()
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
    func update(size: CGSize, radius: CGFloat, continuous: Bool, dark: Bool, scale: CGFloat) {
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
        // transition into the existing shadow without darkening the core stroke.
        fade.frame = bounds.insetBy(dx: -pixel,dy: -pixel)
        fade.contentsScale = scale; fadeRing.contentsScale = scale
        fadeRing.frame = fade.bounds; fadeRing.cornerRadius = radius+pixel
        fadeRing.cornerCurve = continuous ? .continuous : .circular
        fadeRing.borderWidth = pixel
        fade.colors = strengths.map { ink.withAlphaComponent(min(1,$0*0.35*contrast)).cgColor }
        CATransaction.commit()
    }
}

// App artwork must keep its original colors and orientation over vibrant materials.
private final class AppIconView: NSImageView {
    override var allowsVibrancy: Bool { false }
}

// Draw the count at its measured width, without NSTextField cell insets clipping digits.
final class WindowCountView: NSView {
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 11,weight: .semibold)
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    var count = 1 { didSet { needsDisplay = true } }
    var textColor = NSColor.labelColor { didSet { needsDisplay = true } }
    override var allowsVibrancy: Bool { false }
    static func width(for count: Int) -> CGFloat {
        max(16,ceil((String(count) as NSString).size(withAttributes: [.font: font]).width) + 6)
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
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font,.foregroundColor: textColor]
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
        let selected: Bool
        let parked: Bool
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
    override init(frame: NSRect) {
        super.init(frame: frame); wantsLayer = true
        clipsToBounds = false
        layer?.addSublayer(softShadow)
        surfaceOverlay.wantsLayer = true
        surfaceOverlay.layer?.addSublayer(fill)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        label.lineBreakMode = .byTruncatingTail; label.maximumNumberOfLines = 1
        addSubview(surfaceOverlay); addSubview(iconView); addSubview(label); addSubview(windowCount)
        windowCount.setAccessibilityElement(false)
        edge.setAccessibilityElement(false); addSubview(edge)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    var usesNativeFrost: Bool { frost?.material == .menu && frost?.maskImage != nil }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance(); contentState = nil
    }
    func update(button: TaskButton) {
        let backingScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let state = ContentState(bounds: button.bounds,style: button.style,
            icon: button.icon.map(ObjectIdentifier.init),template: button.icon?.isTemplate == true,
            text: button.text,count: button.count,merged: button.isMergedApp,compact: button.compactContent,roundedSquare: button.roundedSquare,
            selected: button.selected,parked: button.parked,hovered: button.hovered,pressed: button.isHighlighted,
            scale: backingScale,contrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
            accent: NSColor.controlAccentColor.cgColor)
        guard contentState != state else { return }
        frame = button.bounds
        let style = button.style
        bounds = NSRect(x: 0,y: 0,width: button.bounds.width/style.size.scale,height: button.bounds.height/style.size.scale)
        let circular = !button.roundedSquare && abs(bounds.width-bounds.height) < 2
        let radius = style.layout.cornerRadius(for: bounds.size,roundedSquare: button.roundedSquare)
        appearance = style.appearance
        CATransaction.begin(); CATransaction.setDisableActions(true)
        softShadow.frame = bounds; softShadow.isHidden = style.shadowOpacity == 0
        softShadow.shadowPath = CGPath(roundedRect: bounds,cornerWidth: radius,cornerHeight: radius,transform: nil)
        softShadow.shadowColor = NSColor.black.cgColor
        softShadow.shadowOpacity = style.shadowOpacity
        softShadow.shadowRadius = 5.5; softShadow.shadowOffset = CGSize(width: 0,height: -1.5)
        surfaceOverlay.frame = bounds
        surfaceOverlay.layer?.cornerRadius = radius
        surfaceOverlay.layer?.cornerCurve = circular ? .circular : .continuous
        fill.frame = bounds; fill.cornerRadius = radius
        fill.cornerCurve = circular ? .circular : .continuous
        fill.backgroundColor = style.interactionFill(selected: button.selected,pressed: button.isHighlighted,hovered: button.hovered).cgColor
        CATransaction.commit()
        if let material = style.controlMaterial {
            if frost == nil {
                let surface = MaterialSurface(frame: bounds)
                addSubview(surface,positioned: .below,relativeTo: surfaceOverlay); frost = surface
            }
            frost?.material = material; frost?.tintColor = style.controlTint
            frost?.frame = bounds; frost?.setShape(radius: radius,continuous: !circular)
        } else {
            frost?.removeFromSuperview(); frost = nil
        }
        edge.update(size: bounds.size,radius: radius,continuous: !circular,dark: style.dark,
                    scale: backingScale)
        iconView.image = button.icon
        iconView.contentTintColor = button.icon?.isTemplate == true ? (button.isHighlighted ? .controlAccentColor : .labelColor) : nil
        let showsTitle = !button.compactContent && !button.text.isEmpty
        let hasCount = button.count > 1
        let title = showsTitle ? (button.parked ? "↓ " : "") + button.text : ""
        label.stringValue = title
        label.font = .systemFont(ofSize: 12,weight: button.selected ? .semibold : .medium)
        label.textColor = button.parked ? .secondaryLabelColor : (button.selected || button.isHighlighted ? .controlAccentColor : .labelColor)
        label.isHidden = title.isEmpty
        windowCount.count = button.count
        windowCount.isHidden = !hasCount
        let countWidth = hasCount ? WindowCountView.width(for: button.count) : 0
        let iconSize: CGFloat = button.isMergedApp || hasCount ? 20 : 16
        if showsTitle {
            // Center the native text cell itself; a fixed taller frame leaves
            // its top-aligned text visually above the icon and count badge.
            let titleHeight = ceil(label.cell?.cellSize.height ?? label.intrinsicContentSize.height)
            iconView.frame = NSRect(x: 10,y: (bounds.height-iconSize)/2,width: iconSize,height: iconSize)
            let titleX = 16 + iconSize
            label.frame = NSRect(x: titleX,y: (bounds.height-titleHeight)/2,width: max(0,bounds.width-titleX-10-countWidth-(countWidth > 0 ? 8 : 0)),height: titleHeight)
            windowCount.frame = NSRect(x: bounds.width-10-countWidth,y: (bounds.height-countWidth)/2,width: countWidth,height: countWidth)
        } else {
            let width = iconSize + (hasCount ? 6 + countWidth : 0)
            let x = (bounds.width-width)/2
            iconView.frame = NSRect(x: x,y: (bounds.height-iconSize)/2,width: iconSize,height: iconSize)
            windowCount.frame = NSRect(x: x+iconSize+6,y: (bounds.height-countWidth)/2,width: countWidth,height: countWidth)
        }
        windowCount.updateBorder(outerRadius: radius,outerHeight: bounds.height,circular: circular,dark: style.dark)
        contentState = state
    }
}
