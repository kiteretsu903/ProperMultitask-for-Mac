import AppKit
import SwiftUI

private final class SurfaceContentView: NSView {
    override func hitTest(_ point:NSPoint) -> NSView? {
        let hit = super.hitTest(point); return hit === self ? nil : hit
    }
}

struct NormalPanelFill<S: Shape>: View {
    let shape: S
    let brightenLight: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        if opaque {
            shape.fill(Color(nsColor:.windowBackgroundColor))
        } else {
            shape.fill(.regularMaterial).overlay {
                if brightenLight && scheme == .light {
                    shape.fill(Color.white.opacity(0.24)).allowedDynamicRange(.standard)
                }
            }
        }
    }
}

@MainActor private final class MaterialSurfaceState: ObservableObject {
    struct Value: Equatable {
        var size = CGSize.zero
        var offset = CGSize.zero
        var radius:CGFloat = 0
        var glass = false
        var calibrated = false
        var tint = NSColor.clear
        var samplingOutset:CGFloat = 0
        func glassCornerRadius(for size: CGSize) -> CGFloat {
            let side = min(size.width,size.height)
            return min(side/2,radius)
        }
        var outline:Path {
            let rect = CGRect(origin:.zero,size:size)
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
        let value = state.value
        surfaceLayer(value:value,shape:MaterialSurfaceOutline(outline:value.outline),size:value.size)
            .frame(width:value.size.width,height:value.size.height,alignment:.topLeading)
            .offset(value.offset)
            .environment(\.appearsActive,true).accessibilityHidden(true)
    }
    @ViewBuilder private func surfaceLayer<S: Shape>(value: MaterialSurfaceState.Value, shape: S, size: CGSize) -> some View {
        ZStack {
            if foreground {
                shape.fill(Color(nsColor:value.tint)).allowedDynamicRange(.standard)
            } else if value.glass, value.calibrated {
                ShelfGlassMotionSurface.button(
                    shape:shape,
                    shapeBounds:CGRect(origin:.zero,size:size),
                    containerSize:size,
                    dark:scheme == .dark,
                    opaque:opaque
                )
            } else if value.glass, #available(macOS 26,*) {
                Color.clear.glassEffect(.regular,in:RoundedRectangle(cornerRadius:value.glassCornerRadius(for:size),style:.continuous))
            } else {
                NormalPanelFill(shape:Rectangle(),brightenLight:true)
                    .frame(width:size.width+2*value.samplingOutset,height:size.height+2*value.samplingOutset)
                    .frame(width:size.width,height:size.height).clipShape(shape)
            }
        }
    }
}
/// A stable owned CA/content boundary. Public SwiftUI authors every material,
/// outline and tint; input/content never reparent when appearance changes.
@MainActor final class MaterialSurface: NSView {
    private let state = MaterialSurfaceState()
    private let content = SurfaceContentView()
    private let host: ShelfPassiveTileHost<MaterialSurfaceContent>
    private let ink: ShelfPassiveTileHost<MaterialSurfaceContent>
    private var radius:CGFloat = 0
    private var revealFrame: CGRect?
    var backdropSamplingOutset:CGFloat = 0 { didSet { update() } }
    var renderingMode:SurfaceRenderingMode = .normal { didSet { update() } }
    var calibratedGlass = false { didSet { update() } }
    var usesLiquidGlass:Bool { renderingMode.resolved == .liquidGlass }
    private(set) var backdropVisible = true
    var tintColor:NSColor = .clear { didSet { update() } }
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
    override func layout() { super.layout(); update() }
    func addContent(_ view:NSView) { if view.superview !== content { content.addSubview(view) } }
    func setShape(radius:CGFloat) { self.radius = radius; update() }
    // Only the SwiftUI material and its tint move inside the fixed AppKit host.
    // At rest the same glass effect continues sampling the same window.
    func setRevealFrame(_ frame: CGRect?, radius: CGFloat) {
        revealFrame = frame
        setShape(radius:radius)
        layoutSubtreeIfNeeded()
    }
    func setBackdropVisible(_ visible:Bool) {
        backdropVisible = visible
        host.isHidden = !visible
    }
    func suspendGenieOptics() -> () -> Void {
        let hidden = host.isHidden; host.isHidden = true
        return { [weak self] in self?.host.isHidden = hidden }
    }
    private func update() {
        let tint = tintColor.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
        let rect = revealFrame ?? bounds
        let offset = CGSize(width:rect.midX-bounds.midX,height:rect.midY-bounds.midY)
        let value = MaterialSurfaceState.Value(size:rect.size,offset:offset,radius:radius,glass:usesLiquidGlass,
            calibrated:calibratedGlass,tint:tint,samplingOutset:backdropSamplingOutset)
        ink.isHidden = value.tint.alphaComponent == 0
        guard state.value != value else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { state.value = value }
    }
}
