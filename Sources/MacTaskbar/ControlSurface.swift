import AppKit
import SwiftUI

private final class SurfaceContentView: NSView {
    override func hitTest(_ point:NSPoint) -> NSView? {
        let hit = super.hitTest(point); return hit === self ? nil : hit
    }
}

@MainActor private final class MaterialSurfaceState: ObservableObject {
    struct Value: Equatable {
        var size = CGSize.zero
        var radius:CGFloat = 0
        var folderReference:CGFloat?
        var glass = false
        var tint = NSColor.clear
        var border:CGColor?
        var borderWidth:CGFloat = 0
        var samplingOutset:CGFloat = 0
        var outline:Path {
            let rect = CGRect(origin:.zero,size:size)
            if let folderReference { return Path(TemplateCapsule.path(in:rect,cornerReferenceSize:folderReference)) }
            return RoundedRectangle(cornerRadius:radius,style:.continuous).path(in:rect)
        }
    }
    @Published var value = Value()
}
private struct MaterialSurfaceOutline: Shape {
    let outline:Path
    func path(in rect:CGRect) -> Path { outline }
}
@MainActor private struct MaterialSurfaceContent: View {
    @ObservedObject var state: MaterialSurfaceState
    var foreground = false
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let value = state.value, shape = MaterialSurfaceOutline(outline:value.outline)
        ZStack {
            if foreground {
                shape.fill(Color(nsColor:value.tint)).allowedDynamicRange(.standard)
                if let border = value.border,value.borderWidth > 0 {
                    shape.stroke(Color(cgColor:border),lineWidth:value.borderWidth).allowedDynamicRange(.standard)
                }
            } else if value.glass, #available(macOS 26,*) {
                Color.clear.glassEffect(.regular,in:shape)
            } else {
                ZStack {
                    if opaque { scheme == .dark ? Color.black : Color.white }
                    else { Rectangle().fill(.ultraThinMaterial) }
                }.frame(width:value.size.width+2*value.samplingOutset,height:value.size.height+2*value.samplingOutset)
                    .frame(width:value.size.width,height:value.size.height).clipShape(shape)
            }
        }.frame(width:value.size.width,height:value.size.height)
            .environment(\.controlActiveState,.active).accessibilityHidden(true)
    }
}
@MainActor private struct MaterialSurfaceMotionContent: View {
    @ObservedObject var state: MaterialSurfaceState
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let value = state.value, shape = MaterialSurfaceOutline(outline:value.outline)
        ShelfGlassMotionSurface(
            shape:shape,
            dark:scheme == .dark,
            opaque:opaque,
            fillOpacity:scheme == .dark ? 0.12 : 0.43,
            shadowOpacity:scheme == .dark ? 0.30 : 0.18,
            shadowRadius:10,
            shadowY:4
        ).frame(width:value.size.width,height:value.size.height)
            .environment(\.controlActiveState,.active).accessibilityHidden(true)
    }
}

/// A stable owned CA/content boundary. Public SwiftUI authors every material,
/// outline, tint and border; input/content never reparent when appearance changes.
@MainActor final class MaterialSurface: NSView {
    private let state = MaterialSurfaceState()
    private let content = SurfaceContentView()
    private let host: ShelfPassiveTileHost<MaterialSurfaceContent>
    private let ink: ShelfPassiveTileHost<MaterialSurfaceContent>
    private var motionOverlay: ShelfPassiveTileHost<MaterialSurfaceMotionContent>?
    private var radius:CGFloat = 0
    private(set) var folderCornerReference:CGFloat?
    var folderBorderColor:CGColor? { didSet { update() } }
    var folderBorderWidth:CGFloat = 0 { didSet { update() } }
    var backdropSamplingOutset:CGFloat = 0 { didSet { update() } }
    var renderingMode:SurfaceRenderingMode = .normal { didSet { update() } }
    private(set) var motionPlate = false
    private let handoff = ShelfGlassHandoffController()
    var usesLiquidGlass:Bool { renderingMode.resolved == .liquidGlass }
    private(set) var backdropVisible = true
    private var storedTint = NSColor.clear
    var tintColor:NSColor { get { storedTint } set { setTint(newValue) } }
    var genieOpticalOutline:CGPath { state.value.outline.cgPath }
    override init(frame:NSRect) {
        host = ShelfPassiveTileHost(rootView:MaterialSurfaceContent(state:state))
        ink = ShelfPassiveTileHost(rootView:MaterialSurfaceContent(state:state,foreground:true))
        super.init(frame:frame)
        clipsToBounds = false; content.clipsToBounds = false
        for view in [host,ink] { view.sizingOptions = []; view.wantsLayer = true; view.clipsToBounds = false; view.setAccessibilityHidden(true) }
        for view in [host as NSView,ink,content] {
            view.frame = bounds; view.autoresizingMask = [.width,.height]; addSubview(view)
        }
        setAccessibilityElement(false); update()
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layout() { super.layout(); motionOverlay?.frame = bounds; update() }
    func addContent(_ view:NSView) { if view.superview !== content { content.addSubview(view) } }
    func setShape(radius:CGFloat) { self.radius = radius; update() }
    func setFolderShape(cornerReferenceSize:CGFloat) { folderCornerReference = cornerReferenceSize; update() }
    private func cancelHandoff(hideOverlay: Bool = false) {
        handoff.cancel(reveal:[host.layer],conceal:[motionOverlay?.layer]) {
            if hideOverlay { self.motionOverlay?.isHidden = true }
        }
    }
    private func syncMotionAppearance() {
        let showMotion = motionPlate && usesLiquidGlass && backdropVisible
        host.isHidden = !backdropVisible || showMotion
        if showMotion {
            let overlay: ShelfPassiveTileHost<MaterialSurfaceMotionContent>
            if let existing = motionOverlay { overlay = existing }
            else {
                let created = ShelfPassiveTileHost(rootView:MaterialSurfaceMotionContent(state:state))
                created.sizingOptions = []; created.wantsLayer = true; created.clipsToBounds = false
                created.autoresizingMask = [.width,.height]; created.setAccessibilityHidden(true)
                addSubview(created,positioned:.above,relativeTo:host)
                motionOverlay = created; overlay = created
            }
            if overlay.frame != bounds { overlay.frame = bounds }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            overlay.isHidden = false; overlay.layer?.opacity = 1
            CATransaction.commit()
            overlay.layoutSubtreeIfNeeded()
        } else {
            motionOverlay?.isHidden = true
        }
    }
    func setMotionPlate(_ active: Bool, crossfade: TimeInterval = 0) {
        if active {
            cancelHandoff()
            motionPlate = true
            syncMotionAppearance()
            return
        }
        if !motionPlate && !handoff.active && (motionOverlay == nil || motionOverlay?.isHidden == true) {
            return
        }
        if !motionPlate && handoff.active && crossfade > 0 { return }
        motionPlate = false
        host.isHidden = !backdropVisible
        host.layoutSubtreeIfNeeded()
        if let overlay = motionOverlay, !overlay.isHidden, usesLiquidGlass, backdropVisible,
           crossfade > 0, !ShelfInteractionMotion.reduced, window?.isVisible == true {
            cancelHandoff()
            let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
            ShelfGlassHandoff.crossfade(reveal:host.layer,conceal:overlay.layer,duration:crossfade,dark:dark,compensation:dark ? 0.18 : 0.78)
            handoff.schedule(after:crossfade) { [weak self] in
                self?.cancelHandoff(hideOverlay:true)
            }
        } else {
            cancelHandoff(hideOverlay:true)
        }
    }
    func setBackdropVisible(_ visible:Bool) {
        backdropVisible = visible
        if !visible { cancelHandoff(hideOverlay:true) }
        syncMotionAppearance()
    }
    func suspendGenieOptics() -> () -> Void {
        let hidden = host.isHidden; host.isHidden = true
        return { [weak self] in self?.host.isHidden = hidden }
    }
    func setTint(_ color:NSColor) {
        let rgb = color.usingColorSpace(.sRGB) ?? .clear
        func bounded(_ value:CGFloat) -> CGFloat { value.isFinite ? min(1,max(0,value)) : 0 }
        storedTint = NSColor(srgbRed:bounded(rgb.redComponent),green:bounded(rgb.greenComponent),blue:bounded(rgb.blueComponent),alpha:bounded(rgb.alphaComponent))
        update()
    }
    private func update() {
        let value = MaterialSurfaceState.Value(size:bounds.size,radius:radius,folderReference:folderCornerReference,
            glass:usesLiquidGlass,tint:tintColor,border:folderBorderColor,borderWidth:folderBorderWidth,samplingOutset:max(0,backdropSamplingOutset))
        if !usesLiquidGlass && (handoff.active || motionOverlay?.isHidden == false) {
            cancelHandoff(hideOverlay:true); syncMotionAppearance()
        }
        guard state.value != value else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { state.value = value }
        if motionPlate { syncMotionAppearance() }
    }
}
