import AppKit
import QuartzCore
import TaskbarCore

enum PreviewAction {
    case quitApp, closeWindow, minimizeWindow, newWindow
    var symbol: String {
        switch self {
        case .quitApp: return "power"
        case .closeWindow: return "xmark"
        case .minimizeWindow: return "minus"
        case .newWindow: return "plus"
        }
    }
    // Center the visible ink of the 9-point SF Symbols within the colored dots.
    // NSButton is flipped: positive y moves down. Glyph image boxes include
    // different side and baseline padding.
    var symbolOffset: NSPoint {
        switch self {
        case .quitApp: return NSPoint(x: 0.25,y: -0.25)
        case .closeWindow: return NSPoint(x: 0.75,y: -0.75)
        case .minimizeWindow: return NSPoint(x: 0.5,y: -0.25)
        case .newWindow: return NSPoint(x: 0.5,y: -0.25)
        }
    }
    var color: NSColor {
        switch self {
        case .quitApp: return NSColor(srgbRed: 0.78,green: 0.18,blue: 0.90,alpha: 1)
        case .closeWindow: return NSColor(srgbRed: 1,green: 0.36,blue: 0.33,alpha: 1)
        case .minimizeWindow: return NSColor(srgbRed: 1,green: 0.78,blue: 0.10,alpha: 1)
        case .newWindow: return NSColor(srgbRed: 0,green: 0.52,blue: 1,alpha: 1)
        }
    }
}

private final class PreviewWindowSymbol: NSImageView {
    override var allowsVibrancy: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// One always-colored SDR face for all four NSButtons. Window-widget bezels
// depend on key-window state and cannot give this inactive panel consistent ink.
final class PreviewActionButton: NSButton {
    let kind: PreviewAction
    private let glyph = PreviewWindowSymbol()
    var symbolsVisible = false { didSet { updateSymbolVisibility() } }
    private var hovered = false
    private var tracking: NSTrackingArea?
    private var circle: NSRect { NSRect(x: (bounds.width-14)/2,y: (bounds.height-14)/2,width: 14,height: 14) }
    override var allowsVibrancy: Bool { false }
    init(kind: PreviewAction) {
        self.kind = kind
        super.init(frame: NSRect(x: 0,y: 0,width: 20,height: 24))
        isBordered = false; title = ""; setButtonType(.momentaryPushIn)
        glyph.frame = NSRect(x: 5.5+kind.symbolOffset.x,y: 7.5+kind.symbolOffset.y,width: 9,height: 9)
        glyph.image = NSImage(systemSymbolName: kind.symbol,accessibilityDescription: nil)
        glyph.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9,weight: .semibold)
        glyph.contentTintColor = NSColor(srgbRed: 0.10,green: 0.10,blue: 0.12,alpha: 0.85)
        glyph.imageScaling = .scaleProportionallyUpOrDown
        glyph.setAccessibilityElement(false); addSubview(glyph)
        updateSymbolVisibility()
        focusRingType = .default
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isEnabled: Bool {
        didSet { updateSymbolVisibility(); needsDisplay = true }
    }
    private func updateSymbolVisibility() {
        glyph.isHidden = !symbolsVisible
        glyph.alphaValue = isEnabled ? 1 : 0.65
    }
    override func draw(_ dirtyRect: NSRect) {
        let color = isHighlighted ? kind.color.blended(withFraction: 0.16,of: .black)! :
            (hovered && isEnabled ? kind.color.blended(withFraction: 0.10,of: .white)! : kind.color)
        color.withAlphaComponent(isEnabled ? 1 : 0.40).setFill()
        NSBezierPath(ovalIn: circle).fill()
        let pixel = 1/(window?.backingScaleFactor ?? 2)
        let rim = NSBezierPath(ovalIn: circle.insetBy(dx: pixel/2,dy: pixel/2)); rim.lineWidth = pixel
        NSColor.black.withAlphaComponent(isEnabled ? 0.12 : 0.05).setStroke(); rim.stroke()
    }
    override func highlight(_ flag: Bool) { super.highlight(flag); needsDisplay = true }
    override func drawFocusRingMask() { NSBezierPath(ovalIn: circle).fill() }
    override var focusRingMaskBounds: NSRect { circle }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,options: [.mouseEnteredAndExited,.activeAlways,.inVisibleRect],owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
}

final class PreviewActionBar: NSView {
    static let width: CGFloat = 92
    let quit = PreviewActionButton(kind: .quitApp)
    let close = PreviewActionButton(kind: .closeWindow)
    let minimize = PreviewActionButton(kind: .minimizeWindow)
    let newWindow = PreviewActionButton(kind: .newWindow)
    var perform: ((PreviewAction) -> Void)?
    private(set) var isPresented = false
    func setPresented(_ presented: Bool, animated: Bool = true) {
        guard isPresented != presented else { return }
        isPresented = presented
        guard let layer else { return }
        let target: Float = presented ? 1 : 0
        let previous = layer.presentation()?.opacity ?? layer.opacity
        layer.removeAnimation(forKey: "preview-action-reveal")
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.opacity = target
        CATransaction.commit()
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let reveal = CABasicAnimation(keyPath: "opacity")
        reveal.fromValue = previous
        reveal.toValue = target
        reveal.duration = presented ? 0.13 : 0.10
        reveal.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(reveal,forKey: "preview-action-reveal")
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        isPresented ? super.hitTest(point) : nil
    }
    init(appName: String, title: String, style: TaskbarStyle) {
        super.init(frame: NSRect(x: 0,y: 0,width: Self.width,height: 28))
        wantsLayer = true
        layer?.opacity = 0
        let surface = MaterialSurface(frame: bounds); surface.setShape(radius: 14)
        surface.renderingMode = style.renderingMode; surface.interactive = true
        surface.tintColor = style.tintColor; addSubview(surface)
        let edge = SoftEdgeView(frame: bounds)
        edge.update(size: bounds.size,radius: 14,continuous: true,dark: style.dark,scale: NSScreen.main?.backingScaleFactor ?? 2)
        edge.isHidden = style.usesLiquidGlass
        addSubview(edge)
        for (i,button) in [quit,close,minimize,newWindow].enumerated() {
            button.frame.origin = NSPoint(x: 6+CGFloat(i)*20,y: 2)
            button.target = self; button.action = #selector(invoke(_:))
            surface.addContent(button)
        }
        for (button,label) in [(quit,"Quit \(appName)"),(close,"Close \(title)"),
                               (minimize,"Minimize \(title)"),(newWindow,"New window in \(appName)")] {
            button.setAccessibilityLabel(label); button.toolTip = label
        }
        for button in [quit,close,minimize,newWindow] { button.symbolsVisible = true }
        newWindow.isEnabled = false
        newWindow.toolTip = "Checking whether this app offers New Window…"
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func invoke(_ sender: PreviewActionButton) { perform?(sender.kind) }
}

// Nonblocking tracking lets the safety deadline run even while a click is held.
final class PreviewSelectionButton: NSButton {
    var pressBegan: (() -> Void)?
    var pressCancelled: (() -> Void)?
    private var pressing = false
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressing = true; highlight(true); pressBegan?()
    }
    override func mouseDragged(with event: NSEvent) {
        guard pressing else { return }
        let inside = bounds.contains(convert(event.locationInWindow,from:nil))
        highlight(inside)
        if !inside { pressCancelled?() }
    }
    override func mouseUp(with event: NSEvent) {
        guard pressing else { return }
        pressing = false; highlight(false)
        if isEnabled, window != nil, !isHidden, bounds.contains(convert(event.locationInWindow,from:nil)) {
            _ = sendAction(action,to:target)
        } else { pressCancelled?() }
    }
}

final class PreviewCard: NSView {
    let identity: WindowIdentity
    let image = NSImageView()
    let badge = NSTextField(labelWithString: "")
    let stateOverlay = NSView()
    let statePill = NSView()
    let stateLabel = NSTextField(labelWithString: "")
    let titleLabel = NSTextField(labelWithString: "")
    let select = PreviewSelectionButton()
    let actions: PreviewActionBar
    private var tracking: NSTrackingArea?
    var choose: (() -> Void)?
    var hoverChanged: ((Bool) -> Void)?
    var pointerInside: Bool {
        guard let window, window.isVisible, !isHidden else { return false }
        return visibleRect.contains(convert(window.convertPoint(fromScreen:NSEvent.mouseLocation),from:nil))
    }
    func selectionContains(_ point: NSPoint) -> Bool {
        guard let window, window.isVisible, !isHidden else { return false }
        let local = convert(window.convertPoint(fromScreen:point),from:nil)
        return hitTest(convert(local,to:superview)) === select
    }
    init(window: TrackedWindow, parked: Bool, status: String, style: TaskbarStyle, size: NSSize, imageHeight: CGFloat) {
        identity = window.identity
        actions = PreviewActionBar(appName: window.appName,title: window.title,style: style)
        super.init(frame: NSRect(origin: .zero,size: size))
        appearance = style.appearance
        let inset = CGFloat(PreviewLayout.cardInset)
        image.frame = NSRect(x: inset,y: inset,width: size.width-2*inset,height: imageHeight)
        actions.frame.origin = NSPoint(x: image.frame.minX+12,y: image.frame.maxY-actions.frame.height-12)
        titleLabel.stringValue = window.title.isEmpty ? window.appName : window.title
        titleLabel.font = .systemFont(ofSize: 12,weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.maximumNumberOfLines = 1
        titleLabel.toolTip = titleLabel.stringValue
        let titleWidth = size.width-2*inset
        let titlePill = NSView(frame: NSRect(x: inset,y: imageHeight+2*inset,width: titleWidth,height: 32))
        let titleSurface = MaterialSurface(frame: titlePill.bounds)
        titleSurface.renderingMode = style.renderingMode
        titleSurface.setShape(radius: 16); titleSurface.tintColor = style.tintColor
        let titleEdge = SoftEdgeView(frame: titlePill.bounds)
        titleEdge.update(size: titlePill.bounds.size,radius: 16,continuous: true,dark: style.dark,scale: NSScreen.main?.backingScaleFactor ?? 2)
        titleEdge.isHidden = style.usesLiquidGlass
        titleLabel.frame = NSRect(x: 12,y: 8,width: titleWidth-24,height: 16)
        titleLabel.alignment = .center
        titlePill.toolTip = titleLabel.stringValue
        titlePill.addSubview(titleSurface); titlePill.addSubview(titleEdge); titleSurface.addContent(titleLabel)
        addSubview(titlePill)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.wantsLayer = true
        image.layer?.cornerRadius = CGFloat(PreviewLayout.imageCornerRadius)
        image.layer?.cornerCurve = .continuous
        image.preferredImageDynamicRange = .standard
        image.layer?.masksToBounds = true
        image.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.06).cgColor
        stateOverlay.frame = image.frame
        stateOverlay.wantsLayer = true
        stateOverlay.layer?.cornerRadius = CGFloat(PreviewLayout.imageCornerRadius)
        stateOverlay.layer?.cornerCurve = .continuous
        stateOverlay.layer?.masksToBounds = true
        stateOverlay.layer?.backgroundColor = (style.dark ? NSColor.black.withAlphaComponent(0.20) : NSColor.white.withAlphaComponent(0.24)).cgColor
        statePill.wantsLayer = true
        statePill.layer?.cornerRadius = 10
        statePill.layer?.cornerCurve = .continuous
        statePill.layer?.backgroundColor = (style.dark ? NSColor.black.withAlphaComponent(0.60) : NSColor.white.withAlphaComponent(0.82)).cgColor
        stateLabel.font = .systemFont(ofSize: 11,weight: .semibold)
        stateLabel.textColor = style.dark ? .white : .black
        stateLabel.alignment = .center
        stateOverlay.addSubview(statePill)
        statePill.addSubview(stateLabel)
        stateOverlay.setAccessibilityElement(false)
        badge.frame = NSRect(x: 18,y: 8+(imageHeight-44)/2,width: size.width-36,height: 44)
        badge.font = .systemFont(ofSize: 11); badge.textColor = .secondaryLabelColor
        badge.alignment = .center; badge.stringValue = status
        badge.maximumNumberOfLines=3; badge.cell?.wraps=true; badge.cell?.usesSingleLineMode=false
        badge.lineBreakMode = .byWordWrapping
        select.frame = image.frame; select.isTransparent = true
        select.target = self; select.action = #selector(chosen)
        addSubview(image); addSubview(stateOverlay); addSubview(badge); addSubview(select); addSubview(actions)
        updateWindowState(window,parked: parked)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,options: [.mouseEnteredAndExited,.activeAlways,.inVisibleRect],owner: self)
        addTrackingArea(area); tracking = area
        if let window {
            actions.setPresented(bounds.contains(convert(window.mouseLocationOutsideOfEventStream,from: nil)),animated: false)
        }
    }
    override func mouseEntered(with event: NSEvent) { actions.setPresented(true); hoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { actions.setPresented(false); hoverChanged?(false) }
    func updateWindowState(_ window: TrackedWindow,parked: Bool) {
        let state = parked ? "Parked" : window.minimized ? "Minimized" : window.appHidden ? "Hidden" : nil
        stateOverlay.isHidden = state == nil
        let name = window.title.isEmpty ? window.appName : window.title
        select.setAccessibilityLabel(state.map { "Activate \(name), \($0.lowercased())" } ?? "Activate \(name)")
        guard let state else { return }
        stateLabel.stringValue = state
        // NSTextFieldCell adds horizontal text insets beyond NSString's ink width.
        // Measuring the complete cell keeps the final letter from being clipped.
        let labelSize = stateLabel.cell?.cellSize ?? stateLabel.fittingSize
        let labelWidth = ceil(labelSize.width), labelHeight = ceil(labelSize.height)
        let pillHeight = max(20,labelHeight+6)
        statePill.frame = NSRect(x: 12,y: 12,width: labelWidth+18,height: pillHeight)
        stateLabel.frame = NSRect(x: 9,y: (pillHeight-labelHeight)/2,width: labelWidth,height: labelHeight)
    }
    @objc private func chosen() { choose?() }
    func applyStyle(_ style: TaskbarStyle) {
        appearance = style.appearance
        stateOverlay.layer?.backgroundColor = (style.dark ? NSColor.black.withAlphaComponent(0.20) : NSColor.white.withAlphaComponent(0.24)).cgColor
        statePill.layer?.backgroundColor = (style.dark ? NSColor.black.withAlphaComponent(0.60) : NSColor.white.withAlphaComponent(0.82)).cgColor
        stateLabel.textColor = style.dark ? .white : .black
    }
}

// Keep material masking and the viewport aligned while a reused popup resizes.
private final class PreviewChrome: NSView {
    // Reserve transparent pixels for a soft compositor shadow. The native
    // NSWindow shadow also adds a sharp rim on current macOS versions.
    static let shadowInset: CGFloat = 32
    private let shadowBacking = NSView()
    private let softShadow = CALayer()
    let scroll = NSScrollView()
    private let surface = MaterialSurface()
    init(frame: NSRect, style: TaskbarStyle) {
        super.init(frame: frame)
        surface.renderingMode = style.renderingMode
        surface.tintColor = style.tintColor
        shadowBacking.wantsLayer = true
        shadowBacking.layer?.addSublayer(softShadow)
        shadowBacking.setAccessibilityElement(false)
        softShadow.shadowColor = NSColor(srgbRed:0,green:0,blue:0,alpha:1).cgColor
        softShadow.shadowOpacity = style.dark ? 0.22 : 0.16
        softShadow.shadowRadius = 12; softShadow.shadowOffset = CGSize(width:0,height:-3)
        softShadow.contentsFormat = .RGBA8Uint
        if #available(macOS 26.0, *) { softShadow.preferredDynamicRange = .standard }
        scroll.drawsBackground = false; scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        addSubview(shadowBacking); addSubview(surface); addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let plate = bounds.insetBy(dx:Self.shadowInset,dy:Self.shadowInset)
        shadowBacking.frame = bounds
        softShadow.frame = shadowBacking.bounds
        let radius = CGFloat(PreviewLayout.plateCornerRadius), inset = CGFloat(PreviewLayout.chromeInset)
        softShadow.shadowPath = CGPath(roundedRect:plate,cornerWidth:radius,cornerHeight:radius,transform:nil)
        surface.frame = plate; surface.setShape(radius: radius)
        scroll.frame = plate.insetBy(dx: inset,dy: inset)
        CATransaction.commit()
    }
}

@MainActor final class PreviewController {
    let fullSize = FullSizePreviewController()
    var fullSizeHover: ((PreviewCard,TrackedWindow,Bool) -> Void)?
    private weak var fullHoverCard: PreviewCard?
    func reconcileFullSizeHover() {
        guard NSEvent.pressedMouseButtons == 0, !fullSize.selectionHeld else { return }
        let target = cards.first(where:{ $0.pointerInside })
        guard target !== fullHoverCard else { return }
        if let previous = fullHoverCard { previous.hoverChanged?(false) }
        fullHoverCard = target
        target?.hoverChanged?(true)
    }
    func pointerEvent(_ event: NSEvent.EventType?, at point: NSPoint) {
        if event == .leftMouseDown {
            if let card = cards.first(where:{ $0.identity == fullSize.identity && $0.selectionContains(point) }) {
                fullSize.holdForSelection(card.identity)
            } else { fullSize.cancel(animated:false) }
        } else if event == .rightMouseDown { fullSize.cancel(animated:false) }
    }
    private(set) var panel: NSPanel?
    private(set) var cards: [PreviewCard] = []
    private var retiring: [NSPanel] = []
    private var generation = UUID()
    private var motions: [Int:PanelMotion] = [:]
    private(set) var isPresenting = false
    private(set) var isDismissing = false
    private(set) var isSwitching = false
    private var displayID: UInt32?
    private var refreshTasks: [Task<Void,Never>] = []
    private var newWindowQueries: [Int32:Task<Bool,Never>] = [:]
    private var preparation: Task<Void,Never>?
    private var preparationID = UUID()
    private var preparationDisplay: UInt32?
    private weak var observedSnapshots: SnapshotService?
    private var stopObservingProtection: (() -> Void)?
    private var replayShow: (() -> Void)?
    private var presentationStyle=TaskbarStyle()

    deinit { MainActor.assumeIsolated { stopObservingProtection?() } }

    private func observeProtection(_ snapshots: SnapshotService) {
        guard observedSnapshots !== snapshots else { return }
        stopObservingProtection?(); observedSnapshots=snapshots
        stopObservingProtection=snapshots.observeProtectionChanges { [weak self,weak snapshots] in
            guard let self, let snapshots else { return }
            self.cancelRefreshTasks()
            self.fullSize.reset(animated:false); self.fullHoverCard=nil
            // Visible cards own pixels independently of the cache. Explicitly
            // replace those pixels and hints before replaying a pending show.
            for card in self.cards {
                card.image.image=snapshots.cached(card.identity)
                card.badge.stringValue=snapshots.placeholder(card.identity)
                card.badge.isHidden=card.image.image != nil
            }
            self.replayShow?()
        }
    }
    private(set) var isPreparing = false

    func applyStyle(_ style: TaskbarStyle) {
        presentationStyle=style
        fullSize.reset()
        // Cancel a pending request carrying the previous mode. Visible cards and
        // retiring windows keep their identity/geometry while their material changes.
        cancelPreparation()
        func update(_ view: NSView) {
            if let surface = view as? MaterialSurface {
                surface.renderingMode = style.renderingMode; surface.tintColor = style.tintColor
            }
            if let edge = view as? SoftEdgeView { edge.isHidden = style.usesLiquidGlass }
            view.subviews.forEach(update)
        }
        for window in ([panel].compactMap { $0 } + retiring) {
            window.appearance = style.appearance
            if let view = window.contentView { update(view) }
        }
        cards.forEach { $0.applyStyle(style) }
    }

    func cancelPreparation() {
        preparationID = UUID(); preparation?.cancel(); preparation = nil
        preparationDisplay = nil; isPreparing = false
    }
    static func firstViewport(_ windows: [TrackedWindow], screen: NSScreen,
                              snapshots: SnapshotService, height: CGFloat) -> [TrackedWindow] {
        let layout = PreviewLayout(windowSizes:windows.map { snapshots.cached($0.identity)?.size ?? $0.frame.size },
                                   height:height,availableWidth:screen.visibleFrame.width-16,
                                   availableHeight:screen.visibleFrame.height-80)
        let bottom = max(0,layout.size.height-min(layout.size.height,screen.visibleFrame.height-80)-16)
        return zip(windows,layout.frames).filter { $0.1.maxY > bottom }.map { $0.0 }
    }
    static func prefetch(_ windows: [TrackedWindow], screen: NSScreen, snapshots: SnapshotService,
                         parked: Set<WindowIdentity>, height: CGFloat) async {
        // With caching off, speculative captures would be discarded before show().
        guard snapshots.maximumCacheBytes > 0 else { return }
        await withTaskGroup(of:Void.self) { group in
            for window in firstViewport(windows,screen:screen,snapshots:snapshots,height:height)
                where !parked.contains(window.identity) {
                group.addTask { _ = await snapshots.capture(window.identity) }
            }
        }
    }

    private func cancelMotion(_ panel: NSPanel) {
        motions.removeValue(forKey: panel.windowNumber)?.cancel()
    }
    private func cancelRefreshTasks() {
        refreshTasks.forEach { $0.cancel() }; refreshTasks.removeAll()
        newWindowQueries.values.forEach { $0.cancel() }; newWindowQueries.removeAll()
    }
    private func animate(_ panel: NSPanel, to frame: NSRect, alpha: CGFloat, duration: Double,
                         opening: Bool, completion: @escaping () -> Void) {
        cancelMotion(panel)
        let number = panel.windowNumber
        let timing = opening ? CAMediaTimingFunction(controlPoints:1.0/3,1,2.0/3,1) : CAMediaTimingFunction(controlPoints:1.0/3,0,2.0/3,1.0/3)
        motions[number] = PanelMotion(panel:panel,to:frame,alpha:alpha,duration:duration,timing:timing) { [weak self] in
            self?.motions[number] = nil; completion()
        }
    }

    func hide(animated: Bool = true, preservingActivation id: WindowIdentity? = nil) {
        if !(id.map { fullSize.isActivating($0) } ?? false) { fullSize.reset(animated:animated) }
        fullHoverCard = nil
        replayShow=nil; stopObservingProtection?(); stopObservingProtection=nil; observedSnapshots=nil
        cancelPreparation()
        cancelRefreshTasks()
        generation = UUID(); isPresenting = false; isSwitching = false
        if !animated {
            retiring.forEach { cancelMotion($0); $0.orderOut(nil) }
            retiring.removeAll(); isDismissing = false
        }
        guard let old = panel else { return }
        panel = nil; cards = []; cancelMotion(old)
        old.ignoresMouseEvents = true
        guard animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { old.orderOut(nil); return }
        retiring.append(old); isDismissing = true
        animate(old,to: old.frame.offsetBy(dx: 0,dy: -8),alpha: 0,duration: 0.16,opening: false) { [weak self] in
            old.orderOut(nil)
            self?.retiring.removeAll { $0 === old }
            self?.isDismissing = !(self?.retiring.isEmpty ?? true)
        }
    }
    func hide(on display: UInt32) {
        if preparationDisplay == display { cancelPreparation() }
        if displayID == display { hide(animated: false) }
        // A previous display's popup can still be finishing its closing animation.
        for old in retiring where (old.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display {
            cancelMotion(old); old.orderOut(nil)
        }
        retiring.removeAll { !$0.isVisible }
        isDismissing = !retiring.isEmpty
    }
    func containsInteraction(at point: NSPoint, on display: UInt32) -> Bool {
        displayID == display && panel?.isVisible == true && visibleFrame?.insetBy(dx: -8,dy: -12).contains(point) == true
    }
    // Composited geometry, including shadow padding, while the native host stays still.
    var presentationFrame: NSRect? {
        guard let panel else { return nil }
        return motions[panel.windowNumber]?.visibleFrame ?? panel.frame
    }
    var presentationAlpha: CGFloat {
        guard let panel else { return 0 }
        return motions[panel.windowNumber]?.visibleAlpha ?? panel.alphaValue
    }
    private var visibleFrame: NSRect? {
        presentationFrame?.insetBy(dx:PreviewChrome.shadowInset,dy:PreviewChrome.shadowInset)
    }
    func containsPoint(_ point: NSPoint) -> Bool { visibleFrame?.contains(point) ?? false }
    var containsMouse: Bool { containsPoint(NSEvent.mouseLocation) }
    func updateMousePassthrough(at point: NSPoint) {
        guard let panel, panel.isVisible, NSEvent.pressedMouseButtons == 0 else { return }
        // The window includes transparent shadow padding. It must not steal
        // hover or clicks from the taskbar controls underneath that padding.
        panel.ignoresMouseEvents = !(visibleFrame?.contains(point) ?? false)
    }
    func show(windows: [TrackedWindow], anchor: NSRect, screen: NSScreen, snapshots: SnapshotService,
              parked: Set<WindowIdentity>, style: TaskbarStyle, previewHeight: CGFloat,
              sessionAlreadyStarted: Bool = false,
              isStillValid: @escaping () -> Bool = { true },
              canCreateWindow: @escaping (TrackedWindow) async -> Bool,
              choose: @escaping (TrackedWindow) -> Void,
              perform: @escaping (TrackedWindow,PreviewAction) -> Void) {
        fullSize.reset(); fullHoverCard = nil
        cancelPreparation()
        guard !windows.isEmpty else { hide(); return }
        observeProtection(snapshots)
        // Refresh before replacing replayShow: a mode transition can replay the
        // previous request, which this new request then supersedes below.
        if !sessionAlreadyStarted { snapshots.beginPreviewSession() }
        cancelPreparation()
        presentationStyle=style
        replayShow = { [weak self,weak snapshots] in
            guard let self, let snapshots else { return }
            self.show(windows:windows,anchor:anchor,screen:screen,snapshots:snapshots,parked:parked,
                      style:self.presentationStyle,previewHeight:previewHeight,sessionAlreadyStarted:true,isStillValid:isStillValid,
                      canCreateWindow:canCreateWindow,choose:choose,perform:perform)
        }
        let missing = Self.firstViewport(windows,screen:screen,snapshots:snapshots,height:previewHeight).filter {
            snapshots.cached($0.identity) == nil && !parked.contains($0.identity)
        }
        guard snapshots.permitted && !missing.isEmpty else {
            guard isStillValid() else { return }
            present(windows:windows,anchor:anchor,screen:screen,snapshots:snapshots,parked:parked,style:style,
                    previewHeight:previewHeight,canCreateWindow:canCreateWindow,choose:choose,perform:perform)
            return
        }
        let requestID = preparationID
        preparationDisplay = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        isPreparing = true
        preparation = Task { [weak self] in
            let images = await withTaskGroup(of:(WindowIdentity,NSImage?).self,returning:[WindowIdentity:NSImage].self) { group in
                for window in missing { group.addTask { (window.identity,await snapshots.capture(window.identity)) } }
                var result: [WindowIdentity:NSImage] = [:]
                for await (id,image) in group { if let image { result[id] = image } }
                return result
            }
            guard !Task.isCancelled, let self, self.preparationID == requestID else { return }
            self.preparation = nil; self.isPreparing = false; self.preparationDisplay = nil
            guard isStillValid() else { return }
            self.present(windows:windows,anchor:anchor,screen:screen,snapshots:snapshots,parked:parked,style:style,
                         previewHeight:previewHeight,initialImages:images,prepared:Set(missing.map(\.identity)),
                         canCreateWindow:canCreateWindow,choose:choose,perform:perform)
        }
    }
    private func present(windows: [TrackedWindow], anchor: NSRect, screen: NSScreen, snapshots: SnapshotService,
              parked: Set<WindowIdentity>, style: TaskbarStyle, previewHeight: CGFloat,
              initialImages: [WindowIdentity:NSImage] = [:], prepared: Set<WindowIdentity> = [],
              canCreateWindow: @escaping (TrackedWindow) async -> Bool,
              choose: @escaping (TrackedWindow) -> Void,
              perform: @escaping (TrackedWindow,PreviewAction) -> Void) {
        applyStyle(style)
        let destinationID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        if panel != nil && displayID == destinationID && cards.map(\.identity) == windows.map(\.identity) {
            cancelRefreshTasks()
            for (window,card) in zip(windows,cards) {
                card.updateWindowState(window,parked:parked.contains(window.identity))
                if let image=initialImages[window.identity] ?? snapshots.cached(window.identity) { card.image.image=image }
                card.badge.stringValue=snapshots.placeholder(window.identity)
                card.badge.isHidden=card.image.image != nil
                refresh(card:card,window:window,snapshots:snapshots,parked:parked,prepared:prepared,canCreateWindow:canCreateWindow)
            }
            return
        }
        guard !windows.isEmpty else { hide(); return }
        let existing = displayID == destinationID ? panel : nil
        if let existing {
            cancelRefreshTasks()
            cancelMotion(existing); generation = UUID(); cards = []
            isPresenting = false; isSwitching = false
        } else {
            // Separate monitors may have different scales or a gap between them.
            // Start on the destination display instead of flying across desktops.
            let replay=replayShow, service=observedSnapshots
            hide(animated: false)
            replayShow=replay
            if let service { observeProtection(service) }
        }
        let token = generation
        let layout = PreviewLayout(windowSizes: windows.map { snapshots.cached($0.identity)?.size ?? $0.frame.size },
                                   height: previewHeight,availableWidth: screen.visibleFrame.width-16,
                                   availableHeight: screen.visibleFrame.height-80)
        let width = layout.size.width
        let height = min(layout.size.height,screen.visibleFrame.height-80)
        // PanelMotion integralizes the destination. Align the origin first so
        // odd preview widths cannot gain an extra point of right-hand padding.
        let plateFrame = NSRect(x: min(max(anchor.midX-width/2,screen.frame.minX+8),screen.frame.maxX-width-8).rounded(),
                                y: min(anchor.maxY+8,screen.frame.maxY-height-8).rounded(),width: width,height: height)
        let finalFrame = plateFrame.insetBy(dx:-PreviewChrome.shadowInset,dy:-PreviewChrome.shadowInset)
        let p = existing ?? NSPanel(contentRect: finalFrame,styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        p.title = "Window previews"; p.level = .popUpMenu; p.isOpaque = false; p.backgroundColor = .clear
        p.appearance = style.appearance; p.animationBehavior = .none
        p.hasShadow = false; p.hidesOnDeactivate = false; p.collectionBehavior = [.canJoinAllSpaces,.transient,.ignoresCycle]
        let chrome = PreviewChrome(frame: NSRect(origin: .zero,size: p.frame.size),style: style)
        chrome.identifier = NSUserInterfaceItemIdentifier("preview-content"); p.contentView = chrome
        chrome.needsLayout = true; chrome.layoutSubtreeIfNeeded()
        let scroll = chrome.scroll
        scroll.hasVerticalScroller = layout.size.height > height
        scroll.scrollerStyle = .overlay
        let viewportInset = CGFloat(PreviewLayout.chromeInset)
        let document = NSView(frame: NSRect(x: 0,y: 0,width: width-2*viewportInset,height: layout.size.height-2*viewportInset))
        for (i,window) in windows.enumerated() {
            let card = PreviewCard(window: window,parked: parked.contains(window.identity),status: snapshots.placeholder(window.identity),style: style,size: layout.frames[i].size,imageHeight: layout.imageHeight)
            card.frame.origin = layout.frames[i].origin
            card.hoverChanged = { [weak self,weak card] entered in
                guard let self, let card else { return }
                self.fullSizeHover?(card,window,entered)
            }
            card.select.pressBegan = { [weak self] in self?.fullSize.holdForSelection(window.identity) }
            card.select.pressCancelled = { [weak self] in self?.fullSize.cancel(for:window.identity) }
            card.choose = { [weak self] in
                choose(window)
                self?.hide(preservingActivation:window.identity)
            }
            card.actions.perform = { [weak self] action in self?.hide(); perform(window,action) }
            document.addSubview(card); cards.append(card)
            card.image.image = initialImages[window.identity] ?? snapshots.cached(window.identity)
            card.badge.isHidden = card.image.image != nil
            refresh(card:card,window:window,snapshots:snapshots,parked:parked,prepared:prepared,canCreateWindow:canCreateWindow)
        }
        scroll.documentView = document
        scroll.contentView.scroll(to: NSPoint(x: 0,y: max(0,document.bounds.height-scroll.contentView.bounds.height)))
        scroll.reflectScrolledClipView(scroll.contentView)
        panel = p; displayID = destinationID
        p.ignoresMouseEvents = !plateFrame.contains(NSEvent.mouseLocation)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            p.setFrame(finalFrame,display: true); p.alphaValue = 1
            chrome.needsLayout = true; chrome.layoutSubtreeIfNeeded(); p.orderFrontRegardless(); return
        }
        if existing != nil {
            isSwitching = true; p.orderFrontRegardless()
            animate(p,to: finalFrame,alpha: 1,duration: 0.12,opening: true) { [weak self] in
                if self?.generation == token { self?.isSwitching = false }
            }
            return
        }
        p.alphaValue = 0; p.setFrame(finalFrame.offsetBy(dx: 0,dy: -10),display: false)
        p.orderFrontRegardless(); isPresenting = true
        animate(p,to: finalFrame,alpha: 1,duration: 0.22,opening: true) { [weak self] in
            if self?.generation == token { self?.isPresenting = false }
        }
    }
    private func refresh(card:PreviewCard,window:TrackedWindow,snapshots:SnapshotService,parked:Set<WindowIdentity>,
                         prepared:Set<WindowIdentity>,canCreateWindow:@escaping (TrackedWindow) async -> Bool) {
        let token=generation, policyRevision=snapshots.protectionRevision
        refreshTasks.append(Task { [weak self,weak card] in
            guard !prepared.contains(window.identity) else { return }
            // Minimized/hidden windows can still be captured without restoring
            // them. Only parked windows use their pre-parking image exclusively.
            let image = parked.contains(window.identity)
                ? snapshots.cached(window.identity) : await snapshots.capture(window.identity)
            guard !Task.isCancelled, self?.generation == token, snapshots.protectionRevision == policyRevision, let card else { return }
            if let image { card.image.image = image }
            card.badge.stringValue = snapshots.placeholder(window.identity)
            card.badge.isHidden = card.image.image != nil
        })
        let query = newWindowQueries[window.identity.pid] ?? Task {
            guard !Task.isCancelled else { return false }
            return await canCreateWindow(window)
        }
        newWindowQueries[window.identity.pid] = query
        refreshTasks.append(Task { [weak self,weak card] in
            let available = await query.value
            guard !Task.isCancelled, self?.generation == token, snapshots.protectionRevision == policyRevision, let card else { return }
            card.actions.newWindow.isEnabled = available
            card.actions.newWindow.toolTip = available ? "New window in \(window.appName)" : "This app does not expose an available New Window command."
        })
    }

}
