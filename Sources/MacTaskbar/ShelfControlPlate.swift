import AppKit
import SwiftUI

enum ShelfControlPlateRole { case track, selection, button }
private struct ShelfControlOutline: Shape {
    let path: Path
    func path(in rect:CGRect) -> Path { path }
}
@MainActor private final class ShelfControlPlateState: ObservableObject {
    struct Presentation: Equatable {
        var outline = Path()
        var glass = false
        var size = CGSize.zero
    }
    @Published var presentation = Presentation()
}
@MainActor private struct ShelfControlPlateContent: View {
    @ObservedObject var state: ShelfControlPlateState
    let role: ShelfControlPlateRole
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let value = state.presentation
        let dark = colorScheme == .dark
        Group {
            if role == .track {
                ZStack {
                    if !opaque, !value.glass, !value.outline.boundingRect.isEmpty {
                        ShelfExteriorShadow(shape:ShelfControlOutline(path:value.outline),opacity:dark ? 0.25 : 0.14,radius:8,y:3)
                    }
                    ShelfControlOutline(path:value.outline)
                        .fill(opaque
                            ? Color(nsColor:.windowBackgroundColor)
                            : (value.glass && dark ? Color.white : Color.black)
                                .opacity(value.glass ? 0.08 : dark ? 0.20 : 0.055))
                }
            } else if #available(macOS 26.0,*), value.glass {
                Color.clear.glassEffect(.regular,in:ShelfControlOutline(path:value.outline))
            } else if role == .button {
                ShelfControlOutline(path:value.outline)
                    .fill(Color.white.opacity(dark ? 0.12 : 0.8))
                    .overlay(ShelfControlOutline(path:value.outline).stroke(Color.primary.opacity(0.10),lineWidth:0.5))
            } else {
                ShelfControlOutline(path:value.outline)
                    .fill(Color.white.opacity(dark ? 0.17 : 0.9))
            }
        }.frame(width:value.size.width,height:value.size.height)
            .accessibilityHidden(true)
    }
}
@MainActor private struct ShelfControlPlateShadowContent: View {
    @ObservedObject var state: ShelfControlPlateState
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let value = state.presentation
        let dark = colorScheme == .dark
        Group {
            if !value.outline.boundingRect.isEmpty {
                ShelfExteriorShadow(
                    shape:ShelfControlOutline(path:value.outline),
                    opacity:dark ? 0.25 : 0.14,
                    radius:8,
                    y:3
                )
            }
        }.frame(width:value.size.width,height:value.size.height).accessibilityHidden(true)
    }
}
@MainActor private struct ShelfControlPlateMotionContent: View {
    @ObservedObject var state: ShelfControlPlateState
    let role: ShelfControlPlateRole
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let value = state.presentation
        let dark = colorScheme == .dark
        let shapeBounds = value.outline.boundingRect
        let surface: ShelfGlassMotionSurface<ShelfControlOutline> = if role == .selection {
            ShelfGlassMotionSurface(
                shape:ShelfControlOutline(path:value.outline),
                opaque:opaque,
                fillWhite:dark ? 0.520 : 0.986,
                fillOpacity:dark ? 0.336 : 0.424,
                shapeBounds:shapeBounds,
                containerSize:value.size,
                outerRimTop:dark ? 0.00 : 0.10,
                outerRimSide:dark ? 0.24 : 0.24,
                outerRimBottom:dark ? 0.00 : 0.12,
                shadowOpacity:dark ? 0.024 : 0.022,
                shadowRadius:4.5,
                shadowY:2.5,
                bevel:dark
                    ? .init(crestTop: 0.135, crestBottom: 0.145, crestWidth: 1.8, bloomTop: 0.055, bloomBottom: 0.060, bloomDepth: 6.0)
                    : .init(crestTop: 0.38, crestBottom: 0.40, crestWidth: 1.85, bloomTop: 0.120, bloomBottom: 0.130, bloomDepth: 6.0)
            )
        } else {
            ShelfGlassMotionSurface.button(
                shape:ShelfControlOutline(path:value.outline),
                shapeBounds:shapeBounds,
                containerSize:value.size,
                dark:dark,
                opaque:opaque
            )
        }
        surface.frame(width:value.size.width,height:value.size.height).accessibilityHidden(true)
    }
}

/// The same optical host stays alive at rest, in the mesh's live sibling plane,
/// on reversal and at settlement. During playback its native frame stays in the
/// shared viewport; SwiftUI draws the same outline in carrier coordinates.
/// Its public layer alone owns selection motion.
@MainActor final class ShelfControlPlate: NSView {
    static let shadowInset: CGFloat = 24
    private let role: ShelfControlPlateRole
    private let state = ShelfControlPlateState()
    private let shadowHost: NSHostingView<ShelfControlPlateShadowContent>?
    private let host: NSHostingView<ShelfControlPlateContent>
    private var motionOverlay: NSHostingView<ShelfControlPlateMotionContent>?
    private var requestedGlass = false
    private(set) var motionPlate = false
    private let handoff = ShelfGlassHandoffController()
    private(set) var outline = CGPath(rect:.zero,transform:nil)
    private(set) var faceFrame = CGRect.zero
    override var isFlipped: Bool { true }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    init(role:ShelfControlPlateRole) {
        self.role = role
        if role == .button {
            let shadow = NSHostingView(rootView:ShelfControlPlateShadowContent(state:state))
            shadow.sizingOptions = []; shadow.wantsLayer = true; shadow.clipsToBounds = false
            shadow.setAccessibilityElement(false); shadow.setAccessibilityHidden(true)
            shadowHost = shadow
        } else {
            shadowHost = nil
        }
        host = NSHostingView(rootView:ShelfControlPlateContent(state:state,role:role))
        super.init(frame:.zero); wantsLayer = true; clipsToBounds = false
        setAccessibilityElement(false); setAccessibilityHidden(true)
        host.sizingOptions = []; host.wantsLayer = true; host.clipsToBounds = false
        if let shadowHost { addSubview(shadowHost) }
        addSubview(host)
    }
    required init?(coder:NSCoder) { fatalError() }
    private func cancelHandoff(hideOverlay: Bool = false) {
        handoff.cancel(reveal:[host.layer],conceal:[motionOverlay?.layer]) {
            if hideOverlay { self.motionOverlay?.isHidden = true }
        }
    }
    private func syncMotionAppearance() {
        let showMotion = motionPlate && requestedGlass && role != .track
        host.isHidden = showMotion
        if showMotion {
            let overlay: NSHostingView<ShelfControlPlateMotionContent>
            if let existing = motionOverlay { overlay = existing }
            else {
                let created = NSHostingView(rootView:ShelfControlPlateMotionContent(state:state,role:role))
                created.sizingOptions = []; created.wantsLayer = true; created.clipsToBounds = false
                created.setAccessibilityElement(false); created.setAccessibilityHidden(true)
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
    func present(_ path:CGPath, glass:Bool, visible:Bool = true, carrier:CGRect? = nil) {
        requestedGlass = glass
        faceFrame = path.boundingBoxOfPath
        let area = faceFrame.insetBy(dx:-Self.shadowInset,dy:-Self.shadowInset)
        let outer = carrier ?? area
        if frame != outer { frame = outer }
        if let shadowHost, shadowHost.frame != bounds { shadowHost.frame = bounds }
        if host.frame != bounds { host.frame = bounds }
        if let overlay = motionOverlay, overlay.frame != bounds { overlay.frame = bounds }
        isHidden = !visible
        var offset = CGAffineTransform(translationX:-frame.minX,y:-frame.minY)
        outline = path.copy(using:&offset)!
        let value = ShelfControlPlateState.Presentation(outline:Path(outline),glass:glass,size:bounds.size)
        if state.presentation != value {
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) { state.presentation = value }
        }
        if (!glass || role == .track) && (handoff.active || motionOverlay?.isHidden == false) {
            cancelHandoff(hideOverlay:true); syncMotionAppearance()
        } else if motionPlate {
            syncMotionAppearance()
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
        host.isHidden = false
        host.layoutSubtreeIfNeeded()
        if let overlay = motionOverlay, !overlay.isHidden, requestedGlass, role != .track,
           crossfade > 0, !ShelfInteractionMotion.reduced, window?.isVisible == true {
            cancelHandoff()
            let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
            ShelfGlassHandoff.crossfade(reveal:host.layer,conceal:overlay.layer,duration:crossfade,dark:dark)
            handoff.schedule(after:crossfade) { [weak self] in
                self?.cancelHandoff(hideOverlay:true)
            }
        } else {
            cancelHandoff(hideOverlay:true)
        }
    }
}
