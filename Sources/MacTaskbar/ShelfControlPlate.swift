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
        var motionPlate = false
        var size = CGSize.zero
    }
    @Published var presentation = Presentation()
}
private struct ShelfExteriorShadow: View {
    let outline: Path
    let opacity: Double
    let radius: CGFloat
    let y: CGFloat
    var body: some View {
        ShelfControlOutline(path:outline)
            .fill(Color.black)
            .shadow(color:Color.black.opacity(opacity),radius:radius,y:y)
            .overlay {
                ZStack {
                    ShelfControlOutline(path:outline).fill(Color.black)
                    ShelfControlOutline(path:outline).stroke(Color.black,lineWidth:0.8)
                }.blendMode(.destinationOut)
            }
            .compositingGroup()
    }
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
                    if !opaque {
                        ShelfExteriorShadow(outline:value.outline,opacity:dark ? 0.25 : 0.14,radius:8,y:3)
                    }
                    ShelfControlOutline(path:value.outline)
                        .fill(opaque
                            ? Color(nsColor:.windowBackgroundColor)
                            : (value.glass && dark ? Color.white : Color.black)
                                .opacity(value.glass ? 0.08 : dark ? 0.20 : 0.055))
                }
            } else if value.motionPlate {
                if opaque {
                    ShelfControlOutline(path:value.outline)
                        .fill(Color(nsColor:.controlBackgroundColor))
                        .overlay(ShelfControlOutline(path:value.outline)
                            .stroke(Color.primary.opacity(0.18),lineWidth:0.5))
                } else {
                    ZStack {
                        ShelfExteriorShadow(outline:value.outline,
                                            opacity:role == .button ? (dark ? 0.34 : 0.22) : (dark ? 0.24 : 0.16),
                                            radius:role == .button ? 10 : 7,y:role == .button ? 4 : 3)
                        ShelfControlOutline(path:value.outline)
                            .fill(Color.white.opacity(dark ? 0.12 : 0.43))
                            .overlay(ShelfControlOutline(path:value.outline)
                                .stroke(Color.white.opacity(dark ? 0.14 : 0.28),lineWidth:0.5))
                    }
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
            .shadow(color:Color.black.opacity(role == .button && !value.motionPlate ? (dark ? 0.25 : 0.14) : 0),radius:8,y:3)
            .accessibilityHidden(true)
    }
}

/// The same optical host stays alive at rest, in the mesh's live sibling plane,
/// on reversal and at settlement. During playback its native frame stays in the
/// shared viewport; SwiftUI draws the same outline in carrier coordinates.
/// Its public layer alone owns selection motion.
@MainActor final class ShelfControlPlate: NSView {
    static let shadowInset: CGFloat = 24
    private let state = ShelfControlPlateState()
    private let host: NSHostingView<ShelfControlPlateContent>
    private var requestedGlass = false
    private(set) var motionPlate = false
    private(set) var outline = CGPath(rect:.zero,transform:nil)
    private(set) var faceFrame = CGRect.zero
    override var isFlipped: Bool { true }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    init(role:ShelfControlPlateRole) {
        host = NSHostingView(rootView:ShelfControlPlateContent(state:state,role:role))
        super.init(frame:.zero); wantsLayer = true; clipsToBounds = false
        setAccessibilityElement(false); setAccessibilityHidden(true)
        host.sizingOptions = []; host.clipsToBounds = false
        addSubview(host)
    }
    required init?(coder:NSCoder) { fatalError() }
    func present(_ path:CGPath, glass:Bool, visible:Bool = true, carrier:CGRect? = nil) {
        requestedGlass = glass
        faceFrame = path.boundingBoxOfPath
        let area = faceFrame.insetBy(dx:-Self.shadowInset,dy:-Self.shadowInset)
        let outer = carrier ?? area
        if frame != outer { frame = outer }
        if host.frame != bounds { host.frame = bounds }
        isHidden = !visible
        var offset = CGAffineTransform(translationX:-frame.minX,y:-frame.minY)
        outline = path.copy(using:&offset)!
        let value = ShelfControlPlateState.Presentation(outline:Path(outline),glass:glass && !motionPlate,motionPlate:glass && motionPlate,size:bounds.size)
        guard state.presentation != value else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { state.presentation = value }
    }
    func setMotionPlate(_ active: Bool) {
        guard motionPlate != active else { return }
        motionPlate = active
        var next = state.presentation
        next.glass = requestedGlass && !active
        next.motionPlate = requestedGlass && active
        guard state.presentation != next else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { state.presentation = next }
    }
}
