import AppKit
import TaskbarCore

enum BarMetrics {
    static let standardHeight: CGFloat = 32
    static let glassControlHeight: CGFloat = 32
    static let shadowInset: CGFloat = 8
    static let glassHeight = glassControlHeight + 2*shadowInset
    static let glassSpacing: CGFloat = 8
}

// A narrow specular accent above the native material. AppKit owns refraction and
// density; this supplies the requested brighter rim on nonactivating panels.
private final class CapsuleEdgeHighlight: NSView {
    var dark = false { didSet { needsDisplay = true } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
              bounds.height > 2 else { return }
        let outer = bounds.insetBy(dx: 0.5,dy: 0.5)
        let inner = outer.insetBy(dx: 1,dy: 1)
        let rim = NSBezierPath(roundedRect: outer,xRadius: outer.height/2,yRadius: outer.height/2)
        rim.append(NSBezierPath(roundedRect: inner,xRadius: inner.height/2,yRadius: inner.height/2))
        rim.windingRule = .evenOdd
        // Light catches the upper-left and lower-right arcs; the middle fades out.
        let bright = NSColor.white.withAlphaComponent(dark ? 0.55 : 0.85)
        let faint = NSColor.white.withAlphaComponent(0.03)
        let returnLight = NSColor.white.withAlphaComponent(dark ? 0.35 : 0.55)
        NSGradient(colorsAndLocations: (bright,0),(faint,0.38),(faint,0.62),(returnLight,1))?
            .draw(in: rim,angle: -45)
    }
}

@available(macOS 26.0, *)
private final class ControlGlassSurface: NSGlassEffectView {
    let iconView = NSImageView()
    let label = NSTextField(labelWithString: "")
    let edgeHighlight = CapsuleEdgeHighlight()
    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = false
        style = .regular
        // Public macOS 27 API, dynamically dispatched because the installed SDK is 26.
        // Keep the regular native material on 26; do not emulate refraction or highlights.
        if #available(macOS 27.0, *) {
            let setter = NSSelectorFromString("setEffectIsInteractive:")
            if responds(to: setter) {
                typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
                unsafeBitCast(method(for: setter),to: Setter.self)(self,setter,true)
            }
        }
        let content = NSView(frame: bounds); contentView = content
        iconView.imageScaling = .scaleProportionallyUpOrDown
        label.font = .systemFont(ofSize: 12,weight: .medium)
        label.lineBreakMode = .byTruncatingTail; label.maximumNumberOfLines = 1
        content.addSubview(iconView); content.addSubview(label)
        edgeHighlight.setAccessibilityElement(false)
        content.addSubview(edgeHighlight)
    }
    required init?(coder: NSCoder) { fatalError() }
    // The parent NSButton owns interaction and accessibility; decorative children
    // must not swallow clicks, hover tracking, or expose duplicate controls.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func update(button: TaskButton) {
        frame = button.bounds; cornerRadius = bounds.height/2
        edgeHighlight.frame = bounds; edgeHighlight.dark = button.dark
        appearance = NSAppearance(named: button.dark ? .darkAqua : .aqua)
        // Leave material density entirely to macOS (26 clear/tinted, 27 slider).
        // Selection/press feedback belongs to the foreground, not a glass tint override.
        tintColor = nil
        iconView.image = button.icon; iconView.contentTintColor = button.isHighlighted ? .controlAccentColor : .labelColor
        let title = bounds.width > 70 ? (button.parked ? "↓ " : "") + button.text : (button.count > 1 ? String(button.count) : "")
        label.stringValue = title
        label.font = .systemFont(ofSize: 12,weight: button.selected ? .semibold : .medium)
        label.textColor = button.parked ? .secondaryLabelColor : (button.selected || button.isHighlighted ? .controlAccentColor : .labelColor)
        label.isHidden = title.isEmpty
        if bounds.width > 70 {
            iconView.frame = NSRect(x: 10,y: (bounds.height-16)/2,width: 16,height: 16)
            label.frame = NSRect(x: 32,y: (bounds.height-17)/2,width: max(0,bounds.width-42),height: 17)
        } else {
            let textWidth = title.isEmpty ? 0 : label.intrinsicContentSize.width
            let width = 16 + (title.isEmpty ? 0 : 4 + textWidth)
            let x = (bounds.width-width)/2
            iconView.frame = NSRect(x: x,y: (bounds.height-16)/2,width: 16,height: 16)
            label.frame = NSRect(x: x+20,y: (bounds.height-17)/2,width: textWidth,height: 17)
        }
    }
}

final class TaskButton: NSButton {
    var icon: NSImage?
    var text = ""
    var count = 1
    var selected = false
    var parked = false
    var dark = true
    var hovered = false
    private(set) var liquidGlass = false
    private var glassSurface: NSView?
    var clicked: (() -> Void)?
    var enter: (() -> Void)?
    var leave: (() -> Void)?
    var context: (() -> NSMenu)?
    private var tracking: NSTrackingArea?
    init() {
        super.init(frame: .zero)
        clipsToBounds = false
        isBordered = false; bezelStyle = .regularSquare; focusRingType = .none
        target = self; action = #selector(invoke)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }
    func applyStyle(liquidGlass requested: Bool) {
        var glass = false
        if #available(macOS 26.0, *) { glass = requested }
        if liquidGlass != glass {
            setButtonType(.momentaryPushIn)
            liquidGlass = glass
        }
        if #available(macOS 26.0, *), glass {
            isBordered = false; title = ""; image = nil
            if glassSurface == nil {
                let surface = ControlGlassSurface(frame: bounds)
                surface.setAccessibilityElement(false)
                addSubview(surface); glassSurface = surface
            }
            (glassSurface as? ControlGlassSurface)?.update(button: self)
        } else {
            glassSurface?.removeFromSuperview(); glassSurface = nil
            isBordered = false; bezelStyle = .regularSquare
            image = nil; title = ""; state = .off; bezelColor = nil; appearance = nil
        }
        needsDisplay = true
    }
    var hasGlassSurface: Bool { glassSurface?.superview === self }
    var glassUsesSystemOpacity: Bool {
        if #available(macOS 26.0, *), let glass = glassSurface as? NSGlassEffectView {
            return glass.tintColor == nil && glass.alphaValue == 1 && glass.style == .regular
        }
        return false
    }
    var hasInteractiveGlass: Bool {
        guard let surface = glassSurface else { return false }
        let getter = NSSelectorFromString("effectIsInteractive")
        guard surface.responds(to: getter) else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(surface.method(for: getter),to: Getter.self)(surface,getter)
    }
    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        if #available(macOS 26.0, *), liquidGlass { (glassSurface as? ControlGlassSurface)?.update(button: self) }
    }
    @objc private func invoke() { clicked?() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited,.activeAlways,.inVisibleRect], owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); hovered = true; applyStyle(liquidGlass: liquidGlass); enter?() }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); hovered = false; applyStyle(liquidGlass: liquidGlass); leave?() }
    override func rightMouseDown(with event: NSEvent) { if let menu = context?() { NSMenu.popUpContextMenu(menu, with: event, for: self) } }
    override func draw(_ dirtyRect: NSRect) {
        if liquidGlass { return }
        let ink = dark ? NSColor.white : .black
        if hovered || selected {
            ink.withAlphaComponent(selected ? 0.16 : 0.09).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 2), xRadius: 4, yRadius: 4).fill()
        }
        if selected {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: 7,y: 0,width: bounds.width-14,height: 2), xRadius: 1,yRadius: 1).fill()
        } else if parked {
            ink.withAlphaComponent(0.55).setFill()
            NSBezierPath(roundedRect: NSRect(x: 9,y: 1,width: 14,height: 2), xRadius: 1,yRadius: 1).fill()
        }
        icon?.draw(in: NSRect(x: 8,y: 8,width: 16,height: 16), from: .zero, operation: .sourceOver, fraction: parked ? 0.65 : 1)
        let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingTail
        let shadow = NSShadow(); shadow.shadowColor = (dark ? NSColor.black : .white).withAlphaComponent(0.7); shadow.shadowBlurRadius = 2
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: selected ? .medium : .regular),
            .foregroundColor: ink.withAlphaComponent(parked ? 0.7 : 1), .paragraphStyle: paragraph, .shadow: shadow]
        if bounds.width > 70 { text.draw(in: NSRect(x: 31,y: 8,width: bounds.width-38,height: 16), withAttributes: attributes) }
        else if count > 1 { "\(count)".draw(in: NSRect(x: 26,y: 10,width: 14,height: 13), withAttributes: [.font: NSFont.systemFont(ofSize: 9,weight: .semibold), .foregroundColor: ink]) }
    }
}

private final class MaterialTint: NSView {
    var color = NSColor.clear { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) { color.setFill(); bounds.fill() }
}

final class TaskbarBackground: NSView {
    let controls = NSView()
    private var backdrop: NSView?
    private var tint: MaterialTint?
    private(set) var liquidGlass = false
    private(set) var materialOpacity: CGFloat?
    private var dark = true
    private var solid = false
    private var floating = false
    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = false; controls.clipsToBounds = false
        controls.autoresizingMask = [.width,.height]
        addSubview(controls)
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(dark: Bool, opacity: Double, liquidGlass: Bool, floating: Bool = false) {
        self.dark = dark
        var useGlass = false
        if #available(macOS 26.0, *) { useGlass = liquidGlass }
        materialOpacity = useGlass ? nil : opacity
        // Native Glass adapts its own accessibility rendering too.
        solid = !useGlass && NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if backdrop == nil || self.liquidGlass != useGlass || self.floating != floating {
            controls.removeFromSuperview()
            backdrop?.removeFromSuperview()
            tint = nil
            let effect: NSView
            if #available(macOS 26.0, *), useGlass {
                // One glass plane: the capsules themselves. A material-free container
                // batches their lighting/shadows without adding glass beneath glass.
                let container = NSGlassEffectContainerView(frame: bounds)
                container.spacing = 0; container.clipsToBounds = false
                container.contentView = controls
                if floating { effect = container }
                else {
                    let strip = NSGlassEffectView(frame: bounds)
                    strip.style = .regular; strip.tintColor = nil
                    strip.contentView = container
                    effect = strip
                }
            } else {
                let blur = NSVisualEffectView(frame: bounds)
                blur.material = .menu
                blur.blendingMode = .behindWindow; blur.state = .active
                let tintView = MaterialTint(frame: bounds)
                tintView.autoresizingMask = [.width,.height]; blur.addSubview(tintView)
                tint = tintView
                effect = blur
            }
            effect.autoresizingMask = [.width,.height]
            addSubview(effect,positioned: .below,relativeTo: nil)
            backdrop = effect; self.liquidGlass = useGlass; self.floating = floating
            if !useGlass { addSubview(controls) }
        }
        controls.frame = bounds
        backdrop?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        // Never fade an effect view: that mixes the original sharp desktop back
        // into the filtered result. Density belongs to tint, not compositing alpha.
        backdrop?.alphaValue = 1
        let color = (dark ? NSColor.black : .white).withAlphaComponent(opacity)
        tint?.color = color
        backdrop?.isHidden = solid
        needsDisplay = true
    }
    var effectAlpha: CGFloat { backdrop?.alphaValue ?? 0 }
    var glassUsesSystemOpacity: Bool {
        if #available(macOS 26.0, *), let container = glassContainer {
            let strip = backdrop as? NSGlassEffectView
            return (strip == nil || (strip?.tintColor == nil && strip?.alphaValue == 1)) && container.contentView === controls && container.alphaValue == 1 &&
                controls.subviews.compactMap { $0 as? TaskButton }.allSatisfy(\.glassUsesSystemOpacity)
        }
        return false
    }
    var hasGlassContainer: Bool {
        if #available(macOS 26.0, *) { return glassContainer != nil }
        return false
    }
    @available(macOS 26.0, *) private var glassContainer: NSGlassEffectContainerView? {
        (backdrop as? NSGlassEffectContainerView) ?? ((backdrop as? NSGlassEffectView)?.contentView as? NSGlassEffectContainerView)
    }
    override func draw(_ dirtyRect: NSRect) {
        if solid { (dark ? NSColor.black : .white).setFill(); bounds.fill() }
    }
}

final class BarPanel: NSPanel {
    let background = TaskbarBackground()
    let gear = TaskButton()
    let rescue = TaskButton()
    var buttons: [TaskButton] = []
    var groups = Set<String>()
    var displayID: UInt32
    init(display: DisplayState) {
        displayID = display.geometry.id
        super.init(contentRect: NSRect(x: display.screen.frame.minX,y: display.screen.frame.minY,width: display.screen.frame.width,height: 32),
                   styleMask: [.borderless,.nonactivatingPanel], backing: .buffered, defer: false)
        title = "Mac Taskbar"; identifier = NSUserInterfaceItemIdentifier("taskbar-\(displayID)")
        level = .statusBar; isOpaque = false; backgroundColor = .clear; hasShadow = false
        hidesOnDeactivate = false; isFloatingPanel = true; becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces,.stationary,.ignoresCycle]
        isMovable = false; animationBehavior = .none
        background.frame = NSRect(origin: .zero,size: frame.size); contentView = background
        gear.icon = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings")
        gear.setAccessibilityLabel("Taskbar settings"); gear.identifier = NSUserInterfaceItemIdentifier("taskbar-settings")
        rescue.icon = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: "Restore all parked windows")
        rescue.setAccessibilityLabel("Restore all parked windows")
        background.controls.addSubview(gear); background.controls.addSubview(rescue)
    }
    func configureFrame(display: DisplayState, floating: Bool) {
        let target = NSRect(x: display.screen.frame.minX,y: display.screen.frame.minY,width: display.screen.frame.width,
                            height: floating ? BarMetrics.glassHeight : BarMetrics.standardHeight)
        if frame != target { setFrame(target,display: true); background.frame = NSRect(origin: .zero,size: target.size) }
        // Let the window server draw its native shadow, with transparent space around
        // the capsule silhouettes. No custom shadow color, radius, or border stroke.
        hasShadow = floating
    }
    func containsControl(at point: NSPoint) -> Bool {
        (buttons + [gear,rescue]).contains { b in
            !b.isHidden && convertToScreen(b.convert(b.bounds,to: nil)).contains(point)
        }
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class PreviewCard: NSView {
    let image = NSImageView()
    let label = NSTextField(labelWithString: "")
    let badge = NSTextField(labelWithString: "")
    let select = NSButton()
    let close = NSButton()
    var choose: (() -> Void)?
    var dismissWindow: (() -> Void)?
    init(title: String, status: String, liquidGlass: Bool = false, dark: Bool = true) {
        super.init(frame: NSRect(x: 0,y: 0,width: 232,height: 178))
        wantsLayer = true; layer?.cornerRadius = liquidGlass ? 14 : 8
        layer?.backgroundColor = (liquidGlass && !dark ? NSColor.black : .white).withAlphaComponent(0.07).cgColor
        image.frame = NSRect(x: 8,y: 34,width: 216,height: 136); image.imageScaling = .scaleProportionallyUpOrDown
        label.frame = NSRect(x: 10,y: 9,width: 186,height: 18); label.stringValue = title
        label.font = .systemFont(ofSize: liquidGlass ? 12 : 11,weight: liquidGlass ? .medium : .regular)
        label.textColor = liquidGlass ? .labelColor : .white; label.lineBreakMode = .byTruncatingTail
        badge.frame = NSRect(x: 12,y: 88,width: 208,height: 30); badge.stringValue = status
        badge.font = .systemFont(ofSize: 11); badge.textColor = liquidGlass ? .secondaryLabelColor : .lightGray; badge.alignment = .center
        select.frame = bounds; select.isTransparent = true; select.target = self; select.action = #selector(chosen)
        select.setAccessibilityLabel("Activate \(title)")
        close.frame = NSRect(x: 200,y: 5,width: 26,height: 25); close.bezelStyle = .inline
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close \(title)")
        close.contentTintColor = .white; close.target = self; close.action = #selector(closed)
        if #available(macOS 26.0, *), liquidGlass {
            // The chooser already owns the glass surface; its close glyph is content.
            close.bezelStyle = .circular; close.controlSize = .small; close.isBordered = false
            close.borderShape = .circle
            close.contentTintColor = .labelColor; close.tintProminence = .none
        }
        close.setAccessibilityLabel("Close \(title)")
        addSubview(image); addSubview(badge); addSubview(label); addSubview(select); addSubview(close)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func chosen() { choose?() }
    @objc private func closed() { dismissWindow?() }
}

@MainActor final class PreviewController {
    private(set) var panel: NSPanel?
    private var generation = UUID()
    func hide() { panel?.orderOut(nil); panel = nil; generation = UUID() }
    var containsMouse: Bool { panel?.frame.contains(NSEvent.mouseLocation) ?? false }
    func show(windows: [TrackedWindow], anchor: NSRect, screen: NSScreen, snapshots: SnapshotService,
              parked: Set<WindowIdentity>, liquidGlass: Bool, dark: Bool,
              choose: @escaping (TrackedWindow) -> Void, close: @escaping (TrackedWindow) -> Void) {
        hide(); guard !windows.isEmpty else { return }
        let token = generation
        let columns = min(windows.count, max(1, Int((screen.visibleFrame.width-24)/240)))
        let rows = Int(ceil(Double(windows.count)/Double(columns)))
        let width = CGFloat(columns)*240+8
        let height = min(CGFloat(rows)*186+8, screen.visibleFrame.height-80)
        let p = NSPanel(contentRect: NSRect(x: min(max(anchor.midX-width/2,screen.frame.minX+8),screen.frame.maxX-width-8),
                                           y: anchor.maxY+8,width: width,height: height),
                        styleMask: [.borderless,.nonactivatingPanel], backing: .buffered, defer: false)
        p.title = "Window previews"; p.level = .popUpMenu; p.isOpaque = false; p.backgroundColor = .clear
        p.appearance = NSAppearance(named: liquidGlass && !dark ? .aqua : .darkAqua)
        p.hasShadow = true; p.hidesOnDeactivate = false; p.collectionBehavior = [.canJoinAllSpaces,.transient,.ignoresCycle]
        let root = NSView(frame: NSRect(origin: .zero,size: p.frame.size))
        if #available(macOS 26.0, *), liquidGlass {
            let glass = NSGlassEffectView(frame: root.bounds)
            glass.cornerRadius = 20; glass.style = .regular; glass.contentView = root
            p.contentView = glass
        } else {
            root.wantsLayer = true
            root.layer?.backgroundColor = NSColor(calibratedWhite: 0.09,alpha: 0.98).cgColor; root.layer?.cornerRadius = 12
            p.contentView = root
        }
        let scroll = NSScrollView(frame: root.bounds.insetBy(dx: 4,dy: 4)); scroll.drawsBackground = false
        scroll.hasVerticalScroller = CGFloat(rows)*186 > height; scroll.autohidesScrollers = true
        let document = NSView(frame: NSRect(x: 0,y: 0,width: width-8,height: CGFloat(rows)*186))
        for (i, window) in windows.enumerated() {
            let card = PreviewCard(title: window.title, status: snapshots.permitted ? "Preview unavailable" : "Allow Screen Recording for previews",liquidGlass: liquidGlass,dark: dark)
            card.frame.origin = CGPoint(x: CGFloat(i % columns)*240+4,y: CGFloat(rows-1-i/columns)*186+4)
            card.choose = { [weak self] in self?.hide(); choose(window) }
            card.dismissWindow = { [weak self] in self?.hide(); close(window) }
            document.addSubview(card)
            Task {
                let image = parked.contains(window.identity) ? snapshots.cached(window.identity) : await snapshots.capture(window.identity)
                guard self.generation == token else { return }
                card.image.image = image; card.badge.isHidden = image != nil
            }
        }
        scroll.documentView = document; root.addSubview(scroll)
        panel = p; p.orderFrontRegardless()
    }
}

@MainActor final class WindowAnimation {
    private var panels: [NSPanel] = []
    func cover(image: NSImage, rect: CGRect) -> NSPanel {
        let p = NSPanel(contentRect: Geometry.appKitRect(rect,primaryHeight: DisplayState.primaryHeight),
                        styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue+1)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces,.transient,.ignoresCycle]; p.animationBehavior = .none
        let view = NSImageView(frame: NSRect(origin: .zero,size: p.frame.size)); view.image = image
        view.imageScaling = .scaleAxesIndependently; view.autoresizingMask = [.width,.height]; p.contentView = view
        panels.append(p); p.orderFrontRegardless(); return p
    }
    func animate(_ panel: NSPanel, to rect: NSRect, fading: Bool, completion: @escaping () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.23; context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(rect,display: true)
            if fading { panel.animator().alphaValue = 0.2 }
        } completionHandler: { completion() }
    }
    func remove(_ panel: NSPanel) { panel.orderOut(nil); panels.removeAll { $0 === panel } }
    func removeAll() { panels.forEach { $0.orderOut(nil) }; panels.removeAll() }
}
