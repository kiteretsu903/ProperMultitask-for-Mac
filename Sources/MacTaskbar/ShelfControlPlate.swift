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
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let value = state.presentation
        Group {
            if role == .track {
                ShelfControlOutline(path:value.outline)
                    .fill((value.glass && colorScheme == .dark ? Color.white : Color.black)
                        .opacity(value.glass ? 0.08 : colorScheme == .dark ? 0.20 : 0.055))
            } else if #available(macOS 26.0,*), value.glass {
                Color.clear.glassEffect(.regular,in:ShelfControlOutline(path:value.outline))
            } else if role == .button {
                ShelfControlOutline(path:value.outline)
                    .fill(Color.white.opacity(colorScheme == .dark ? 0.12 : 0.8))
                    .overlay(ShelfControlOutline(path:value.outline).stroke(Color.primary.opacity(0.10),lineWidth:0.5))
            } else {
                ShelfControlOutline(path:value.outline)
                    .fill(Color.white.opacity(colorScheme == .dark ? 0.17 : 0.9))
            }
        }.frame(width:value.size.width,height:value.size.height)
            .shadow(color:Color.black.opacity(role == .button ? (colorScheme == .dark ? 0.25 : 0.14) : 0),radius:8,y:3)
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
        faceFrame = path.boundingBoxOfPath
        let area = faceFrame.insetBy(dx:-Self.shadowInset,dy:-Self.shadowInset)
        let outer = carrier ?? area
        if frame != outer { frame = outer }
        if host.frame != bounds { host.frame = bounds }
        isHidden = !visible
        var offset = CGAffineTransform(translationX:-frame.minX,y:-frame.minY)
        outline = path.copy(using:&offset)!
        let value = ShelfControlPlateState.Presentation(outline:Path(outline),glass:glass,size:bounds.size)
        guard state.presentation != value else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { state.presentation = value }
    }
    func freezePosition() {
        guard let layer, layer.animation(forKey:"shelf-position") != nil else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if let pose = layer.presentation() {
            let delta = CGPoint(x:pose.position.x-layer.position.x,y:pose.position.y-layer.position.y)
            frame = frame.offsetBy(dx:delta.x,dy:delta.y)
            faceFrame = faceFrame.offsetBy(dx:delta.x,dy:delta.y)
        }
        // An unattached retained canvas has no presentation yet, but its pending
        // selection clip must also relinquish the layer to the Genie owner.
        layer.removeAnimation(forKey:"shelf-position")
        CATransaction.commit()
    }
}
