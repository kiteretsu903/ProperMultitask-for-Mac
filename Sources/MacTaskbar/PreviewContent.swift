import AppKit
import SwiftUI
import TaskbarCore

struct PreviewCardGeometry {
    let size: CGSize
    let image: CGRect
    let title: CGRect
    let actions: CGRect
    init(size: CGSize, imageHeight: CGFloat) {
        self.size = size
        let inset = CGFloat(PreviewLayout.cardInset)
        image = CGRect(x:inset,y:inset,width:size.width-2*inset,height:imageHeight)
        title = CGRect(x:inset,y:image.maxY+inset,width:image.width,height:32)
        actions = CGRect(x:image.minX+12,y:image.maxY-40,width:92,height:28)
    }
    func action(_ kind: PreviewAction) -> CGRect {
        CGRect(x:actions.minX+6+CGFloat(kind.index)*20,y:actions.minY+2,width:20,height:24)
    }
}

@MainActor final class PreviewCard: ObservableObject {
    let identity: WindowIdentity
    let geometry: PreviewCardGeometry
    var frame: CGRect
    @Published var thumbnail: NSImage?
    @Published var placeholder: String
    @Published private(set) var windowState: TrackedWindow
    @Published private(set) var style: TaskbarStyle
    @Published private(set) var actionsPresented = false
    @Published var newWindowAvailable = false
    @Published var newWindowHint = "Checking whether this app offers New Window…"
    @Published private(set) var active = true
    private var pointerHovered = false
    private var focusedActions: Set<PreviewAction> = []
    weak var selectionInput: PreviewSelectionInput?
    weak var container: PreviewChrome?
    var choose: (() -> Void)?
    var perform: ((PreviewAction) -> Void)?
    var pressBegan: (() -> Void)?
    var pressCancelled: (() -> Void)?
    var hoverChanged: ((Bool) -> Void)?
    var displayName: String { windowState.title.isEmpty ? windowState.appName : windowState.title }
    var stateLabel: String? { windowState.minimized ? "Minimized" : windowState.appHidden ? "Hidden" : nil }
    var selectionLabel: String { stateLabel.map { "Activate \(displayName), \($0.lowercased())" } ?? "Activate \(displayName)" }
    var imageScreenRect: CGRect? {
        guard let view = selectionInput, let window = view.window, window.isVisible else { return nil }
        return window.convertToScreen(view.convert(view.bounds,to:nil))
    }
    var pointerInside: Bool {
        guard let frame = screenFrame, let viewport = container?.viewportScreenRect else { return false }
        return frame.intersection(viewport).contains(NSEvent.mouseLocation)
    }
    private var screenFrame: CGRect? {
        guard let image = imageScreenRect else { return nil }
        return CGRect(x:image.minX-geometry.image.minX,y:image.minY-geometry.image.minY,width:geometry.size.width,height:geometry.size.height)
    }
    var intersectsViewport: Bool {
        guard let frame = screenFrame, let viewport = container?.viewportScreenRect else { return false }
        return frame.intersects(viewport)
    }
    func selectionContains(_ point: CGPoint) -> Bool {
        guard let view = selectionInput, let window = view.window, window.isVisible,
              let viewport = container?.viewportScreenRect, viewport.contains(point) else { return false }
        let local = view.convert(window.convertPoint(fromScreen:point),from:nil)
        return view.containsSelection(local)
    }
    func actionScreenRect(_ kind: PreviewAction) -> CGRect? {
        guard let image = imageScreenRect else { return nil }
        return geometry.action(kind).offsetBy(dx:image.minX-geometry.image.minX,dy:image.minY-geometry.image.minY)
    }
    func excludesSelection(_ imageLocal: CGPoint) -> Bool {
        actionsPresented && geometry.actions.contains(CGPoint(x:imageLocal.x+geometry.image.minX,y:imageLocal.y+geometry.image.minY))
    }
    func actionLabel(_ kind: PreviewAction) -> String {
        switch kind {
        case .quitApp: return "Quit \(windowState.appName)"
        case .closeWindow: return "Close \(displayName)"
        case .minimizeWindow: return "Minimize \(displayName)"
        case .newWindow: return "New window in \(windowState.appName)"
        }
    }
    func setActionsPresented(_ value: Bool) { pointerHovered = value; updateActionsPresented() }
    func setActionFocus(_ kind: PreviewAction, focused: Bool) {
        if focused { focusedActions.insert(kind) } else { focusedActions.remove(kind) }
        updateActionsPresented()
    }
    private func updateActionsPresented() {
        let value = active && (pointerHovered || !focusedActions.isEmpty)
        if actionsPresented != value { actionsPresented = value }
    }
    func activate() { if active, container?.window?.isVisible == true { choose?() } }
    func performAction(_ kind: PreviewAction) {
        guard active, container?.window?.isVisible == true, kind != .newWindow || newWindowAvailable else { return }
        perform?(kind)
    }
    func retire() { active = false; pointerHovered = false; focusedActions.removeAll(); actionsPresented = false; selectionInput?.cancelPress() }
    func scrollToVisible() { container?.scrollTo(identity) }
    func updateWindowState(_ window: TrackedWindow) { windowState = window }
    func applyStyle(_ value: TaskbarStyle) { if style != value { style = value } }
    init(window: TrackedWindow, status: String, style: TaskbarStyle, size: CGSize, imageHeight: CGFloat) {
        identity = window.identity; windowState = window; placeholder = status; self.style = style
        geometry = PreviewCardGeometry(size:size,imageHeight:imageHeight); frame = CGRect(origin:.zero,size:size)
    }
}

/// This adapter owns a complete, nonblocking press so the full-size selection
/// deadline and cancellation can run while the pointer is held. It paints no UI.
@MainActor final class PreviewSelectionInput: NSView {
    weak var card: PreviewCard?
    private(set) var pressing = false
    override init(frame: NSRect) { super.init(frame:frame); setAccessibilityElement(false) }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point,from:superview)
        return containsSelection(local) ? self : nil
    }
    func containsSelection(_ point: CGPoint) -> Bool {
        // A SwiftUI-hosted view can report the ancestor viewport as visibleRect,
        // including coordinates beyond its own image bounds.
        bounds.contains(point) && visibleRect.contains(point) && card?.active == true && card?.excludesSelection(point) == false
    }
    override func mouseDown(with event: NSEvent) {
        guard window?.isVisible == true, !isHidden, card?.active == true else { return }
        pressing = true; card?.pressBegan?()
    }
    override func mouseDragged(with event: NSEvent) {
        guard pressing else { return }
        let local = convert(event.locationInWindow,from:nil)
        if !containsSelection(local) { card?.pressCancelled?() }
    }
    override func mouseUp(with event: NSEvent) {
        guard pressing else { return }
        pressing = false
        let local = convert(event.locationInWindow,from:nil)
        if !isHidden, containsSelection(local) { card?.activate() }
        else { card?.pressCancelled?() }
    }
    func cancelPress() { if pressing { pressing = false; card?.pressCancelled?() } }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { cancelPress() } }
}

@MainActor private struct PreviewSelectionBridge: NSViewRepresentable {
    let card: PreviewCard
    func makeNSView(context: Context) -> PreviewSelectionInput {
        let view = PreviewSelectionInput(); view.card = card; card.selectionInput = view; return view
    }
    func updateNSView(_ view: PreviewSelectionInput, context: Context) { view.card = card; card.selectionInput = view }
    static func dismantleNSView(_ view: PreviewSelectionInput, coordinator: ()) {
        view.cancelPress()
        if view.card?.selectionInput === view { view.card?.selectionInput = nil }
    }
}

@MainActor private struct PreviewPlate: View {
    let style: TaskbarStyle
    let radius: CGFloat
    var interactive = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var body: some View {
        let shape = RoundedRectangle(cornerRadius:radius,style:.continuous)
        Group {
            if style.usesLiquidGlass, #available(macOS 26,*) {
                Color.clear.glassEffect(interactive ? .regular.interactive() : .regular,in:shape)
            } else if reduceTransparency { shape.fill(style.dark ? Color.black : .white) }
            else { shape.fill(.ultraThinMaterial) }
        }
        .overlay(shape.fill(Color(nsColor:style.tintColor)).allowedDynamicRange(.standard))
        .overlay {
            if !style.usesLiquidGlass { shape.strokeBorder(Color.primary.opacity(style.dark ? 0.10 : 0.14),lineWidth:0.5) }
        }.environment(\.controlActiveState,.active)
    }
}

private struct PreviewActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.brightness(configuration.isPressed ? -0.08 : 0) }
}

@MainActor private struct PreviewActionControl: View {
    @ObservedObject var card: PreviewCard
    let kind: PreviewAction
    @State private var hovered = false
    @FocusState private var keyboardFocused: Bool
    @AccessibilityFocusState private var accessibilityFocused: Bool
    var body: some View {
        let enabled = kind != .newWindow || card.newWindowAvailable
        Button { card.performAction(kind) } label: {
            Image(systemName:kind.symbol).font(.system(size:9,weight:.semibold))
                .foregroundStyle(Color(white:0.10).opacity(enabled ? 0.85 : 0.55))
                .frame(width:9,height:9).offset(x:kind.symbolOffset.x,y:kind.symbolOffset.y)
                .frame(width:14,height:14)
                .background(Color(nsColor:kind.color).opacity(enabled ? 1 : 0.4),in:Circle())
                .overlay(Circle().strokeBorder(Color.black.opacity(enabled ? 0.12 : 0.05),lineWidth:0.5))
                .brightness(hovered && enabled ? 0.06 : 0)
                .frame(width:20,height:24).contentShape(Rectangle())
                .allowedDynamicRange(.standard)
        }.buttonStyle(PreviewActionStyle()).disabled(!enabled).onHover { hovered = $0 }
            .focused($keyboardFocused).accessibilityFocused($accessibilityFocused)
            .onChange(of:keyboardFocused || accessibilityFocused) { _,focused in card.setActionFocus(kind,focused:focused) }
            .help(kind == .newWindow ? card.newWindowHint : card.actionLabel(kind))
            .accessibilityLabel(card.actionLabel(kind))
            .accessibilityIdentifier("preview-\(card.identity.token)-\(kind.index)")
    }
}

@MainActor struct PreviewThumbnail: View {
    @ObservedObject var card: PreviewCard
    var body: some View {
        let geometry = card.geometry
        ZStack(alignment:.bottomLeading) {
            RoundedRectangle(cornerRadius:12,style:.continuous).fill(Color.black.opacity(0.06))
            if let image = card.thumbnail {
                Image(nsImage:image).resizable().aspectRatio(contentMode:.fit)
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.center)
            } else {
                Text(card.placeholder).font(.system(size:11)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).lineLimit(3).padding(.horizontal,10)
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            if let state = card.stateLabel {
                (card.style.dark ? Color.black.opacity(0.20) : Color.white.opacity(0.24))
                Text(state).font(.system(size:11,weight:.semibold))
                    .foregroundStyle(card.style.dark ? Color.white : .black)
                    .padding(.horizontal,9).padding(.vertical,4)
                    .background((card.style.dark ? Color.black.opacity(0.60) : Color.white.opacity(0.82)),in:RoundedRectangle(cornerRadius:10,style:.continuous))
                    .padding(12)
            }
        }.frame(width:geometry.image.width,height:geometry.image.height)
            .clipShape(RoundedRectangle(cornerRadius:12,style:.continuous))
            .allowedDynamicRange(.standard)
    }
}

@MainActor private struct PreviewCardContent: View {
    @ObservedObject var card: PreviewCard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private func position(_ rect: CGRect) -> CGPoint { CGPoint(x:rect.midX,y:card.geometry.size.height-rect.midY) }
    var body: some View {
        let geometry = card.geometry
        ZStack(alignment:.topLeading) {
            Button { card.activate() } label: {
                PreviewThumbnail(card:card)
            }.buttonStyle(.plain)
                .overlay(PreviewSelectionBridge(card:card).accessibilityHidden(true))
                .accessibilityElement(children:.ignore).accessibilityLabel(card.selectionLabel)
                .accessibilityIdentifier("preview-select-\(card.identity.token)")
                .accessibilityAction { card.activate() }
                .position(position(geometry.image))
            Text(card.displayName).font(.system(size:12,weight:.medium))
                .lineLimit(1).truncationMode(.middle).padding(.horizontal,12)
                .frame(width:geometry.title.width,height:geometry.title.height)
                .allowedDynamicRange(.standard)
                .background(PreviewPlate(style:card.style,radius:16)).help(card.displayName)
                .position(position(geometry.title))
            HStack(spacing:0) {
                ForEach(PreviewAction.allCases,id:\.self) { PreviewActionControl(card:card,kind:$0) }
            }.padding(.horizontal,6).frame(width:geometry.actions.width,height:geometry.actions.height)
                .background(PreviewPlate(style:card.style,radius:14,interactive:true))
                .opacity(card.actionsPresented ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration:0.13),value:card.actionsPresented)
                .allowsHitTesting(card.actionsPresented)
                .position(position(geometry.actions))
        }.frame(width:geometry.size.width,height:geometry.size.height)
            .disabled(!card.active).allowsHitTesting(card.active).accessibilityHidden(!card.active)
            .onHover { inside in
                guard card.active else { return }
                card.setActionsPresented(inside); card.hoverChanged?(inside)
            }
    }
}

@MainActor private final class PreviewSceneState: ObservableObject {
    struct ScrollRequest: Equatable { let id: WindowIdentity; let revision = UUID() }
    let cards: [PreviewCard]
    let rows: [[PreviewCard]]
    let documentSize: CGSize
    @Published var style: TaskbarStyle
    @Published var scrollRequest: ScrollRequest?
    init(cards:[PreviewCard],documentSize:CGSize,style:TaskbarStyle) {
        self.cards = cards; self.documentSize = documentSize; self.style = style
        rows = Dictionary(grouping:cards,by:{ $0.frame.minY }).sorted { $0.key > $1.key }.map { $0.value.sorted { $0.frame.minX < $1.frame.minX } }
    }
}

@MainActor private struct PreviewScene: View {
    @ObservedObject var state: PreviewSceneState
    var body: some View {
        let inset = PreviewChrome.shadowInset
        ZStack {
            PreviewPlate(style:state.style,radius:CGFloat(PreviewLayout.plateCornerRadius))
                .shadow(color:.black.opacity(state.style.dark ? 0.22 : 0.16),radius:12,y:3)
                .padding(inset)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment:.leading,spacing:0) {
                        ForEach(Array(state.rows.enumerated()),id:\.offset) { rowIndex,row in
                            HStack(alignment:.top,spacing:0) {
                                ForEach(Array(row.enumerated()),id:\.element.identity) { index,card in
                                    PreviewCardContent(card:card).id(card.identity)
                                        .padding(.leading,card.frame.minX-(index == 0 ? 0 : row[index-1].frame.maxX))
                                }
                            }.padding(.top,rowIndex == 0 ? state.documentSize.height-row[0].frame.maxY : state.rows[rowIndex-1][0].frame.minY-row[0].frame.maxY)
                        }
                    }.frame(width:state.documentSize.width,height:state.documentSize.height,alignment:.topLeading)
                }.scrollIndicators(.automatic)
                    .onChange(of:state.scrollRequest) { _,request in
                        if let request { proxy.scrollTo(request.id,anchor:.top) }
                    }
            }.padding(inset+CGFloat(PreviewLayout.chromeInset))
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}

/// Window/CA boundary only; SwiftUI owns the material, scroll view and all cards.
@MainActor final class PreviewChrome: NSView {
    static let shadowInset: CGFloat = 32
    private let state: PreviewSceneState
    private let host: NSHostingView<PreviewScene>
    var viewportScreenRect: CGRect? {
        guard let window, window.isVisible else { return nil }
        return window.convertToScreen(convert(bounds.insetBy(dx:Self.shadowInset+CGFloat(PreviewLayout.chromeInset),dy:Self.shadowInset+CGFloat(PreviewLayout.chromeInset)),to:nil))
    }
    init(frame:CGRect,style:TaskbarStyle,cards:[PreviewCard],documentSize:CGSize) {
        state = PreviewSceneState(cards:cards,documentSize:documentSize,style:style)
        host = NSHostingView(rootView:PreviewScene(state:state)); host.sizingOptions = []
        super.init(frame:frame); setAccessibilityElement(false); clipsToBounds = false
        host.clipsToBounds = false; host.frame = bounds; host.autoresizingMask = [.width,.height]; addSubview(host)
        cards.forEach { $0.container = self }
    }
    required init?(coder: NSCoder) { fatalError() }
    func applyStyle(_ style:TaskbarStyle) { if state.style != style { state.style = style }; state.cards.forEach { $0.applyStyle(style) } }
    func scrollTo(_ id:WindowIdentity) { state.scrollRequest = .init(id:id) }
}

@MainActor struct FullSizePreviewContent: View {
    let image: NSImage
    let label: String
    var body: some View {
        Image(nsImage:image).resizable().aspectRatio(contentMode:.fit)
            .frame(maxWidth:.infinity,maxHeight:.infinity).allowedDynamicRange(.standard)
            .accessibilityLabel(label)
    }
}
@MainActor final class FullSizePreviewSurface: NSHostingView<FullSizePreviewContent> {
    var image: NSImage { rootView.image }
    required init(rootView:FullSizePreviewContent) { super.init(rootView:rootView); sizingOptions = [] }
    convenience init(image:NSImage,label:String,frame:CGRect) { self.init(rootView:.init(image:image,label:label)); self.frame = frame }
    required init?(coder:NSCoder) { fatalError() }
}
