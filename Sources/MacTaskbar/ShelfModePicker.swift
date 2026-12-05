import TaskbarCore
import AppKit
import SwiftUI

@MainActor private final class ShelfModeState: ObservableObject {
    struct Presentation: Equatable {
        var mode = ShelfBrowseMode.custom
        var size = CGSize.zero
        var glass = false
        var showRestLabels = true
    }
    @Published var presentation = Presentation()
    var choose: ((ShelfBrowseMode) -> Void)?
    var pressedChanged: ((Bool) -> Void)?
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
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let value = state.presentation
        let segmentWidth = ShelfHeaderGeometry.modeSegmentWidth(for:value.size.width)
        let segmentHeight = max(0,value.size.height-8)
        let glassInk = colorScheme == .dark ? Color.white.opacity(0.92) : Color.black.opacity(0.85)
        let buttons = HStack(spacing:ShelfHeaderGeometry.modeSegmentSpacing) {
            ForEach(ShelfBrowseMode.allCases,id:\.self) { mode in
                Button { state.choose?(mode) } label: {
                    Text(mode.title).font(.system(size:value.glass ? 13 : 12,weight:.medium))
                        .foregroundStyle(value.glass ? glassInk : (value.mode == mode ? Color.primary : Color.secondary))
                        .opacity(value.showRestLabels ? 1 : 0)
                        .frame(width:segmentWidth,height:segmentHeight)
                        .contentShape(Capsule())
                }
                .buttonStyle(ShelfModeButtonStyle { state.pressedChanged?($0) })
                .accessibilityIdentifier("shelf-mode-"+mode.rawValue)
                .accessibilityValue(value.mode == mode ? "Selected" : "")
                .accessibilityAddTraits(value.mode == mode ? .isSelected : [])
            }
        }
        .padding(4)
        .frame(width:value.size.width,height:value.size.height)

        Group {
            if #available(macOS 26.0,*), value.glass {
                buttons.glassEffect(.regular.interactive(),in:Capsule())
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
            if value.size.width > 0, value.size.height > 0 {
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

@MainActor private struct ShelfModeMotionContent: View {
    @ObservedObject var state: ShelfModeState
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let value = state.presentation
        let dark = colorScheme == .dark
        ShelfGlassMotionSurface.button(
            shape:Capsule(),
            shapeBounds:CGRect(origin:.zero,size:value.size),
            containerSize:value.size,
            dark:dark,
            opaque:opaque
        )
        .frame(width:value.size.width,height:value.size.height)
        .accessibilityHidden(true)
    }
}

@MainActor private struct ShelfModeMotionLabelsContent: View {
    @ObservedObject var state: ShelfModeState
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let value = state.presentation
        let segmentWidth = ShelfHeaderGeometry.modeSegmentWidth(for:value.size.width)
        let segmentHeight = max(0,value.size.height-8)
        HStack(spacing:ShelfHeaderGeometry.modeSegmentSpacing) {
            ForEach(ShelfBrowseMode.allCases,id:\.self) { mode in
                Text(mode.title)
                    .font(.system(size:13,weight:.medium))
                    .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.92) : Color.black.opacity(0.85))
                    .frame(width:segmentWidth,height:segmentHeight)
            }
        }
        .padding(4)
        .frame(width:value.size.width,height:value.size.height)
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
    func presentSelection(_ face: CGRect, visible: Bool, dark: Bool, opaque: Bool) {
        selectionFaceFrame = face
        let fillAlpha: CGFloat = opaque ? (dark ? 0.22 : 0.13) : (dark ? 0.15 : 0.085)
        let fill = (dark ? NSColor.white : NSColor.black).withAlphaComponent(fillAlpha).cgColor
        glassSelectionLayer.isHidden = !visible || face.isEmpty
        glassSelectionLayer.bounds = CGRect(origin:.zero,size:face.size)
        glassSelectionLayer.position = CGPoint(x:face.midX,y:face.midY)
        glassSelectionLayer.cornerRadius = face.height/2
        glassSelectionLayer.backgroundColor = fill
    }
    func updateHover(face: CGRect?, dark: Bool, animated: Bool) {
        let color = (dark ? NSColor.white : NSColor.black).withAlphaComponent(dark ? 0.08 : 0.05).cgColor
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
    private var motionOverlay: ShelfPassiveTileHost<ShelfModeMotionContent>?
    private var labelsOverlay: ShelfPassiveTileHost<ShelfModeMotionLabelsContent>?
    private let handoff = ShelfGlassHandoffController()
    private var glassMotionPlate = false
    private var trackingArea: NSTrackingArea?
    private(set) var hoveredMode: ShelfBrowseMode?
    private var isPressed = false
    let trackOptics = ShelfControlPlate(role:.track)
    let selectionOptics = ShelfControlPlate(role:.selection)
    var plate: CALayer { usesLiquidGlass ? indicatorView.glassSelectionLayer : selectionOptics.layer! }
    private(set) var mode = ShelfBrowseMode.custom
    private var pendingChangeGeneration = 0
    var changed: ((ShelfBrowseMode) -> Void)?
    var usesLiquidGlass: Bool { renderingMode.resolved == .liquidGlass }
    var motionPlate: Bool { usesLiquidGlass ? glassMotionPlate : selectionOptics.motionPlate }
    var selectedPillOutline: CGPath {
        let face = frame(for:mode)
        return CGPath(roundedRect:face,cornerWidth:face.height/2,cornerHeight:face.height/2,transform:nil)
    }
    var retainedGlassForeground: NSView { foreground }
    var retainedGlassShadowHost: NSView { shadowHost }
    var retainedGlassMotionOverlay: NSView? { motionOverlay }
    var retainedGlassLabelsOverlay: NSView? { labelsOverlay }
    var hoverLayerOpacity: Float { indicatorView.hoverLayer.opacity }
    var renderingMode: SurfaceRenderingMode = .normal {
        didSet {
            guard oldValue != renderingMode else { return }
            pendingChangeGeneration &+= 1
            update(animated:false)
        }
    }
    static func backgroundColor(dark:Bool) -> NSColor {
        NSColor.black.withAlphaComponent(dark ? 0.20 : 0.055)
    }
    override var isFlipped: Bool { true }
    override var isHidden: Bool {
        didSet {
            if isHidden, hoveredMode != nil || isPressed {
                isPressed = false; hoveredMode = nil; refreshHover(animated:false)
            }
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
        state.pressedChanged = { [weak self] pressed in
            guard let self, self.isPressed != pressed else { return }
            self.isPressed = pressed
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
    override func layout() { super.layout(); update(animated:false) }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        update(animated:false)
        refreshHover(animated:false)
    }
    override func viewWillMove(toWindow newWindow:NSWindow?) {
        if newWindow == nil { isPressed = false; hoveredMode = nil; refreshHover(animated:false) }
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
        let candidate = bounds.contains(point)
            ? ShelfBrowseMode.allCases.first { frame(for:$0).contains(point) }
            : nil
        let target = candidate == mode ? nil : candidate
        guard hoveredMode != target else { return }
        hoveredMode = target
        refreshHover(animated:animated)
    }
    private func refreshHover(animated: Bool) {
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        let face: CGRect?
        if let hoveredMode, hoveredMode != mode, !isPressed, !isHidden, !glassMotionPlate, window != nil {
            face = frame(for:hoveredMode)
        } else {
            face = nil
        }
        indicatorView.updateHover(face:face,dark:dark,animated:animated)
    }
    private func setShowRestLabels(_ visible: Bool) {
        var value = state.presentation
        guard value.showRestLabels != visible else { return }
        value.showRestLabels = visible
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { state.presentation = value }
        foreground.layoutSubtreeIfNeeded()
    }
    private func ensureLabelsOverlay() -> ShelfPassiveTileHost<ShelfModeMotionLabelsContent> {
        let labels: ShelfPassiveTileHost<ShelfModeMotionLabelsContent>
        if let existing = labelsOverlay { labels = existing }
        else {
            let created = ShelfPassiveTileHost(rootView:ShelfModeMotionLabelsContent(state:state))
            created.sizingOptions = []; created.wantsLayer = true; created.clipsToBounds = false
            created.setAccessibilityElement(false); created.setAccessibilityHidden(true)
            addSubview(created,positioned:.above,relativeTo:indicatorView)
            labelsOverlay = created; labels = created
        }
        if labels.frame != bounds { labels.frame = bounds }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        labels.isHidden = false; labels.layer?.opacity = 1
        CATransaction.commit()
        labels.layoutSubtreeIfNeeded()
        return labels
    }
    private func cancelHandoff(hideOverlay: Bool = false) {
        if hideOverlay { setShowRestLabels(true) }
        handoff.cancel(reveal:[foreground.layer],conceal:[motionOverlay?.layer]) {
            if hideOverlay {
                self.motionOverlay?.isHidden = true
                self.labelsOverlay?.isHidden = true
            }
        }
    }
    private func syncGlassMotionAppearance() {
        let showMotion = glassMotionPlate && usesLiquidGlass
        foreground.isHidden = showMotion
        if showMotion {
            isPressed = false; hoveredMode = nil; refreshHover(animated:false)
            setShowRestLabels(false)
            let overlay: ShelfPassiveTileHost<ShelfModeMotionContent>
            if let existing = motionOverlay { overlay = existing }
            else {
                let created = ShelfPassiveTileHost(rootView:ShelfModeMotionContent(state:state))
                created.sizingOptions = []; created.wantsLayer = true; created.clipsToBounds = false
                created.setAccessibilityElement(false); created.setAccessibilityHidden(true)
                addSubview(created,positioned:.above,relativeTo:foreground)
                motionOverlay = created; overlay = created
            }
            if overlay.frame != bounds { overlay.frame = bounds }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            overlay.isHidden = false; overlay.layer?.opacity = 1
            CATransaction.commit()
            overlay.layoutSubtreeIfNeeded()
            _ = ensureLabelsOverlay()
        } else {
            motionOverlay?.isHidden = true
            if !handoff.active {
                labelsOverlay?.isHidden = true
                setShowRestLabels(true)
            }
        }
    }
    func setMotionPlate(_ active: Bool, crossfade: TimeInterval = 0) {
        if usesLiquidGlass {
            if active {
                cancelHandoff()
                glassMotionPlate = true
                syncGlassMotionAppearance()
                return
            }
            if !glassMotionPlate && !handoff.active,
               motionOverlay == nil || motionOverlay?.isHidden == true,
               labelsOverlay == nil || labelsOverlay?.isHidden == true {
                return
            }
            if !glassMotionPlate && handoff.active && crossfade > 0 { return }
            glassMotionPlate = false
            refreshHover(animated:crossfade > 0)
            setShowRestLabels(false)
            foreground.isHidden = false
            foreground.layoutSubtreeIfNeeded()
            if let overlay = motionOverlay, !overlay.isHidden,
               crossfade > 0, !ShelfInteractionMotion.reduced, window?.isVisible == true {
                cancelHandoff()
                _ = ensureLabelsOverlay()
                let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
                ShelfGlassHandoff.crossfade(reveal:foreground.layer,conceal:overlay.layer,duration:crossfade,dark:dark)
                handoff.schedule(after:crossfade) { [weak self] in
                    self?.cancelHandoff(hideOverlay:true)
                }
            } else {
                cancelHandoff(hideOverlay:true)
            }
            return
        }
        cancelHandoff(hideOverlay:true)
        glassMotionPlate = false
        selectionOptics.setMotionPlate(active,crossfade:crossfade)
        refreshHover(animated:false)
    }
    private func update(animated:Bool, fromPosition:CGPoint? = nil) {
        let glass = usesLiquidGlass
        let inset = ShelfControlPlate.shadowInset
        let shadowFrame = bounds.insetBy(dx:-inset,dy:-inset)
        if shadowHost.frame != shadowFrame { shadowHost.frame = shadowFrame }
        if foreground.frame != bounds { foreground.frame = bounds }
        if indicatorView.frame != bounds { indicatorView.frame = bounds }
        if let overlay = motionOverlay, overlay.frame != bounds { overlay.frame = bounds }
        if let labels = labelsOverlay, labels.frame != bounds { labels.frame = bounds }
        var value = state.presentation
        value.mode = mode; value.size = bounds.size; value.glass = glass
        if state.presentation != value {
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) { state.presentation = value }
        }
        let trackPath = CGPath(roundedRect:bounds,cornerWidth:bounds.height/2,cornerHeight:bounds.height/2,transform:nil)
        let face = frame(for:mode)
        let pillPath = CGPath(roundedRect:face,cornerWidth:face.height/2,cornerHeight:face.height/2,transform:nil)
        if glass {
            selectionOptics.setMotionPlate(false)
            trackOptics.present(trackPath,glass:false,visible:false)
            selectionOptics.present(pillPath,glass:false,visible:false)
            shadowHost.isHidden = false
            let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
            let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            let selectionLayer = indicatorView.glassSelectionLayer
            let previous = fromPosition ?? selectionLayer.presentation()?.position ?? selectionLayer.position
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
                selectionLayer.add(motion,forKey:"shelf-position")
            } else if moved { selectionLayer.removeAnimation(forKey:"shelf-position") }
            if glassMotionPlate { syncGlassMotionAppearance() }
            else { refreshHover(animated:false) }
            return
        }
        if handoff.active || motionOverlay?.isHidden == false || labelsOverlay?.isHidden == false {
            cancelHandoff(hideOverlay:true)
        }
        glassMotionPlate = false
        foreground.isHidden = false
        shadowHost.isHidden = true
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        indicatorView.presentSelection(face,visible:false,dark:dark,opaque:false)
        trackOptics.present(trackPath,glass:false,visible:true)
        let previous = fromPosition ?? plate.presentation()?.position ?? plate.position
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
            plate.add(motion,forKey:"shelf-position")
        } else if moved { plate.removeAnimation(forKey:"shelf-position") }
        refreshHover(animated:false)
    }
}
