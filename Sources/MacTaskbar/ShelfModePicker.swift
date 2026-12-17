import TaskbarCore
import AppKit
import SwiftUI

@MainActor private final class ShelfModeState: ObservableObject {
    struct Presentation: Equatable {
        var mode = ShelfBrowseMode.custom
        var size = CGSize.zero
        var glass = false
        var calibrated = false
    }
    @Published var presentation = Presentation()
    var choose: ((ShelfBrowseMode) -> Void)?
    var pressedChanged: ((ShelfBrowseMode, Bool) -> Void)?
}

private struct ShelfModeButtonStyle: ButtonStyle {
    let onPressChanged: (Bool) -> Void
    func makeBody(configuration:Configuration) -> some View {
        configuration.label
            .onChange(of:configuration.isPressed) { _, pressed in onPressChanged(pressed) }
    }
}

@MainActor private struct ShelfModeContent: View {
    @ObservedObject var state: ShelfModeState
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let value = state.presentation
        let segmentWidth = ShelfHeaderGeometry.modeSegmentWidth(for:value.size.width)
        let segmentHeight = max(0,value.size.height-8)
        let dark = colorScheme == .dark
        let glassInk = dark ? Color.white.opacity(0.92) : Color.black.opacity(0.85)
        let buttons = HStack(spacing:ShelfHeaderGeometry.modeSegmentSpacing) {
            ForEach(ShelfBrowseMode.allCases,id:\.self) { mode in
                Button { state.choose?(mode) } label: {
                    Text(mode.title).font(.system(size:value.glass ? 13 : 12,weight:.medium))
                        .foregroundStyle(value.glass ? glassInk : (value.mode == mode ? Color.primary : Color.secondary))
                        .frame(width:segmentWidth,height:segmentHeight)
                        .contentShape(Capsule())
                }
                .buttonStyle(ShelfModeButtonStyle { state.pressedChanged?(mode,$0) })
                .accessibilityIdentifier("shelf-mode-"+mode.rawValue)
                .accessibilityValue(value.mode == mode ? "Selected" : "")
                .accessibilityAddTraits(value.mode == mode ? .isSelected : [])
            }
        }
        .padding(4)
        .frame(width:value.size.width,height:value.size.height)

        Group {
            if #available(macOS 26.0,*), value.glass, !value.calibrated {
                buttons.glassEffect(.regular.interactive(),in:Capsule())
            } else if value.glass {
                buttons.background {
                    ShelfGlassMotionSurface.button(
                        shape:Capsule(),
                        shapeBounds:CGRect(origin:.zero,size:value.size),
                        containerSize:value.size,
                        dark:dark,
                        opaque:opaque
                    )
                }
            } else {
                buttons
            }
        }
        .accessibilityElement(children:.contain)
        .accessibilityIdentifier("shelf-mode-tabs").accessibilityLabel("App Panel view")
    }
}

@MainActor private struct ShelfModeShadowContent: View {
    @ObservedObject var state: ShelfModeState
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let value = state.presentation
        let dark = colorScheme == .dark
        let inset = ShelfControlPlate.shadowInset
        Group {
            if value.glass {
                ShelfExteriorShadow(
                    shape:Capsule(),
                    opacity:dark ? 0.25 : 0.14,
                    radius:8,
                    y:3
                ).frame(width:value.size.width,height:value.size.height)
            }
        }
        .frame(width:value.size.width+inset*2,height:value.size.height+inset*2)
        .accessibilityHidden(true)
    }
}

@MainActor private final class ShelfModeHost: NSHostingView<ShelfModeContent> {
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
}

@MainActor private final class ShelfModeIndicatorView: NSView {
    let hoverLayer = CALayer()
    let glassSelectionLayer = CALayer()
    private(set) var selectionFaceFrame = CGRect.zero
    private var hoverFaceFrame = CGRect.zero
    override var isFlipped: Bool { true }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    override init(frame:NSRect) {
        super.init(frame:frame); wantsLayer = true; clipsToBounds = false
        setAccessibilityElement(false); setAccessibilityHidden(true)
        hoverLayer.cornerCurve = .continuous; hoverLayer.opacity = 0
        glassSelectionLayer.cornerCurve = .continuous; glassSelectionLayer.isHidden = true
        layer?.addSublayer(hoverLayer)
        layer?.addSublayer(glassSelectionLayer)
    }
    required init?(coder:NSCoder) { fatalError() }
    func presentSelection(_ face: CGRect, visible: Bool, dark: Bool, opaque: Bool, updatePosition: Bool = true) {
        selectionFaceFrame = face
        let fillAlpha: CGFloat = opaque ? (dark ? 0.22 : 0.13) : (dark ? 0.15 : 0.085)
        let fill = (dark ? NSColor.white : NSColor.black).withAlphaComponent(fillAlpha).cgColor
        glassSelectionLayer.isHidden = !visible || face.isEmpty
        glassSelectionLayer.bounds = CGRect(origin:.zero,size:face.size)
        if updatePosition { glassSelectionLayer.position = CGPoint(x:face.midX,y:face.midY) }
        glassSelectionLayer.cornerRadius = face.height/2
        glassSelectionLayer.backgroundColor = fill
    }
    func updateHover(face: CGRect?, dark: Bool, pressed: Bool = false, animated: Bool) {
        let alpha: CGFloat = pressed ? (dark ? 0.16 : 0.10) : (dark ? 0.08 : 0.05)
        let color = (dark ? NSColor.white : NSColor.black).withAlphaComponent(alpha).cgColor
        CATransaction.begin(); CATransaction.setDisableActions(true)
        hoverLayer.backgroundColor = color
        if let face, !face.isEmpty {
            if hoverFaceFrame != face {
                hoverFaceFrame = face
                hoverLayer.bounds = CGRect(origin:.zero,size:face.size)
                hoverLayer.position = CGPoint(x:face.midX,y:face.midY)
                hoverLayer.cornerRadius = face.height/2
            }
        }
        CATransaction.commit()
        ShelfHeaderHover.setOpacity(face != nil ? 1 : 0,on:hoverLayer,animated:animated)
    }
}

@MainActor final class ShelfModePicker: NSView {
    private let state = ShelfModeState()
    private let foreground: ShelfModeHost
    private let shadowHost: ShelfPassiveTileHost<ShelfModeShadowContent>
    private let indicatorView = ShelfModeIndicatorView()
    private var trackingArea: NSTrackingArea?
    private(set) var hoveredMode: ShelfBrowseMode?
    private var pressedMode: ShelfBrowseMode?
    private var isPressed: Bool { pressedMode != nil }
    private(set) var motionSuppressed = false
    let trackOptics = ShelfControlPlate(role:.track)
    let selectionOptics = ShelfControlPlate(role:.selection)
    var plate: CALayer { usesLiquidGlass ? indicatorView.glassSelectionLayer : selectionOptics.layer! }
    private(set) var mode = ShelfBrowseMode.custom
    private var pendingChangeGeneration = 0
    private var interactiveTransition = false
    var changed: ((ShelfBrowseMode) -> Void)?
    var usesLiquidGlass: Bool { renderingMode.resolved == .liquidGlass }
    var calibratedGlass = false {
        didSet {
            if oldValue != calibratedGlass { update(animated:false) }
        }
    }
    var renderingMode: SurfaceRenderingMode = .normal {
        didSet {
            guard oldValue != renderingMode else { return }
            update(animated:false)
        }
    }
    override var isFlipped: Bool { true }
    override var isHidden: Bool {
        didSet {
            if isHidden { clearPointerFeedback() }
        }
    }
    override init(frame:NSRect) {
        foreground = ShelfModeHost(rootView:ShelfModeContent(state:state))
        shadowHost = ShelfPassiveTileHost(rootView:ShelfModeShadowContent(state:state))
        super.init(frame:frame); wantsLayer = true; clipsToBounds = false
        setAccessibilityElement(false)
        shadowHost.sizingOptions = []; shadowHost.wantsLayer = true; shadowHost.clipsToBounds = false
        shadowHost.setAccessibilityElement(false); shadowHost.setAccessibilityHidden(true)
        foreground.sizingOptions = []; foreground.wantsLayer = true; foreground.clipsToBounds = false
        for view in [trackOptics,selectionOptics,shadowHost,foreground,indicatorView] { addSubview(view) }
        state.choose = { [weak self] in self?.choose($0) }
        state.pressedChanged = { [weak self] mode, pressed in
            guard let self else { return }
            let next: ShelfBrowseMode? = pressed ? mode : (self.pressedMode == mode ? nil : self.pressedMode)
            guard self.pressedMode != next else { return }
            self.pressedMode = next
            self.refreshHover(animated:true)
        }
        update(animated:false)
    }
    required init?(coder:NSCoder) { fatalError() }
    func choose(_ value:ShelfBrowseMode) {
        pendingChangeGeneration &+= 1
        let generation = pendingChangeGeneration
        // Complete button tracking before the controller replaces its content.
        RunLoop.main.perform(inModes:[.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.pendingChangeGeneration == generation else { return }
                self.changed?(value)
            }
        }
    }
    func select(_ value:ShelfBrowseMode, animated:Bool = true) {
        guard mode != value else { return }
        pendingChangeGeneration &+= 1
        mode = value
        if hoveredMode == value { hoveredMode = nil }
        update(animated:animated)
    }
    private func pillPosition(for face: CGRect) -> CGPoint {
        if usesLiquidGlass { return CGPoint(x:face.midX,y:face.midY) }
        return face.insetBy(dx:-ShelfControlPlate.shadowInset,dy:-ShelfControlPlate.shadowInset).origin
    }
    private var selectionAnimationStart: CFTimeInterval = 0
    private var selectionAnimationOrigin = CGPoint.zero
    var displayedPillPosition: CGPoint {
        if plate.animation(forKey:"shelf-position") != nil {
            if CACurrentMediaTime()-selectionAnimationStart >= 1.0/120, let pres = plate.presentation() {
                return pres.position
            }
            return selectionAnimationOrigin
        }
        return (plate.presentation() ?? plate).position
    }
    func setInteractiveSelection(from: ShelfBrowseMode, to: ShelfBrowseMode, progress: Double, originPosition: CGPoint? = nil) {
        interactiveTransition = true
        hoveredMode = nil; pressedMode = nil
        let a = originPosition ?? pillPosition(for:frame(for:from)), b = pillPosition(for:frame(for:to))
        let t = CGFloat(min(1,max(0,progress)))
        let position = CGPoint(x:a.x+(b.x-a.x)*t,y:a.y+(b.y-a.y)*t)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        selectionAnimationStart = 0; plate.removeAnimation(forKey:"shelf-position")
        plate.position = position
        CATransaction.commit()
        refreshHover(animated:false)
    }
    func animateSelection(from: ShelfBrowseMode, to: ShelfBrowseMode, fromPosition: CGPoint? = nil, progressSamples: [Double], keyTimes: [NSNumber], duration: TimeInterval, beginTime: CFTimeInterval, finalMode: ShelfBrowseMode) {
        guard !progressSamples.isEmpty else { return }
        interactiveTransition = true
        hoveredMode = nil; pressedMode = nil
        let a = fromPosition ?? pillPosition(for:frame(for:from)), b = pillPosition(for:frame(for:to))
        let points = progressSamples.map { sample -> NSValue in
            let t = CGFloat(min(1,max(0,sample)))
            return NSValue(point:CGPoint(x:a.x+(b.x-a.x)*t,y:a.y+(b.y-a.y)*t))
        }
        let targetPoint = pillPosition(for:frame(for:finalMode))
        let animation = CAKeyframeAnimation(keyPath:"position")
        animation.values = points; animation.keyTimes = keyTimes
        animation.duration = duration; animation.calculationMode = .linear
        animation.beginTime = plate.convertTime(beginTime,from:nil)
        animation.fillMode = .both; animation.isRemovedOnCompletion = false
        ShelfMotionRate.configure(animation)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        plate.position = targetPoint
        selectionAnimationStart = beginTime; selectionAnimationOrigin = points[0].pointValue
        plate.add(animation,forKey:"shelf-position")
        CATransaction.commit()
        refreshHover(animated:false)
    }
    func finishInteractiveSelection() {
        guard interactiveTransition else { return }
        interactiveTransition = false
        CATransaction.begin(); CATransaction.setDisableActions(true)
        selectionAnimationStart = 0; plate.removeAnimation(forKey:"shelf-position")
        CATransaction.commit()
        update(animated:false)
    }
    override func layout() { super.layout(); update(animated:false) }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        update(animated:false)
    }
    override func viewWillMove(toWindow newWindow:NSWindow?) {
        if newWindow == nil { clearPointerFeedback() }
        super.viewWillMove(toWindow:newWindow)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.mouseMoved,.activeAlways,.inVisibleRect],owner:self)
        addTrackingArea(area); trackingArea = area
    }
    override func mouseEntered(with event:NSEvent) { updateHover(at:convert(event.locationInWindow,from:nil),animated:true) }
    override func mouseMoved(with event:NSEvent) { updateHover(at:convert(event.locationInWindow,from:nil),animated:true) }
    override func mouseExited(with event:NSEvent) {
        guard hoveredMode != nil else { return }
        hoveredMode = nil; refreshHover(animated:true)
    }
    func frame(for value:ShelfBrowseMode) -> CGRect {
        let index = ShelfBrowseMode.allCases.firstIndex(of:value)!
        return ShelfHeaderGeometry.modeSegmentFrame(in:bounds.size,at:index)
    }
    private func updateHover(at point: CGPoint, animated: Bool) {
        guard !motionSuppressed else {
            if hoveredMode != nil { hoveredMode = nil; refreshHover(animated:false) }
            return
        }
        let candidate = bounds.contains(point)
            ? ShelfBrowseMode.allCases.first { frame(for:$0).contains(point) }
            : nil
        let target = candidate == mode ? nil : candidate
        guard hoveredMode != target else { return }
        hoveredMode = target
        refreshHover(animated:animated)
    }
    func setMotionSuppressed(_ suppressed: Bool) {
        guard motionSuppressed != suppressed else { return }
        motionSuppressed = suppressed
        if suppressed {
            clearPointerFeedback()
        } else if let window, window.isVisible {
            updateHover(at:convert(window.mouseLocationOutsideOfEventStream,from:nil),animated:false)
        } else {
            refreshHover(animated:false)
        }
    }
    func clearPointerFeedback() {
        pressedMode = nil; hoveredMode = nil
        refreshHover(animated:false)
    }
    private func refreshHover(animated: Bool) {
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        let active = !motionSuppressed && !interactiveTransition && !isHidden && window != nil
        let calibratedPress = usesLiquidGlass && calibratedGlass && active ? pressedMode : nil
        if let calibratedPress {
            indicatorView.updateHover(face:frame(for:calibratedPress),dark:dark,pressed:true,animated:animated)
        } else {
            let face: CGRect? = if let hoveredMode, hoveredMode != mode, !isPressed, active {
                frame(for:hoveredMode)
            } else {
                nil
            }
            indicatorView.updateHover(face:face,dark:dark,pressed:false,animated:animated)
        }
        if let layer { ShelfHeaderHover.setPressScale(calibratedPress != nil ? 0.975 : 1,on:layer,animated:animated) }
    }
    private func update(animated:Bool) {
        let glass = usesLiquidGlass
        let inset = ShelfControlPlate.shadowInset
        let shadowFrame = bounds.insetBy(dx:-inset,dy:-inset)
        if shadowHost.frame != shadowFrame { shadowHost.frame = shadowFrame }
        if foreground.frame != bounds { foreground.frame = bounds }
        if indicatorView.frame != bounds { indicatorView.frame = bounds }
        var value = state.presentation
        value.mode = mode; value.size = bounds.size; value.glass = glass; value.calibrated = calibratedGlass
        if state.presentation != value {
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) { state.presentation = value }
        }
        let trackPath = CGPath(roundedRect:bounds,cornerWidth:bounds.height/2,cornerHeight:bounds.height/2,transform:nil)
        let face = frame(for:mode)
        let pillPath = CGPath(roundedRect:face,cornerWidth:face.height/2,cornerHeight:face.height/2,transform:nil)
        if glass {
            trackOptics.present(trackPath,glass:false,visible:false)
            selectionOptics.present(pillPath,glass:false,visible:false)
            shadowHost.isHidden = false
            let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
            let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            let selectionLayer = indicatorView.glassSelectionLayer
            if interactiveTransition {
                CATransaction.begin(); CATransaction.setDisableActions(true)
                indicatorView.presentSelection(face,visible:true,dark:dark,opaque:opaque,updatePosition:false)
                CATransaction.commit()
                refreshHover(animated:false)
                return
            }
            let previous = displayedPillPosition
            let moved = indicatorView.selectionFaceFrame != face
            CATransaction.begin(); CATransaction.setDisableActions(true)
            indicatorView.presentSelection(face,visible:true,dark:dark,opaque:opaque)
            CATransaction.commit()
            if moved && animated {
                let motion = CABasicAnimation(keyPath:"position")
                motion.fromValue = NSValue(point:previous); motion.toValue = NSValue(point:selectionLayer.position)
                motion.duration = ShelfInteractionMotion.reduced ? 0.10 : 0.24
                motion.timingFunction = CAMediaTimingFunction(controlPoints:0.2,0.8,0.2,1)
                ShelfMotionRate.configure(motion)
                selectionAnimationStart = CACurrentMediaTime(); selectionAnimationOrigin = previous
                selectionLayer.add(motion,forKey:"shelf-position")
            } else if moved { selectionAnimationStart = 0; selectionLayer.removeAnimation(forKey:"shelf-position") }
            refreshHover(animated:false)
            return
        }
        shadowHost.isHidden = true
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        indicatorView.presentSelection(face,visible:false,dark:dark,opaque:false)
        trackOptics.present(trackPath,glass:false,visible:true)
        if interactiveTransition {
            refreshHover(animated:false)
            return
        }
        let previous = displayedPillPosition
        let moved = selectionOptics.faceFrame != face
        CATransaction.begin(); CATransaction.setDisableActions(true)
        selectionOptics.present(pillPath,glass:false,visible:true)
        CATransaction.commit()
        if moved && animated {
            let motion = CABasicAnimation(keyPath:"position")
            motion.fromValue = NSValue(point:previous); motion.toValue = NSValue(point:plate.position)
            motion.duration = ShelfInteractionMotion.reduced ? 0.10 : 0.24
            motion.timingFunction = CAMediaTimingFunction(controlPoints:0.2,0.8,0.2,1)
            ShelfMotionRate.configure(motion)
            selectionAnimationStart = CACurrentMediaTime(); selectionAnimationOrigin = previous
            plate.add(motion,forKey:"shelf-position")
        } else if moved { selectionAnimationStart = 0; plate.removeAnimation(forKey:"shelf-position") }
        refreshHover(animated:false)
    }
}
