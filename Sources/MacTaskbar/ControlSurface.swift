import AppKit
import SwiftUI

private final class SurfaceContentView: NSView {
    override func hitTest(_ point:NSPoint) -> NSView? {
        let hit = super.hitTest(point); return hit === self ? nil : hit
    }
}

enum NormalLightSurface {
    static let baseWhiteOpacity: Double = 0.24
}

@MainActor private final class MaterialSurfaceState: ObservableObject {
    struct Value: Equatable {
        var size = CGSize.zero
        var radius:CGFloat = 0
        var folderReference:CGFloat?
        var glass = false
        var calibrated = false
        var tint = NSColor.clear
        var border:CGColor?
        var borderWidth:CGFloat = 0
        var samplingOutset:CGFloat = 0
        var masksOutlineExternally = false
        func glassCornerRadius(for size: CGSize) -> CGFloat {
            let side = min(size.width,size.height)
            return min(side/2,radius)
        }
        var outline:Path {
            let rect = CGRect(origin:.zero,size:size)
            if masksOutlineExternally { return Path(rect) }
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
        let value = state.value
        surfaceLayer(value:value,shape:MaterialSurfaceOutline(outline:value.outline),size:value.size)
            .frame(width:value.size.width,height:value.size.height,alignment:.topLeading)
            .environment(\.controlActiveState,.active).accessibilityHidden(true)
    }
    @ViewBuilder private func surfaceLayer<S: Shape>(value: MaterialSurfaceState.Value, shape: S, size: CGSize) -> some View {
        ZStack {
            if foreground {
                shape.fill(Color(nsColor:value.tint)).allowedDynamicRange(.standard)
                if !value.masksOutlineExternally, let border = value.border,value.borderWidth > 0 {
                    shape.stroke(Color(cgColor:border),lineWidth:value.borderWidth).allowedDynamicRange(.standard)
                }
            } else if value.glass, value.folderReference != nil {
                ShelfGlassMotionSurface.folder(
                    shape:shape,
                    shapeBounds:CGRect(origin:.zero,size:size),
                    containerSize:size,
                    dark:scheme == .dark,
                    opaque:opaque,
                    includeShadow:true
                )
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
                ZStack {
                    if opaque { scheme == .dark ? Color.black : Color.white }
                    else if scheme == .dark { Rectangle().fill(.ultraThinMaterial) }
                    else {
                        Rectangle().fill(.regularMaterial)
                        Color.white.opacity(NormalLightSurface.baseWhiteOpacity).allowedDynamicRange(.standard)
                    }
                }.frame(width:size.width+2*value.samplingOutset,height:size.height+2*value.samplingOutset)
                    .frame(width:size.width,height:size.height).clipShape(shape)
            }
        }
    }
}
/// A stable owned CA/content boundary. Public SwiftUI authors every material,
/// outline, tint and border; input/content never reparent when appearance changes.
@MainActor final class MaterialSurface: NSView {
    private let state = MaterialSurfaceState()
    private let content = SurfaceContentView()
    private let host: ShelfPassiveTileHost<MaterialSurfaceContent>
    private let ink: ShelfPassiveTileHost<MaterialSurfaceContent>
    private var radius:CGFloat = 0
    private(set) var folderCornerReference:CGFloat?
    var folderBorderColor:CGColor? { didSet { update() } }
    var folderBorderWidth:CGFloat = 0 { didSet { update() } }
    var backdropSamplingOutset:CGFloat = 0 { didSet { update() } }
    var renderingMode:SurfaceRenderingMode = .normal { didSet { update() } }
    var calibratedGlass = false { didSet { update() } }
    var masksOutlineExternally = false { didSet { update() } }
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
    func setFolderShape(cornerReferenceSize:CGFloat) { folderCornerReference = cornerReferenceSize; update() }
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
        let value = MaterialSurfaceState.Value(size:bounds.size,radius:radius,folderReference:folderCornerReference,
            glass:usesLiquidGlass,calibrated:calibratedGlass,tint:tint,border:folderBorderColor,borderWidth:folderBorderWidth,samplingOutset:backdropSamplingOutset,masksOutlineExternally:masksOutlineExternally)
        ink.isHidden = value.tint.alphaComponent == 0 && (value.masksOutlineExternally || value.border == nil || value.borderWidth <= 0)
        guard state.value != value else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { state.value = value }
    }
}
