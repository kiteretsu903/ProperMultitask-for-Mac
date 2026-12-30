import AppKit
import QuartzCore
import SwiftUI
import TaskbarCore

struct PreviewPermissionHint {
    let openSettings: () -> Void
    let dismiss: () -> Void
}

final class PreviewWindowList {
    let width: CGFloat
    var hint: PreviewPermissionHint?
    var footerHeight: CGFloat { hint == nil ? 0 : 126 }
    init(width: CGFloat, hint: PreviewPermissionHint?) {
        self.width = width
        self.hint = hint
    }
}

struct PreviewCardGeometry: Equatable {
    static let capsuleHeight: CGFloat = 28
    static let innerShape = SwitcherShape(contour:SwitcherLayout.previewContour)
    static let plateShape = SwitcherShape(contour:SwitcherLayout.selectionContour)
    static let capsuleInset: CGFloat = 12
    static let dotSize: CGFloat = 14
    static let dotPitch: CGFloat = 21

    let size: CGSize
    let image: CGRect
    let title: CGRect

    var rowClose: CGRect { CGRect(x:size.width-34,y:4,width:28,height:28) }

    init(size: CGSize, imageHeight: CGFloat?) {
        self.size = size
        guard let imageHeight else {
            image = CGRect(origin:.zero,size:size)
            title = .zero
            return
        }
        let inset = CGFloat(PreviewLayout.cardInset)
        image = CGRect(x:inset,y:inset,width:size.width-2*inset,height:imageHeight)
        let padding = PreviewLayout.titlePadding
        title = CGRect(x:padding,y:image.maxY+padding,width:size.width-2*padding,height:PreviewLayout.titleIconSize)
    }

    func leftActions(showsNewWindow: Bool) -> CGRect {
        let width: CGFloat = showsNewWindow ? 70 : 49
        return CGRect(x:image.minX+Self.capsuleInset,y:image.maxY-Self.capsuleInset-Self.capsuleHeight,width:width,height:Self.capsuleHeight)
    }
}

@MainActor final class PreviewCard: ObservableObject {
    let identity: WindowIdentity
    @Published private(set) var geometry: PreviewCardGeometry
    let list: PreviewWindowList?
    let icon: NSImage?
    var frame: CGRect
    @Published var thumbnail: NSImage?
    @Published var placeholder: String
    @Published private(set) var windowState: TrackedWindow
    @Published private(set) var style: TaskbarStyle
    @Published private(set) var actionsPresented = false
    @Published private(set) var quitHovered = false
    @Published private(set) var showsTrafficLightSymbols = false
    @Published var newWindowAvailable = false {
        didSet {
            guard newWindowAvailable != oldValue, active, pointerHovered else { return }
            updatePointerHover(at: NSEvent.mouseLocation)
        }
    }
    @Published private(set) var active = true
    private(set) var trafficLightCapsuleHovered = false
    private(set) var actionPressSuppressed = false
    private var pointerHovered = false
    private var focusedActions: Set<PreviewAction> = []
    weak var selectionInput: PreviewSelectionInput?
    weak var container: PreviewChrome?
    var choose: (() -> Void)?
    var middleClick: (() -> Void)?
    var contextMenu: (() -> AppMenu)?
    var perform: ((PreviewAction) -> Void)?
    var pressBegan: (() -> Void)?
    var pressCancelled: (() -> Void)?
    var hoverChanged: ((Bool) -> Void)?
    var displayName: String { windowState.title.isEmpty ? windowState.appName : windowState.title }
    var stateLabel: String? { windowState.minimized ? L10n.tr("Minimized") : windowState.appHidden ? L10n.tr("Hidden") : nil }
    var selectionLabel: String {
        if windowState.minimized { return L10n.fmt("Activate %@, minimized", displayName) }
        if windowState.appHidden { return L10n.fmt("Activate %@, hidden", displayName) }
        return L10n.fmt("Activate %@", displayName)
    }
    var imageScreenRect: CGRect? {
        guard let view = selectionInput, let window = view.window, window.isVisible else { return nil }
        return window.convertToScreen(view.convert(view.bounds,to:nil))
    }
    var leftActionsScreenRect: CGRect? {
        list == nil ? screenRect(for: geometry.leftActions(showsNewWindow: newWindowAvailable)) : nil
    }
    var quitTitle: String {
        RunningAppsGrouping.isFinderBundleID(windowState.bundleID) ? L10n.tr("Close All") : actionLabel(.quitApp)
    }
    var quitAction: CGRect {
        let title = geometry.title
        let labelWidth = (quitTitle as NSString).size(withAttributes:[.font:QuitButtonStyle.font]).width
        let width = min(ceil(labelWidth)+18, floor(title.width*0.6))
        return CGRect(x:title.maxX-width,y:title.midY-11,width:width,height:22)
    }
    var quitActionScreenRect: CGRect? {
        screenRect(for: quitAction)
    }
    private func screenRect(for cardRect: CGRect) -> CGRect? {
        guard let image = imageScreenRect else { return nil }
        return cardRect.offsetBy(dx: image.minX - geometry.image.minX, dy: image.minY - geometry.image.minY)
    }
    func actionButtonContains(screenPoint: CGPoint) -> Bool {
        guard active, actionsPresented else { return false }
        if list != nil { return screenRect(for:geometry.rowClose)?.contains(screenPoint) == true }
        return (leftActionsScreenRect?.contains(screenPoint) ?? false) || (quitActionScreenRect?.contains(screenPoint) ?? false)
    }
    func updatePointerHover(at point: CGPoint?) {
        guard let point, active, container?.viewportScreenRect?.contains(point) == true,
              let frame = screenFrame, frame.contains(point) else {
            if setCardHovered(false) { hoverChanged?(false) }
            return
        }
        if setCardHovered(true) { hoverChanged?(true) }
        var lights = false, quit = false
        if list == nil {
            let local = CGPoint(x:point.x-frame.minX,y:point.y-frame.minY)
            if local.y > geometry.image.maxY {
                let rect = quitAction
                quit = rect.contains(local) && PreviewCardGeometry.innerShape.path(in:rect).cgPath.contains(local)
            } else {
                let rect = geometry.leftActions(showsNewWindow:newWindowAvailable)
                lights = rect.contains(local) && PreviewCardGeometry.innerShape.path(in:rect).cgPath.contains(local)
            }
        }
        if quitHovered != quit { quitHovered = quit }
        if trafficLightCapsuleHovered != lights {
            trafficLightCapsuleHovered = lights
            updateTrafficLightSymbols()
        }
    }
    var isVisibleInViewport: Bool {
        guard active, let frame = screenFrame, let viewport = container?.viewportScreenRect else { return false }
        return frame.intersects(viewport)
    }
    func pointerInsideFullSizeZone(at point: CGPoint = NSEvent.mouseLocation) -> Bool {
        guard active, !actionPressSuppressed, let frame = screenFrame, let viewport = container?.viewportScreenRect else { return false }
        return frame.intersection(viewport).contains(point)
    }
    var pointerInside: Bool { pointerInsideFullSizeZone() }
    private var screenFrame: CGRect? {
        guard let image = imageScreenRect else { return nil }
        return CGRect(x:image.minX-geometry.image.minX,y:image.minY-geometry.image.minY,width:geometry.size.width,height:geometry.size.height)
    }
    func selectionContains(_ point: CGPoint) -> Bool {
        guard let view = selectionInput, let window = view.window, window.isVisible,
              let viewport = container?.viewportScreenRect, viewport.contains(point) else { return false }
        let local = view.convert(window.convertPoint(fromScreen:point),from:nil)
        return view.containsSelection(local)
    }
    func excludesSelection(_ imageLocal: CGPoint) -> Bool {
        guard actionsPresented else { return false }
        if list != nil { return geometry.rowClose.contains(imageLocal) }
        let cardPoint = CGPoint(x:imageLocal.x+geometry.image.minX,y:imageLocal.y+geometry.image.minY)
        return geometry.leftActions(showsNewWindow: newWindowAvailable).contains(cardPoint)
    }
    func actionLabel(_ kind: PreviewAction) -> String {
        switch kind {
        case .quitApp:
            return RunningAppsGrouping.isFinderBundleID(windowState.bundleID)
                ? L10n.tr("Close All Finder Windows") : L10n.fmt("Quit %@", windowState.appName)
        case .closeWindow: return L10n.fmt("Close %@", displayName)
        case .minimizeWindow: return L10n.fmt("Minimize %@", displayName)
        case .newWindow: return L10n.fmt("New window in %@", windowState.appName)
        }
    }
    @discardableResult
    func setCardHovered(_ value: Bool) -> Bool {
        let next = active && value
        guard pointerHovered != next else { return false }
        pointerHovered = next
        if !next {
            if quitHovered { quitHovered = false }
            trafficLightCapsuleHovered = false
            if actionPressSuppressed { actionPressSuppressed = false }
        }
        updateActionsPresented()
        updateTrafficLightSymbols()
        return true
    }
    func setActionsPresented(_ value: Bool) { _ = setCardHovered(value) }
    func suppressFullSizeAfterActionPress() {
        guard active, !actionPressSuppressed else { return }
        actionPressSuppressed = true
    }
    func clearActionPressSuppression() {
        if actionPressSuppressed { actionPressSuppressed = false }
    }
    func setActionFocus(_ kind: PreviewAction, focused: Bool) {
        let changed = focused ? focusedActions.insert(kind).inserted : (focusedActions.remove(kind) != nil)
        guard changed else { return }
        updateActionsPresented()
        updateTrafficLightSymbols()
    }
    private func updateActionsPresented() {
        let value = active && (pointerHovered || !focusedActions.isEmpty)
        if actionsPresented != value { actionsPresented = value }
    }
    private func updateTrafficLightSymbols() {
        let value = active && (trafficLightCapsuleHovered || focusedActions.contains(where: { $0 != .quitApp }))
        if showsTrafficLightSymbols != value { showsTrafficLightSymbols = value }
    }
    func activate() { if active { choose?() } }
    func performAction(_ kind: PreviewAction) {
        guard active, kind != .newWindow || newWindowAvailable else { return }
        perform?(kind)
    }
    func retire() {
        if active { active = false }
        pointerHovered = false
        if quitHovered { quitHovered = false }
        trafficLightCapsuleHovered = false
        if actionPressSuppressed { actionPressSuppressed = false }
        focusedActions.removeAll()
        if showsTrafficLightSymbols { showsTrafficLightSymbols = false }
        if actionsPresented { actionsPresented = false }
        selectionInput?.cancelPress()
    }
    func updateWindowState(_ window: TrackedWindow) {
        guard windowState != window else { return }
        windowState = window
    }
    func updateGeometry(frame newFrame: CGRect, imageHeight: CGFloat?) {
        frame = newFrame
        let updated = PreviewCardGeometry(size: newFrame.size, imageHeight: imageHeight)
        if geometry != updated { geometry = updated }
    }
    func applyStyle(_ value: TaskbarStyle) { if style != value { style = value } }
    init(window: TrackedWindow, status: String, style: TaskbarStyle, size: CGSize, imageHeight: CGFloat?,
         list: PreviewWindowList?, icon: NSImage?) {
        self.list = list
        self.icon = icon
        identity = window.identity; windowState = window; placeholder = status; self.style = style
        geometry = PreviewCardGeometry(size:size,imageHeight:imageHeight); frame = CGRect(origin:.zero,size:size)
    }
}

/// This adapter owns a complete, nonblocking press so the full-size selection
/// deadline and cancellation can run while the pointer is held. It paints no UI.
@MainActor final class PreviewSelectionInput: NSView {
    weak var card: PreviewCard?
    private(set) var pressing = false
    private var middlePressing = false
    private let contextPresenter = AppContextMenuPresenter()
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
        guard card?.active == true else { return }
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
    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2, card?.active == true else { super.otherMouseDown(with: event); return }
        middlePressing = true
    }
    override func otherMouseUp(with event: NSEvent) {
        guard middlePressing, event.buttonNumber == 2 else { super.otherMouseUp(with: event); return }
        middlePressing = false
        let local = convert(event.locationInWindow,from:nil)
        if !isHidden, containsSelection(local) { card?.middleClick?() }
    }
    override func rightMouseDown(with event: NSEvent) {
        guard card?.active == true, let menu = card?.contextMenu?() else { super.rightMouseDown(with: event); return }
        contextPresenter.popUp(menu,with:event,for:self)
    }
    func cancelPress() { middlePressing = false; if pressing { pressing = false; card?.pressCancelled?() } }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { cancelPress() }
    }
}

@MainActor private struct PreviewSelectionBridge: NSViewRepresentable {
    let card: PreviewCard
    func makeNSView(context: Context) -> PreviewSelectionInput {
        let view = PreviewSelectionInput(); view.card = card; card.selectionInput = view; return view
    }
    func updateNSView(_ view: PreviewSelectionInput, context: Context) {
        guard view.card !== card else { return }
        view.cancelPress()
        if view.card?.selectionInput === view { view.card?.selectionInput = nil }
        view.card = card
        card.selectionInput = view
    }
    static func dismantleNSView(_ view: PreviewSelectionInput, coordinator: ()) {
        view.cancelPress()
        if view.card?.selectionInput === view { view.card?.selectionInput = nil }
    }
}

@MainActor struct PreviewPlate<S: InsettableShape>: View {
    let style: TaskbarStyle
    let shape: S
    var interactive = false
    var brightenedLightSurface = true
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var body: some View {
        Group {
            if style.usesLiquidGlass, #available(macOS 26,*) {
                Color.clear.glassEffect(interactive ? .regular.interactive() : .regular,in:shape)
            } else if interactive && opaque {
                shape.fill(Color(nsColor:.controlBackgroundColor))
            } else {
                NormalPanelFill(shape:shape,brightenLight:brightenedLightSurface)
            }
        }
        .overlay(shape.fill(Color(nsColor:style.tintColor)).allowedDynamicRange(.standard))
        .overlay {
            if !style.usesLiquidGlass {
                let increased = contrast == .increased
                shape.strokeBorder(increased ? Color.primary.opacity(0.55) : Color(nsColor:.separatorColor),lineWidth:increased ? 1 : 0.5)
            }
        }.environment(\.appearsActive,true)
    }
}

private struct PreviewActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.brightness(configuration.isPressed ? -0.10 : 0) }
}

private extension PreviewAction {
    static let trafficLightActions: [PreviewAction] = [.closeWindow, .minimizeWindow, .newWindow]

    var dotFillTop: Color {
        switch self {
        case .closeWindow: return Color(red: 253/255, green: 112/255, blue: 100/255)
        case .minimizeWindow: return Color(red: 252/255, green: 186/255, blue: 51/255)
        case .newWindow: return Color(red: 46/255, green: 140/255, blue: 1.0)
        case .quitApp: return .clear
        }
    }
    var dotFillBottom: Color {
        switch self {
        case .closeWindow: return Color(red: 247/255, green: 142/255, blue: 136/255)
        case .minimizeWindow: return Color(red: 255/255, green: 212/255, blue: 74/255)
        case .newWindow: return Color(red: 108/255, green: 178/255, blue: 1.0)
        case .quitApp: return .clear
        }
    }
    var dotRimTop: Color {
        switch self {
        case .closeWindow: return Color(red: 233/255, green: 87/255, blue: 78/255)
        case .minimizeWindow: return Color(red: 223/255, green: 163/255, blue: 31/255)
        case .newWindow: return Color(red: 30/255, green: 114/255, blue: 230/255)
        case .quitApp: return .clear
        }
    }
    var dotRimBottom: Color {
        switch self {
        case .closeWindow: return Color(red: 234/255, green: 114/255, blue: 105/255)
        case .minimizeWindow: return Color(red: 223/255, green: 163/255, blue: 31/255)
        case .newWindow: return Color(red: 30/255, green: 114/255, blue: 230/255)
        case .quitApp: return .clear
        }
    }
    var dotGlyphColor: Color {
        switch self {
        case .closeWindow: return Color(red: 175/255, green: 0, blue: 0)
        case .minimizeWindow: return Color(red: 207/255, green: 65/255, blue: 0)
        case .newWindow: return Color(red: 0, green: 66/255, blue: 184/255)
        case .quitApp: return .clear
        }
    }
}

private struct TrafficLightGlyph: View {
    let kind: PreviewAction
    var body: some View {
        Group {
            switch kind {
            case .closeWindow:
                ZStack {
                    Capsule().frame(width:9.1,height:1.85).rotationEffect(.degrees(45))
                    Capsule().frame(width:9.1,height:1.85).rotationEffect(.degrees(-45))
                }
            case .minimizeWindow:
                Capsule().frame(width:7.0,height:1.9)
            case .newWindow:
                ZStack {
                    Capsule().frame(width:7.5,height:1.85)
                    Capsule().frame(width:1.85,height:7.5)
                }
            case .quitApp:
                EmptyView()
            }
        }
        .foregroundStyle(kind.dotGlyphColor)
    }
}

@MainActor private struct TrafficLightActionControl: View {
    @ObservedObject var card: PreviewCard
    let kind: PreviewAction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var keyboardFocused: Bool
    @AccessibilityFocusState private var accessibilityFocused: Bool

    var body: some View {
        Button { card.performAction(kind) } label: {
            ZStack {
                Circle().fill(
                    LinearGradient(
                        colors: [kind.dotFillTop,kind.dotFillBottom],
                        startPoint: .top,endPoint: .bottom
                    )
                )
                Circle().strokeBorder(
                    LinearGradient(
                        colors: [kind.dotRimTop,kind.dotRimBottom],
                        startPoint: .top,endPoint: .bottom
                    ),
                    lineWidth: 0.5
                )
                TrafficLightGlyph(kind: kind)
                    .opacity(card.showsTrafficLightSymbols ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration:0.10),value:card.showsTrafficLightSymbols)
            }
            .frame(width:PreviewCardGeometry.dotSize,height:PreviewCardGeometry.dotSize)
            .frame(width:PreviewCardGeometry.dotPitch,height:PreviewCardGeometry.capsuleHeight)
            .contentShape(Rectangle())
            .allowedDynamicRange(.standard)
        }
        .buttonStyle(PreviewActionStyle())
        .focused($keyboardFocused).accessibilityFocused($accessibilityFocused)
        .onChange(of:keyboardFocused || accessibilityFocused) { _,focused in card.setActionFocus(kind,focused:focused) }
        .help(card.actionLabel(kind))
        .accessibilityLabel(card.actionLabel(kind))
        .accessibilityIdentifier("preview-\(card.identity.token)-\(kind.index)")
    }
}

struct QuitButtonStyle: ButtonStyle {
    static let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    let glass: Bool
    let hovered: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let red = Color(red: 166/255, green: 55/255, blue: 58/255)
        let label = configuration.label.foregroundStyle(hovered ? Color.white : Color.primary)
        return Group {
            if glass, #available(macOS 26, *) {
                let tint = configuration.isPressed ? Color(red: 135/255, green: 36/255, blue: 40/255) : red
                label.glassEffect(.regular.tint(hovered ? tint : nil).interactive(), in: Capsule())
                    .environment(\.appearsActive, true)
            } else {
                label.background(hovered ? red : Color.primary.opacity(0.10), in: Capsule())
                    .brightness(configuration.isPressed ? -0.10 : 0)
            }
        }
        .overlay {
            if contrast == .increased { Capsule().strokeBorder(Color.primary.opacity(0.55), lineWidth: 1) }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: hovered)
        .allowedDynamicRange(.standard)
    }
}

@MainActor private struct QuitActionControl: View {
    let size: CGSize
    @ObservedObject var card: PreviewCard
    @FocusState private var keyboardFocused: Bool
    @AccessibilityFocusState private var accessibilityFocused: Bool

    var body: some View {
        Button { card.performAction(.quitApp) } label: {
            Text(card.quitTitle)
                .font(Font(QuitButtonStyle.font))
                .lineLimit(1).truncationMode(.middle)
                .padding(.horizontal,9)
                .frame(width:size.width,height:size.height)
                .contentShape(PreviewCardGeometry.innerShape)
        }
        .buttonStyle(QuitButtonStyle(glass: card.style.usesLiquidGlass, hovered: card.quitHovered))
        .focused($keyboardFocused).accessibilityFocused($accessibilityFocused)
        .onChange(of:keyboardFocused || accessibilityFocused) { _,focused in card.setActionFocus(.quitApp,focused:focused) }
        .help(card.actionLabel(.quitApp))
        .accessibilityLabel(card.actionLabel(.quitApp))
        .accessibilityIdentifier("preview-\(card.identity.token)-\(PreviewAction.quitApp.index)")
    }
}

@MainActor private final class PreviewThumbnailLayerView: NSView {
    private let imageLayer = CALayer()
    private var currentImage: NSImage?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.minificationFilter = .trilinear
        imageLayer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
        imageLayer.wantsExtendedDynamicRangeContent = false
        layer?.addSublayer(imageLayer)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        imageLayer.frame = bounds
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    func update(image: NSImage, reduceMotion: Bool) {
        guard currentImage !== image else { return }
        let shouldCrossfade = currentImage != nil && !reduceMotion && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        currentImage = image
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
        let backing: Any = image.cgImage(forProposedRect: nil, context: nil, hints: nil) ?? image
        if shouldCrossfade {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.12
            transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
            imageLayer.add(transition, forKey: "thumbnail-crossfade")
        } else {
            imageLayer.removeAnimation(forKey: "thumbnail-crossfade")
        }
        imageLayer.contents = backing
    }
}

@MainActor private struct PreviewThumbnailImageView: NSViewRepresentable {
    let image: NSImage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> PreviewThumbnailLayerView {
        let view = PreviewThumbnailLayerView(frame: .zero)
        view.update(image: image, reduceMotion: reduceMotion)
        return view
    }

    func updateNSView(_ view: PreviewThumbnailLayerView, context: Context) {
        view.update(image: image, reduceMotion: reduceMotion)
    }
}

@MainActor struct PreviewThumbnail: View {
    @ObservedObject var card: PreviewCard
    var body: some View {
        let geometry = card.geometry
        ZStack(alignment:.bottomLeading) {
            Color.black.opacity(0.06)
            if let image = card.thumbnail {
                PreviewThumbnailImageView(image:image)
                    .allowsHitTesting(false)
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
                    .background((card.style.dark ? Color.black.opacity(0.60) : Color.white.opacity(0.82)),in:PreviewCardGeometry.innerShape)
                    .padding(12)
            }
        }.frame(width:geometry.image.width,height:geometry.image.height)
            .clipShape(PreviewCardGeometry.innerShape)
            .allowedDynamicRange(.standard)
    }
}

@MainActor private struct PreviewListRow: View {
    let showsAppIcon: Bool
    @ObservedObject var card: PreviewCard
    var body: some View {
        Button { card.activate() } label: {
            HStack(spacing:8) {
                if showsAppIcon {
                    Image(nsImage:card.icon ?? TaskbarIconCache.fallbackApplicationIcon)
                        .resizable().frame(width:24,height:24)
                } else {
                    ZStack {
                        if card.windowState.minimized {
                            Image(systemName:"minus").foregroundStyle(.secondary)
                        } else if card.windowState.focused {
                            Circle().fill(Color.accentColor).frame(width:6,height:6)
                        }
                    }.font(.system(size:12,weight:.semibold)).frame(width:14)
                }
                Text(card.displayName).font(.system(size:13)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength:0)
            }
            .padding(.leading,10).padding(.trailing,38)
            .frame(width:card.frame.width,height:card.frame.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(PreviewSelectionBridge(card:card).accessibilityHidden(true))
        .accessibilityLabel(card.selectionLabel)
        .accessibilityIdentifier("preview-select-\(card.identity.token)")
        .help(card.displayName)
        .overlay(alignment:.trailing) {
            if card.actionsPresented {
                Button { card.performAction(.closeWindow) } label: {
                    Image(systemName:"xmark").font(.system(size:9,weight:.semibold))
                        .frame(width:17,height:17).background(.primary.opacity(0.14),in:Circle())
                        .frame(width:card.geometry.rowClose.width,height:card.geometry.rowClose.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(card.actionLabel(.closeWindow))
                .padding(.trailing,card.frame.width-card.geometry.rowClose.maxX)
            }
        }
        .background(.primary.opacity(card.actionsPresented ? 0.13 : 0),in:Capsule())
        .disabled(!card.active).allowsHitTesting(card.active).accessibilityHidden(!card.active)
        .onHover { card.setCardHovered($0) }
    }
}

@MainActor struct PreviewWindowTitle: View {
    let icon: NSImage
    let title: String
    let style: TaskbarStyle

    var body: some View {
        HStack(spacing:SwitcherLayout.labelGap) {
            Image(nsImage:icon).resizable().scaledToFit()
                .frame(width:SwitcherLayout.iconSize,height:SwitcherLayout.iconSize)
                .accessibilityHidden(true)
            Text(title).font(.system(size:13,weight:.medium))
                .lineLimit(1).truncationMode(.tail)
                .opacity(style.dark ? 0.87 : 0.8)
        }
        .allowedDynamicRange(.standard)
    }
}

@MainActor private struct PreviewCardContent: View {
    @ObservedObject var card: PreviewCard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private func position(_ rect: CGRect) -> CGPoint { CGPoint(x:rect.midX,y:card.geometry.size.height-rect.midY) }
    var body: some View {
        let geometry = card.geometry
        let quitRect = card.actionsPresented ? card.quitAction : nil
        let titleWidth = geometry.title.width - (quitRect.map { $0.width + SwitcherLayout.labelGap } ?? 0)
        let titleRect = CGRect(origin:geometry.title.origin,size:CGSize(width:titleWidth,height:geometry.title.height))
        let leftRect = geometry.leftActions(showsNewWindow:card.newWindowAvailable)
        let visibleTrafficLights: [PreviewAction] = card.newWindowAvailable ? PreviewAction.trafficLightActions : [.closeWindow,.minimizeWindow]
        ZStack(alignment:.topLeading) {
            Button { card.activate() } label: {
                PreviewThumbnail(card:card)
            }.buttonStyle(.plain)
                .overlay(PreviewSelectionBridge(card:card).accessibilityHidden(true))
                .accessibilityElement(children:.ignore).accessibilityLabel(card.selectionLabel)
                .accessibilityIdentifier("preview-select-\(card.identity.token)")
                .accessibilityAction { card.activate() }
                .position(position(geometry.image))
            PreviewWindowTitle(icon:card.icon ?? TaskbarIconCache.fallbackApplicationIcon,title:card.displayName,style:card.style)
                .frame(width:titleRect.width,height:titleRect.height,alignment:.leading)
                .contentShape(Rectangle()).help(card.displayName)
                .position(position(titleRect))
            if let quitRect {
                HStack(spacing:0) {
                    ForEach(visibleTrafficLights,id:\.self) { TrafficLightActionControl(card:card,kind:$0) }
                }.padding(.horizontal,3.5).frame(width:leftRect.width,height:leftRect.height)
                    .background(PreviewPlate(style:card.style,shape:PreviewCardGeometry.innerShape,interactive:true))
                    .contentShape(PreviewCardGeometry.innerShape)
                    .transition(reduceMotion ? .identity : .opacity)
                    .position(position(leftRect))
                QuitActionControl(size:quitRect.size,card:card)
                    .transition(reduceMotion ? .identity : .opacity)
                    .position(position(quitRect))
            }
        }.frame(width:geometry.size.width,height:geometry.size.height)
            .animation(reduceMotion ? nil : .easeOut(duration:0.13),value:card.actionsPresented)
            .animation(reduceMotion ? nil : .easeOut(duration:0.13),value:card.newWindowAvailable)
            .disabled(!card.active).allowsHitTesting(card.active).accessibilityHidden(!card.active)
            .onHover { _ in card.updatePointerHover(at:NSEvent.mouseLocation) }
    }
}

@MainActor private final class PreviewSceneState: ObservableObject {
    private(set) var cards: [PreviewCard]
    private(set) var rows: [[PreviewCard]]
    private(set) var documentSize: CGSize
    var style: TaskbarStyle
    init(cards:[PreviewCard],documentSize:CGSize,style:TaskbarStyle) {
        self.cards = cards; self.documentSize = documentSize; self.style = style
        rows = Self.groupedRows(cards)
    }
    func update(cards:[PreviewCard],documentSize:CGSize,style:TaskbarStyle) {
        objectWillChange.send()
        self.cards = cards; self.documentSize = documentSize; self.style = style
        rows = Self.groupedRows(cards)
    }
    func updateStyle(_ style: TaskbarStyle) {
        guard self.style != style else { return }
        objectWillChange.send()
        self.style = style
    }
    private static func groupedRows(_ cards:[PreviewCard]) -> [[PreviewCard]] {
        Dictionary(grouping:cards,by:{ $0.frame.minY }).sorted { $0.key > $1.key }.map { $0.value.sorted { $0.frame.minX < $1.frame.minX } }
    }
}

@MainActor private struct PreviewPlateScene: View {
    @ObservedObject var state: PreviewSceneState
    var body: some View {
        Group {
            if state.cards.first?.list == nil {
                PreviewPlate(style:state.style,shape:PreviewCardGeometry.plateShape)
            } else {
                PreviewPlate(style:state.style,shape:RoundedRectangle(cornerRadius:22))
            }
        }
            .shadow(color:.black.opacity(state.style.dark ? 0.22 : 0.16),radius:12,y:3)
            .padding(PreviewChrome.shadowInset)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}

@MainActor private struct PreviewPermissionFooterScene: View {
    @ObservedObject var state: PreviewSceneState
    var body: some View {
        if let list = state.cards.first?.list, let hint = list.hint {
            VStack(alignment:.leading,spacing:0) {
                HStack(spacing:8) {
                    Image(systemName:"rectangle.on.rectangle")
                        .font(.system(size:15,weight:.medium))
                        .foregroundStyle(state.style.dark ? Color.cyan : Color.blue)
                    Text(L10n.tr("Enable Window Previews")).font(.system(size:13,weight:.semibold))
                }.frame(height:19)
                Text(L10n.tr("Allow Screen Recording to see window thumbnails."))
                    .font(.system(size:12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal:false,vertical:true).padding(.top,5)
                HStack(spacing:12) {
                    Button(action:hint.openSettings) {
                        Text(L10n.tr("Open Settings")).padding(.horizontal,14).frame(height:26)
                            .foregroundStyle(.white).background(Color.blue.gradient,in:Capsule())
                    }
                    Button(L10n.tr("Don’t Show Again"),action:hint.dismiss)
                }.font(.system(size:12,weight:.medium)).buttonStyle(PreviewActionStyle()).padding(.top,12)
            }
            .padding(12)
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
            .background(.primary.opacity(state.style.dark ? 0.10 : 0.06),in:RoundedRectangle(cornerRadius:18))
            .overlay(RoundedRectangle(cornerRadius:18).strokeBorder(.primary.opacity(0.14),lineWidth:0.5))
            .padding(.top,5)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
        }
    }
}

@MainActor private struct PreviewCardsScene: View {
    @ObservedObject var state: PreviewSceneState
    var body: some View {
        let showsAppIcon = state.cards.first?.list != nil && state.cards.contains {
            $0.windowState.bundleID != state.cards.first?.windowState.bundleID
        }
        VStack(alignment:.leading,spacing:0) {
            ForEach(Array(state.rows.enumerated()),id:\.offset) { rowIndex,row in
                HStack(alignment:.top,spacing:0) {
                    ForEach(Array(row.enumerated()),id:\.element.identity) { index,card in
                        Group {
                            if card.list != nil { PreviewListRow(showsAppIcon:showsAppIcon,card:card) }
                            else { PreviewCardContent(card:card) }
                        }.id(card.identity)
                            .padding(.leading,card.frame.minX-(index == 0 ? 0 : row[index-1].frame.maxX))
                    }
                }.padding(.top,rowIndex == 0 ? state.documentSize.height-row[0].frame.maxY : state.rows[rowIndex-1][0].frame.minY-row[0].frame.maxY)
            }
        }.frame(width:state.documentSize.width,height:state.documentSize.height,alignment:.topLeading)
    }
}

@MainActor final class PreviewScrollView: NSScrollView {
    private let edgeMask = CAGradientLayer()
    var horizontalScrollEnabled = false
    var maxScrollX: CGFloat {
        guard let doc = documentView else { return 0 }
        return max(0, doc.bounds.width - contentView.bounds.width)
    }
    var maxScrollY: CGFloat {
        guard let doc = documentView else { return 0 }
        return max(0, doc.bounds.height - contentView.bounds.height)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        drawsBackground = false
        borderType = .noBorder
        automaticallyAdjustsContentInsets = false
        scrollerStyle = .overlay
        autohidesScrollers = true
        hasHorizontalScroller = false
        hasVerticalScroller = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        updateEdgeFades()
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        updateEdgeFades()
    }

    override func scrollWheel(with event: NSEvent) {
        guard horizontalScrollEnabled, maxScrollX > 0.5 else {
            super.scrollWheel(with: event)
            return
        }
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        if abs(dx) >= abs(dy), dx != 0 {
            super.scrollWheel(with: event)
            return
        }
        guard dy != 0 else {
            super.scrollWheel(with: event)
            return
        }
        let step = event.hasPreciseScrollingDeltas ? -dy : -dy * 3
        let current = contentView.bounds.origin
        let nextX = min(maxScrollX, max(0, current.x + step))
        guard abs(nextX - current.x) > 0.01 else { return }
        contentView.scroll(to: NSPoint(x: nextX, y: current.y))
        reflectScrolledClipView(contentView)
    }

    func scrollToInitialX(_ x: CGFloat) {
        let clamped = min(maxScrollX, max(0, x))
        contentView.scroll(to: NSPoint(x: clamped, y: 0))
        reflectScrolledClipView(contentView)
    }

    func clampScrollIfNeeded() {
        let current = contentView.bounds.origin
        let clamped = NSPoint(
            x: min(maxScrollX, max(0, current.x)),
            y: min(maxScrollY, max(0, current.y))
        )
        if abs(clamped.x - current.x) > 0.5 || abs(clamped.y - current.y) > 0.5 {
            contentView.scroll(to: clamped)
            reflectScrolledClipView(contentView)
        } else {
            updateEdgeFades()
        }
    }

    private func updateEdgeFades() {
        guard horizontalScrollEnabled, maxScrollX > 0.5, bounds.width > 1 else {
            layer?.mask = nil
            return
        }
        let scrollX = contentView.bounds.minX
        let leftFade = scrollX > 1
        let rightFade = scrollX < maxScrollX - 1
        guard leftFade || rightFade else {
            layer?.mask = nil
            return
        }
        let fadeFraction = min(22, bounds.width / 4) / bounds.width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edgeMask.frame = CGRect(origin: .zero, size: bounds.size)
        edgeMask.startPoint = CGPoint(x: 0, y: 0.5)
        edgeMask.endPoint = CGPoint(x: 1, y: 0.5)
        edgeMask.locations = [
            0,
            NSNumber(value: Double(fadeFraction)),
            NSNumber(value: Double(1 - fadeFraction)),
            1
        ]
        let opaque = NSColor.black.cgColor
        let clear = NSColor.clear.cgColor
        edgeMask.colors = [leftFade ? clear : opaque, opaque, opaque, rightFade ? clear : opaque]
        layer?.mask = edgeMask
        CATransaction.commit()
    }
}

/// Window/CA boundary and scroll container; SwiftUI owns the material, cards, and permission footer.
@MainActor final class PreviewChrome: NSView {
    static let shadowInset: CGFloat = 32
    private let state: PreviewSceneState
    private let plateHost: NSHostingView<PreviewPlateScene>
    private let contentContainer = NSView()
    let scrollView = PreviewScrollView()
    private let documentHost: NSHostingView<PreviewCardsScene>
    private let footerHost: NSHostingView<PreviewPermissionFooterScene>
    private var scrollObserver: NSObjectProtocol?
    var onScrollReconcile: (() -> Void)?
    var viewportScreenRect: CGRect? {
        guard let window, window.isVisible else { return nil }
        let inset = Self.shadowInset + CGFloat(PreviewLayout.chromeInset)
        var viewport = bounds.insetBy(dx:inset,dy:inset)
        if let list = state.cards.first?.list {
            viewport.origin.y += list.footerHeight
            viewport.size.height -= list.footerHeight
        }
        return window.convertToScreen(convert(viewport,to:nil))
    }
    init(frame:CGRect,style:TaskbarStyle,cards:[PreviewCard],documentSize:CGSize,initialScrollX:CGFloat = 0) {
        state = PreviewSceneState(cards:cards,documentSize:documentSize,style:style)
        plateHost = NSHostingView(rootView:PreviewPlateScene(state:state)); plateHost.sizingOptions = []
        documentHost = NSHostingView(rootView:PreviewCardsScene(state:state)); documentHost.sizingOptions = []
        footerHost = NSHostingView(rootView:PreviewPermissionFooterScene(state:state)); footerHost.sizingOptions = []
        super.init(frame:frame); setAccessibilityElement(false); clipsToBounds = false
        plateHost.wantsLayer = true; plateHost.clipsToBounds = false; plateHost.autoresizingMask = [.width,.height]
        contentContainer.wantsLayer = true; contentContainer.clipsToBounds = false; contentContainer.autoresizingMask = [.width,.height]
        documentHost.wantsLayer = true
        footerHost.wantsLayer = true
        scrollView.documentView = documentHost
        contentContainer.addSubview(scrollView)
        contentContainer.addSubview(footerHost)
        addSubview(plateHost); addSubview(contentContainer)
        cards.forEach { $0.container = self }
        layoutSubviews()
        scrollView.scrollToInitialX(initialScrollX)
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.reconcileHoverOnScroll() }
            } else {
                Task { @MainActor [weak self] in self?.reconcileHoverOnScroll() }
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit {
        MainActor.assumeIsolated {
            if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        }
    }
    override func layout() {
        super.layout()
        layoutSubviews()
        scrollView.clampScrollIfNeeded()
    }
    private func layoutSubviews() {
        plateHost.frame = bounds
        contentContainer.frame = bounds.insetBy(dx: Self.shadowInset, dy: Self.shadowInset)
        let inset = CGFloat(PreviewLayout.chromeInset)
        let footerHeight = state.cards.first?.list?.footerHeight ?? 0
        let viewportWidth = max(0, contentContainer.bounds.width - 2 * inset)
        let viewportHeight = max(0, contentContainer.bounds.height - 2 * inset - footerHeight)
        scrollView.frame = CGRect(x: inset, y: inset + footerHeight, width: viewportWidth, height: viewportHeight)
        footerHost.frame = CGRect(x: inset, y: inset, width: viewportWidth, height: footerHeight)
        footerHost.isHidden = footerHeight <= 0
        if !documentHost.frame.size.equalTo(state.documentSize) {
            documentHost.frame = CGRect(origin: .zero, size: state.documentSize)
        }
        let isList = state.cards.first?.list != nil
        scrollView.horizontalScrollEnabled = !isList
        scrollView.hasVerticalScroller = isList && state.documentSize.height > viewportHeight + 0.5
    }
    func reconcileHover() {
        let point = NSEvent.mouseLocation
        for card in state.cards where card.active { card.updatePointerHover(at:point) }
    }
    private func reconcileHoverOnScroll() {
        reconcileHover()
        onScrollReconcile?()
    }
    func update(frame:CGRect,style:TaskbarStyle,cards:[PreviewCard],documentSize:CGSize,
                initialScrollX:CGFloat = 0,resetScroll:Bool = true) {
        state.cards.forEach { $0.container = nil }
        self.frame = frame
        state.update(cards:cards,documentSize:documentSize,style:style)
        cards.forEach { $0.container = self }
        layoutSubviews()
        if resetScroll {
            scrollView.scrollToInitialX(initialScrollX)
        } else {
            scrollView.clampScrollIfNeeded()
        }
        needsLayout = true
    }
    func animateCrossHandoffContentFadeIn() {
        HoverPopoverMotion.animateContentHandoffFadeIn(on: contentContainer.layer)
    }
    func clearCrossHandoffContentFade() {
        HoverPopoverMotion.clearContentHandoffFade(on: contentContainer.layer)
    }
    func applyStyle(_ style:TaskbarStyle) { state.updateStyle(style); state.cards.forEach { $0.applyStyle(style) } }
}

@MainActor final class FullSizePreviewSurface: NSView {
    private let imageLayer = CALayer()
    private(set) var image: NSImage

    init(image: NSImage, label: String, frame: CGRect) {
        self.image = image
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(label)
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.minificationFilter = .trilinear
        imageLayer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
        imageLayer.wantsExtendedDynamicRangeContent = false
        imageLayer.frame = bounds
        layer?.addSublayer(imageLayer)
        applyImage(image, animated: false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        imageLayer.frame = bounds
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    func update(image newImage: NSImage) {
        guard image !== newImage else { return }
        image = newImage
        applyImage(newImage, animated: true)
    }

    private func applyImage(_ newImage: NSImage, animated: Bool) {
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
        let backing: Any = newImage.cgImage(forProposedRect: nil, context: nil, hints: nil) ?? newImage
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.12
            transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
            imageLayer.add(transition, forKey: "fullsize-crossfade")
        } else {
            imageLayer.removeAnimation(forKey: "fullsize-crossfade")
        }
        imageLayer.contents = backing
    }
}
