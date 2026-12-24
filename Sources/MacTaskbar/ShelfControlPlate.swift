import AppKit
import SwiftUI

enum ShelfControlStyle {
    // The SDR foreground captured during Glass departure keeps the Glass capsule outlines.
    case normal, glass, calibratedGlass, glassSnapshot
    var usesGlass: Bool { self == .glass || self == .calibratedGlass }

    func hitShape(normalRadius: CGFloat) -> AnyShape {
        self == .normal
            ? AnyShape(RoundedRectangle(cornerRadius:normalRadius,style:.continuous))
            : AnyShape(Capsule())
    }
}

enum ShelfControlPlateRole { case track, selection, button }
private struct ShelfControlOutline: Shape {
    let path: Path
    func path(in rect:CGRect) -> Path { path }
}
@MainActor private final class ShelfControlPlateState: ObservableObject {
    struct Presentation: Equatable {
        var outline = Path()
        var style = ShelfControlStyle.normal
        var size = CGSize.zero
    }
    @Published var presentation = Presentation()
}
@MainActor private struct ShelfControlPlateContent: View {
    @ObservedObject var state: ShelfControlPlateState
    let role: ShelfControlPlateRole
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let value = state.presentation
        let dark = colorScheme == .dark
        let shape = ShelfControlOutline(path:value.outline)
        ZStack {
            if value.style == .calibratedGlass {
                let shapeBounds = value.outline.boundingRect
                if role == .selection {
                    ShelfGlassMotionSurface(
                        shape:shape,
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
                        shape:shape,
                        shapeBounds:shapeBounds,
                        containerSize:value.size,
                        dark:dark,
                        opaque:opaque
                    )
                }
            } else if #available(macOS 26.0,*), value.style == .glass {
                Color.clear.glassEffect(.regular,in:shape)
            } else {
                let normal = value.style == .normal
                let ink = dark ? Color.white : Color.black
                switch role {
                case .track:
                    shape.fill(opaque ? Color(nsColor:.windowBackgroundColor) : Color.black.opacity(dark ? 0.20 : 0.055))
                case .button:
                    if normal {
                        shape.fill(opaque ? Color(nsColor:.textBackgroundColor) : Color.black.opacity(dark ? 0.20 : 0.055))
                    } else {
                        shape.fill(Color.white.opacity(dark ? 0.12 : 0.8))
                            .overlay(shape.stroke(Color.primary.opacity(0.10),lineWidth:0.5))
                    }
                case .selection:
                    shape.fill(Color.white.opacity(dark ? 0.17 : 0.9))
                        .shadow(color:normal && !dark ? .black.opacity(0.13) : .clear,radius:1,y:0.5)
                }
                if normal && (opaque || contrast == .increased) {
                    shape.stroke(contrast == .increased ? Color.primary.opacity(0.6) : Color(nsColor:.separatorColor),lineWidth:1)
                } else if normal && role != .selection {
                    shape.stroke(ink.opacity(0.14),lineWidth:0.5)
                }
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
            if value.style.usesGlass, !value.outline.boundingRect.isEmpty {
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

/// The same optical host stays alive at rest and across Scale/Genie transitions.
/// Its public layer alone owns selection motion.
@MainActor final class ShelfControlPlate: NSView {
    static let shadowInset: CGFloat = 24
    private let state = ShelfControlPlateState()
    private let shadowHost: NSHostingView<ShelfControlPlateShadowContent>?
    private let host: NSHostingView<ShelfControlPlateContent>
    private(set) var faceFrame = CGRect.zero
    override var isFlipped: Bool { true }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    init(role:ShelfControlPlateRole) {
        if role == .button {
            let shadow = NSHostingView(rootView:ShelfControlPlateShadowContent(state:state))
            shadow.sizingOptions = []; shadow.wantsLayer = true; shadow.clipsToBounds = false
            shadow.isHidden = true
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
    func present(_ path:CGPath, style:ShelfControlStyle) {
        faceFrame = path.boundingBoxOfPath
        let outer = faceFrame.insetBy(dx:-Self.shadowInset,dy:-Self.shadowInset)
        if frame != outer { frame = outer }
        if let shadowHost, shadowHost.frame != bounds { shadowHost.frame = bounds }
        if host.frame != bounds { host.frame = bounds }
        shadowHost?.isHidden = !style.usesGlass
        var offset = CGAffineTransform(translationX:-frame.minX,y:-frame.minY)
        let outline = path.copy(using:&offset)!
        let value = ShelfControlPlateState.Presentation(outline:Path(outline),style:style,size:bounds.size)
        if state.presentation != value {
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) { state.presentation = value }
        }
    }
}
