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
        var motionPlate = false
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
            } else if value.motionPlate {
                if opaque {
                    shape.fill(Color(nsColor:.controlBackgroundColor))
                        .overlay(shape.stroke(Color.primary.opacity(0.18),lineWidth:0.5))
                } else {
                    ZStack {
                        shape.fill(Color.black)
                            .shadow(color:Color.black.opacity(scheme == .dark ? 0.30 : 0.18),radius:10,y:4)
                            .overlay {
                                ZStack {
                                    shape.fill(Color.black)
                                    shape.stroke(Color.black,lineWidth:0.8)
                                }.blendMode(.destinationOut)
                            }
                            .compositingGroup()
                        shape.fill(Color.white.opacity(scheme == .dark ? 0.12 : 0.43))
                            .overlay(shape.stroke(Color.white.opacity(scheme == .dark ? 0.14 : 0.28),lineWidth:0.5))
                    }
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
    var motionPlate = false { didSet { if oldValue != motionPlate { update() } } }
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
        for view in [host,ink] { view.sizingOptions = []; view.clipsToBounds = false; view.setAccessibilityHidden(true) }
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
    func setBackdropVisible(_ visible:Bool) { backdropVisible = visible; host.isHidden = !visible }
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
            glass:usesLiquidGlass,motionPlate:motionPlate,tint:tintColor,border:folderBorderColor,borderWidth:folderBorderWidth,samplingOutset:max(0,backdropSamplingOutset))
        guard state.value != value else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { state.value = value }
    }
}
