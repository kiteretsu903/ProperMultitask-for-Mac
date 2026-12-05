import TaskbarCore
import AppKit
import SwiftUI

@MainActor private final class ShelfModeState: ObservableObject {
    struct Presentation: Equatable {
        var mode = ShelfBrowseMode.custom
        var size = CGSize.zero
        var glass = false
        var measuredMode: ShelfBrowseMode? = nil
        var measuredSize = CGSize.zero
        var pillFrame: CGRect? = nil
        var labelFrames: [CGRect] = []
    }
    @Published var presentation = Presentation()
    var choose: ((ShelfBrowseMode) -> Void)?
}
@MainActor private struct ShelfModeContent: View {
    @ObservedObject var state: ShelfModeState
    var body: some View {
        let value = state.presentation
        HStack(spacing:0) {
            ForEach(ShelfBrowseMode.allCases,id:\.self) { mode in
                Button { state.choose?(mode) } label: {
                    Text(mode.title).font(.system(size:value.glass ? 13 : 12,weight:.medium))
                        .foregroundStyle(value.glass || value.mode == mode ? Color.primary : Color.secondary)
                        .frame(width:max(0,(value.size.width-8)/3),height:max(0,value.size.height-8))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("shelf-mode-"+mode.rawValue)
                .accessibilityValue(value.mode == mode ? "Selected" : "")
                .accessibilityAddTraits(value.mode == mode ? .isSelected : [])
            }
        }.padding(4)
        .frame(width:value.size.width,height:value.size.height)
        .accessibilityElement(children:.contain)
        .accessibilityIdentifier("shelf-mode-tabs").accessibilityLabel("App Panel view")
    }
}
@available(macOS 27.0, *)
@MainActor private final class ShelfNativeModeTabsControl: NSSegmentedControl {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
@MainActor private struct ShelfModeMotionContent: View {
    @ObservedObject var state: ShelfModeState
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let value = state.presentation
        let dark = colorScheme == .dark
        let index = ShelfBrowseMode.allCases.firstIndex(of:value.mode) ?? 0
        let pillWidth = max(0,(value.size.width-8)/3)
        let pillHeight = max(0,value.size.height-8)
        let pillBounds = (value.measuredMode == value.mode && value.measuredSize == value.size ? value.pillFrame : nil)
            ?? CGRect(x:4+CGFloat(index)*pillWidth,y:4,width:pillWidth,height:pillHeight)
        let pillPath = Path(CGPath(roundedRect:pillBounds,cornerWidth:pillBounds.height/2,cornerHeight:pillBounds.height/2,transform:nil))
        ZStack(alignment:.topLeading) {
            Capsule()
                .fill(opaque
                    ? Color(nsColor:.windowBackgroundColor)
                    : (dark ? Color.white : Color.black).opacity(0.076))
                .frame(width:value.size.width,height:value.size.height)
            ShelfGlassMotionSurface(
                shape:ShelfModePillOutline(path:pillPath),
                opaque:opaque,
                fillWhite:dark ? 0.565 : 0.992,
                fillOpacity:dark ? 0.365 : 0.428,
                shapeBounds:pillBounds,
                containerSize:value.size,
                outerRimTop:dark ? 0.00 : 0.14,
                outerRimSide:dark ? 0.24 : 0.24,
                outerRimBottom:dark ? 0.00 : 0.18,
                shadowOpacity:dark ? 0.024 : 0.022,
                shadowRadius:4.5,
                shadowY:2.5,
                bevel:dark
                    ? .init(crestTop: 0.135, crestBottom: 0.145, crestWidth: 1.8, bloomTop: 0.055, bloomBottom: 0.060, bloomDepth: 6.0)
                    : .init(crestTop: 0.36, crestBottom: 0.39, crestWidth: 1.85, bloomTop: 0.115, bloomBottom: 0.130, bloomDepth: 6.0)
            )
            .frame(width:value.size.width,height:value.size.height)
        }
        .frame(width:value.size.width,height:value.size.height)
        .accessibilityHidden(true)
    }
}
@MainActor private struct ShelfModeMotionLabelsContent: View {
    @ObservedObject var state: ShelfModeState
    var body: some View {
        let value = state.presentation
        let pillWidth = max(0,(value.size.width-8)/3)
        let pillHeight = max(0,value.size.height-8)
        ZStack(alignment:.topLeading) {
            if value.measuredSize == value.size, value.labelFrames.count == ShelfBrowseMode.allCases.count {
                ForEach(Array(ShelfBrowseMode.allCases.enumerated()), id:\.element) { i, item in
                    let rect = value.labelFrames[i]
                    Text(item.title)
                        .font(.system(size:13,weight:.regular))
                        .foregroundStyle(Color.primary)
                        .frame(width:rect.width,height:rect.height)
                        .position(x:rect.midX,y:rect.midY)
                }
            } else {
                HStack(spacing:0) {
                    ForEach(ShelfBrowseMode.allCases,id:\.self) { item in
                        Text(item.title)
                            .font(.system(size:13,weight:.regular))
                            .foregroundStyle(Color.primary)
                            .frame(width:pillWidth,height:pillHeight)
                    }
                }
                .padding(4)
                .frame(width:value.size.width,height:value.size.height)
            }
        }
        .frame(width:value.size.width,height:value.size.height)
        .accessibilityHidden(true)
    }
}
private struct ShelfModePillOutline: Shape {
    let path: Path
    func path(in rect:CGRect) -> Path { path }
}
@MainActor private final class ShelfModeHost: NSHostingView<ShelfModeContent> {
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
}
@MainActor final class ShelfModePicker: NSView {
    private let state = ShelfModeState()
    private let foreground: ShelfModeHost
    private var nativeTabsControl: NSSegmentedControl?
    private var nativeTabsMotionOverlay: ShelfPassiveTileHost<ShelfModeMotionContent>?
    private var nativeTabsLabelsOverlay: ShelfPassiveTileHost<ShelfModeMotionLabelsContent>?
    private let handoff = ShelfGlassHandoffController()
    private var nativeMotionPlate = false
    private var measuredMode: ShelfBrowseMode?
    private var measuredSize = CGSize.zero
    private var measuredPillFrame: CGRect?
    private var measuredLabelFrames: [CGRect] = []
    let trackOptics = ShelfControlPlate(role:.track)
    let selectionOptics = ShelfControlPlate(role:.selection)
    var plate: CALayer { selectionOptics.layer! }
    private(set) var mode = ShelfBrowseMode.custom
    private var pendingMode: ShelfBrowseMode?
    private var pendingChange: DispatchWorkItem?
    var changed: ((ShelfBrowseMode) -> Void)?
    var usesNativeGlassTabs: Bool {
        if #available(macOS 27.0,*) { return renderingMode.resolved == .liquidGlass }
        return false
    }
    var motionPlate: Bool { usesNativeGlassTabs ? nativeMotionPlate : selectionOptics.motionPlate }
    var selectedPillOutline: CGPath {
        if usesNativeGlassTabs, nativeTabsControl?.isHidden == false {
            measureNativeTabsGeometry()
        }
        let face = (usesNativeGlassTabs && measuredMode == mode && measuredSize == bounds.size)
            ? (measuredPillFrame ?? frame(for:mode))
            : frame(for:mode)
        return CGPath(roundedRect:face,cornerWidth:face.height/2,cornerHeight:face.height/2,transform:nil)
    }
    var retainedNativeTabsView: NSView? { nativeTabsControl }
    var retainedNativeTabsMotionOverlay: NSView? { nativeTabsMotionOverlay }
    var retainedNativeTabsLabelsOverlay: NSView? { nativeTabsLabelsOverlay }
    var renderingMode: SurfaceRenderingMode = .normal {
        didSet {
            guard oldValue != renderingMode else { return }
            pendingChange?.cancel(); pendingChange = nil; pendingMode = nil
            update(animated:false)
        }
    }
    static func backgroundColor(dark:Bool) -> NSColor {
        NSColor.black.withAlphaComponent(dark ? 0.20 : 0.055)
    }
    override var isFlipped: Bool { true }
    override init(frame:NSRect) {
        foreground = ShelfModeHost(rootView:ShelfModeContent(state:state))
        super.init(frame:frame); wantsLayer = true; clipsToBounds = false
        setAccessibilityElement(false)
        for view in [trackOptics,selectionOptics,foreground] { addSubview(view) }
        foreground.sizingOptions = []
        state.choose = { [weak self] in self?.choose($0) }
        update(animated:false)
    }
    required init?(coder:NSCoder) { fatalError() }
    @objc private func nativeTabPicked(_ sender: NSSegmentedControl) {
        guard sender.selectedSegment >= 0, sender.selectedSegment < ShelfBrowseMode.allCases.count else { return }
        let next = ShelfBrowseMode.allCases[sender.selectedSegment]
        guard next != mode else {
            pendingChange?.cancel(); pendingChange = nil; pendingMode = nil
            return
        }
        choose(next)
    }
    func choose(_ value:ShelfBrowseMode) {
        pendingChange?.cancel()
        pendingMode = value
        let change = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingChange = nil
            self.pendingMode = nil
            self.changed?(value)
            if self.mode != value, let control = self.nativeTabsControl {
                let index = ShelfBrowseMode.allCases.firstIndex(of:self.mode) ?? 0
                if control.selectedSegment != index { control.selectedSegment = index }
            }
        }
        pendingChange = change
        // Complete button tracking before the controller replaces its content.
        RunLoop.main.perform(inModes:[.default]) { change.perform() }
    }
    func select(_ value:ShelfBrowseMode, animated:Bool = true) {
        guard mode != value else { return }
        pendingChange?.cancel(); pendingChange = nil; pendingMode = nil
        mode = value; update(animated:animated)
    }
    override func layout() { super.layout(); update(animated:false) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); update(animated:false) }
    func frame(for value:ShelfBrowseMode) -> CGRect {
        let index = ShelfBrowseMode.allCases.firstIndex(of:value)!
        let width = max(0,(bounds.width-8)/3)
        return CGRect(x:4+CGFloat(index)*width,y:4,width:width,height:max(0,bounds.height-8))
    }
    private func measureNativeTabsGeometry() {
        guard usesNativeGlassTabs,
              let control = nativeTabsControl, !control.isHidden,
              bounds.width > 0, bounds.height > 0
        else { return }
        control.layoutSubtreeIfNeeded()
        if control.layer == nil {
            control.displayIfNeeded()
            CATransaction.flush()
        }
        guard let initialLayer = control.layer else { return }
        func topLeftRect(for layer: CALayer, in root: CALayer) -> CGRect {
            let rect = root.convert(layer.bounds,from:layer)
            if root.isGeometryFlipped { return rect }
            return CGRect(x:rect.minX,y:bounds.height-rect.maxY,width:rect.width,height:rect.height)
        }
        let containerBounds = bounds.insetBy(dx:-2,dy:-2)
        let targetPillHeight = bounds.height - 8
        var foundPill: CGRect?
        var labelCandidates: [CGRect] = []
        func visit(_ layer: CALayer, root: CALayer) {
            guard !layer.isHidden, layer.opacity > 0.01 else { return }
            let rect = topLeftRect(for:layer,in:root)
            if foundPill == nil,
               abs(rect.height - targetPillHeight) <= 1.5,
               abs(layer.cornerRadius - rect.height / 2) <= 1.5,
               rect.width >= 36, rect.width <= bounds.width - 20,
               containerBounds.contains(rect) {
                foundPill = rect
            }
            let children = layer.sublayers ?? []
            if children.isEmpty,
               rect.height >= 12, rect.height <= 22,
               rect.width >= 12, rect.width <= bounds.width * 0.6,
               abs(rect.midY - bounds.height / 2) <= 4,
               containerBounds.contains(rect),
               !labelCandidates.contains(where: { abs($0.midX - rect.midX) < 4 && abs($0.width - rect.width) < 4 }) {
                labelCandidates.append(rect)
            }
            for child in children { visit(child,root:root) }
        }
        visit(initialLayer,root:initialLayer)
        if foundPill == nil || labelCandidates.count != ShelfBrowseMode.allCases.count {
            control.needsDisplay = true
            control.displayIfNeeded()
            CATransaction.flush()
            if (control.layer?.sublayers ?? []).isEmpty {
                control.window?.displayIfNeeded()
                CATransaction.flush()
            }
            foundPill = nil
            labelCandidates.removeAll()
            if let flushedLayer = control.layer {
                visit(flushedLayer,root:flushedLayer)
            }
        }
        labelCandidates.sort { $0.minX < $1.minX }
        if let foundPill {
            measuredPillFrame = foundPill
            measuredMode = mode
            measuredSize = bounds.size
        }
        if labelCandidates.count == ShelfBrowseMode.allCases.count {
            measuredLabelFrames = labelCandidates
            measuredSize = bounds.size
        }
        var next = state.presentation
        next.measuredMode = measuredMode
        next.measuredSize = measuredSize
        next.pillFrame = measuredPillFrame
        next.labelFrames = measuredLabelFrames
        if state.presentation != next {
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) { state.presentation = next }
        }
    }
    private func cancelNativeHandoff(hideOverlay: Bool = false) {
        handoff.cancel(reveal:[nativeTabsControl?.layer],conceal:[nativeTabsMotionOverlay?.layer]) {
            if hideOverlay {
                self.nativeTabsMotionOverlay?.isHidden = true
                self.nativeTabsLabelsOverlay?.isHidden = true
            }
        }
    }
    private func ensureNativeLabelsOverlay(above sibling: NSView) {
        let labels: ShelfPassiveTileHost<ShelfModeMotionLabelsContent>
        if let existing = nativeTabsLabelsOverlay { labels = existing }
        else {
            let created = ShelfPassiveTileHost(rootView:ShelfModeMotionLabelsContent(state:state))
            created.sizingOptions = []; created.wantsLayer = true; created.clipsToBounds = false
            created.setAccessibilityElement(false); created.setAccessibilityHidden(true)
            addSubview(created,positioned:.above,relativeTo:sibling)
            nativeTabsLabelsOverlay = created; labels = created
        }
        if labels.frame != bounds { labels.frame = bounds }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        labels.isHidden = false; labels.layer?.opacity = 1
        CATransaction.commit()
        labels.layoutSubtreeIfNeeded()
    }
    private func syncNativeMotionAppearance() {
        let showMotion = nativeMotionPlate && usesNativeGlassTabs
        if showMotion, nativeTabsControl?.isHidden == false {
            measureNativeTabsGeometry()
        }
        nativeTabsControl?.isHidden = showMotion
        if showMotion {
            let overlay: ShelfPassiveTileHost<ShelfModeMotionContent>
            if let existing = nativeTabsMotionOverlay { overlay = existing }
            else {
                let created = ShelfPassiveTileHost(rootView:ShelfModeMotionContent(state:state))
                created.sizingOptions = []; created.wantsLayer = true; created.clipsToBounds = false
                created.setAccessibilityElement(false); created.setAccessibilityHidden(true)
                if let control = nativeTabsControl {
                    addSubview(created,positioned:.above,relativeTo:control)
                } else {
                    addSubview(created)
                }
                nativeTabsMotionOverlay = created; overlay = created
            }
            if overlay.frame != bounds { overlay.frame = bounds }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            overlay.isHidden = false; overlay.layer?.opacity = 1
            CATransaction.commit()
            overlay.layoutSubtreeIfNeeded()
            ensureNativeLabelsOverlay(above:overlay)
        } else {
            nativeTabsMotionOverlay?.isHidden = true
            if !handoff.active { nativeTabsLabelsOverlay?.isHidden = true }
        }
    }
    func setMotionPlate(_ active: Bool, crossfade: TimeInterval = 0) {
        if usesNativeGlassTabs {
            if active {
                if nativeTabsControl?.isHidden == false {
                    measureNativeTabsGeometry()
                }
                cancelNativeHandoff()
                nativeMotionPlate = true
                syncNativeMotionAppearance()
                return
            }
            if !nativeMotionPlate && !handoff.active,
               nativeTabsMotionOverlay == nil || nativeTabsMotionOverlay?.isHidden == true,
               nativeTabsLabelsOverlay == nil || nativeTabsLabelsOverlay?.isHidden == true {
                return
            }
            if !nativeMotionPlate && handoff.active && crossfade > 0 { return }
            nativeMotionPlate = false
            nativeTabsControl?.isHidden = false
            nativeTabsControl?.layoutSubtreeIfNeeded()
            if let overlay = nativeTabsMotionOverlay, !overlay.isHidden,
               crossfade > 0, !ShelfInteractionMotion.reduced, window?.isVisible == true {
                cancelNativeHandoff()
                ensureNativeLabelsOverlay(above:overlay)
                let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
                ShelfGlassHandoff.crossfade(reveal:nativeTabsControl?.layer,conceal:overlay.layer,duration:crossfade,dark:dark)
                handoff.schedule(after:crossfade) { [weak self] in
                    self?.cancelNativeHandoff(hideOverlay:true)
                }
            } else {
                cancelNativeHandoff(hideOverlay:true)
            }
            return
        }
        cancelNativeHandoff(hideOverlay:true)
        nativeMotionPlate = false
        selectionOptics.setMotionPlate(active,crossfade:crossfade)
    }
    private func ensureNativeTabsControl() -> NSSegmentedControl? {
        if let existing = nativeTabsControl { return existing }
        guard #available(macOS 27.0,*) else { return nil }
        let control = ShelfNativeModeTabsControl(
            labels:ShelfBrowseMode.allCases.map(\.title),
            trackingMode:.selectOne,
            target:self,
            action:#selector(nativeTabPicked(_:))
        )
        control.controlSize = .extraLarge
        control.role = .tabs
        control.segmentDistribution = .fillEqually
        control.wantsLayer = true
        control.clipsToBounds = false
        control.setAccessibilityIdentifier("shelf-mode-tabs")
        control.setAccessibilityLabel("App Panel view")
        control.selectedSegment = ShelfBrowseMode.allCases.firstIndex(of:mode) ?? 0
        addSubview(control)
        nativeTabsControl = control
        return control
    }
    private func update(animated:Bool, fromPosition:CGPoint? = nil) {
        let glass = renderingMode.resolved == .liquidGlass
        let nativeTabs = usesNativeGlassTabs
        foreground.frame = bounds
        let value = ShelfModeState.Presentation(
            mode:mode,size:bounds.size,glass:glass,
            measuredMode:measuredMode,measuredSize:measuredSize,
            pillFrame:measuredPillFrame,labelFrames:measuredLabelFrames
        )
        if state.presentation != value {
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) { state.presentation = value }
        }
        let trackPath = CGPath(roundedRect:bounds,cornerWidth:bounds.height/2,cornerHeight:bounds.height/2,transform:nil)
        let face = frame(for:mode)
        let pillPath = CGPath(roundedRect:face,cornerWidth:face.height/2,cornerHeight:face.height/2,transform:nil)
        if nativeTabs {
            selectionOptics.setMotionPlate(false)
            foreground.isHidden = true
            trackOptics.present(trackPath,glass:glass,visible:false)
            selectionOptics.present(pillPath,glass:glass,visible:false)
            if let control = ensureNativeTabsControl() {
                if control.frame != bounds { control.frame = bounds }
                let target = pendingMode ?? mode
                let index = ShelfBrowseMode.allCases.firstIndex(of:target) ?? 0
                if control.selectedSegment != index { control.selectedSegment = index }
                control.isHidden = nativeMotionPlate
            }
            if let overlay = nativeTabsMotionOverlay, overlay.frame != bounds { overlay.frame = bounds }
            if let labels = nativeTabsLabelsOverlay, labels.frame != bounds { labels.frame = bounds }
            if nativeMotionPlate { syncNativeMotionAppearance() }
            return
        }
        if handoff.active || nativeTabsMotionOverlay?.isHidden == false || nativeTabsLabelsOverlay?.isHidden == false {
            cancelNativeHandoff(hideOverlay:true)
        }
        nativeMotionPlate = false
        nativeTabsControl?.isHidden = true
        nativeTabsMotionOverlay?.isHidden = true
        nativeTabsLabelsOverlay?.isHidden = true
        foreground.isHidden = false
        trackOptics.present(trackPath,glass:glass,visible:true)
        let previous = fromPosition ?? plate.presentation()?.position ?? plate.position
        let moved = selectionOptics.faceFrame != face
        CATransaction.begin(); CATransaction.setDisableActions(true)
        selectionOptics.present(pillPath,glass:glass,visible:true)
        CATransaction.commit()
        if moved && animated {
            let motion = CABasicAnimation(keyPath:"position")
            motion.fromValue = NSValue(point:previous); motion.toValue = NSValue(point:plate.position)
            motion.duration = ShelfInteractionMotion.reduced ? 0.10 : 0.24
            motion.timingFunction = CAMediaTimingFunction(controlPoints:0.2,0.8,0.2,1)
            ShelfMotionRate.configure(motion)
            plate.add(motion,forKey:"shelf-position")
        } else if moved { plate.removeAnimation(forKey:"shelf-position") }
    }
}
