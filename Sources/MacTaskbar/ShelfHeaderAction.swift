import AppKit
import SwiftUI

enum ShelfHeaderActionContent: Equatable { case symbol(String), text(String) }
@MainActor private final class ShelfHeaderActionState: ObservableObject {
    struct Presentation: Equatable {
        var content: ShelfHeaderActionContent
        var label: String
        var help: String
        var enabled = true
        var style = ShelfControlStyle.normal
        var size = CGSize.zero
        var menuRevision: UInt64 = 0
        var badgeCount: Int = 0
    }
    let identifier: String
    @Published private(set) var presentation: Presentation
    var menu: AppMenu?
    var activate: (() -> Void)?
    var pressedChanged: ((Bool) -> Void)?
    init(content:ShelfHeaderActionContent, identifier:String, label:String, help:String) {
        self.identifier = identifier
        presentation = .init(content:content,label:label,help:help)
    }
    func update(_ value:Presentation) {
        guard value != presentation else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { presentation = value }
    }
}
private struct ShelfHeaderActionStyle: ButtonStyle {
    let glass: Bool
    let onPressChanged: (Bool) -> Void
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration:Configuration) -> some View {
        configuration.label
            .opacity(enabled ? (glass || !configuration.isPressed ? 1 : 0.6) : 0.35)
            .onChange(of:configuration.isPressed) { _, pressed in onPressChanged(pressed) }
    }
}
@MainActor private struct ShelfHeaderActionGlyph: View {
    let content: ShelfHeaderActionContent
    let style: ShelfControlStyle
    private func symbolSize(_ name: String) -> CGFloat {
        guard style == .normal else { return 16 }
        // Balance the wide folder and the denser grids against the gear.
        return switch name {
        case "folder.badge.gearshape": 18.5
        case "square.grid.2x2": 14.5
        case "square.grid.3x3": 13.5
        case "rectangle.grid.3x2": 15
        default: 16
        }
    }
    var body: some View {
        switch content {
        case .symbol(let name):
            let side = symbolSize(name)
            Image(systemName:name).resizable().scaledToFit().frame(width:side,height:side)
        case .text(let title):
            Text(title).font(.system(size:12))
        }
    }
}
@MainActor private struct ShelfHeaderActionShadowContent: View {
    @ObservedObject var state: ShelfHeaderActionState
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let value = state.presentation
        let dark = colorScheme == .dark
        let inset = ShelfControlPlate.shadowInset
        Group {
            if value.style.usesGlass, value.size.width > 0, value.size.height > 0 {
                ShelfExteriorShadow(
                    shape:Capsule(),
                    opacity:dark ? 0.25 : 0.14,
                    radius:8,
                    y:3
                ).frame(width:value.size.width,height:value.size.height)
            }
        }
        .frame(width:value.size.width+inset*2,height:value.size.height+inset*2)
        .accessibilityHidden(true)
    }
}
@MainActor private struct ShelfHeaderActionView: View {
    @ObservedObject var state: ShelfHeaderActionState
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let value = state.presentation
        let dark = colorScheme == .dark
        let label = ShelfHeaderActionGlyph(content:value.content,style:value.style)
            .foregroundStyle(.primary)
            .frame(width:value.size.width,height:value.size.height)
            .contentShape(value.style.hitShape(normalRadius:ShelfHeaderGeometry.controlRadius))
        let control = Group {
            if let menu = state.menu {
                Menu {
                    AppMenuContent(menu:menu)
                } label: {
                    label
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(ShelfHeaderActionStyle(glass:value.style.usesGlass) { state.pressedChanged?($0) })
            } else {
                Button { state.activate?() } label: {
                    label
                }
                .buttonStyle(ShelfHeaderActionStyle(glass:value.style.usesGlass) { state.pressedChanged?($0) })
            }
        }
        .disabled(!value.enabled)
        .focused($focused).focusEffectDisabled()

        Group {
            if #available(macOS 26.0,*), value.style == .glass {
                control.glassEffect(.regular.interactive(value.enabled),in:Capsule())
            } else if value.style == .calibratedGlass {
                control.background {
                    ShelfGlassMotionSurface.button(
                        shape:Capsule(),
                        shapeBounds:CGRect(origin:.zero,size:value.size),
                        containerSize:value.size,
                        dark:dark,
                        opaque:opaque
                    )
                }
            } else if value.style == .glassSnapshot {
                control.background {
                    Capsule()
                        .fill(Color.white.opacity(dark ? 0.12 : 0.8))
                        .overlay(Capsule().stroke(Color.primary.opacity(0.10),lineWidth:0.5))
                }
            } else {
                control.background {
                    let plate = RoundedRectangle(cornerRadius:ShelfHeaderGeometry.controlRadius,style:.continuous)
                    let ink = dark ? Color.white : Color.black
                    plate.fill(opaque ? Color(nsColor:.controlBackgroundColor) : Color.black.opacity(dark ? 0.20 : 0.055))
                        .overlay(plate.stroke(contrast == .increased ? Color.primary.opacity(0.6) : (opaque ? Color(nsColor:.separatorColor) : ink.opacity(0.14)),
                                              lineWidth:(opaque || contrast == .increased) ? 1 : 0.5))
                        .allowsHitTesting(false)
                }
            }
        }
        .overlay {
            if focused && value.style == .normal {
                RoundedRectangle(cornerRadius:ShelfHeaderGeometry.controlRadius,style:.continuous)
                    .strokeBorder(Color(nsColor:.keyboardFocusIndicatorColor),lineWidth:2)
                    .allowsHitTesting(false)
            } else if focused {
                Capsule().stroke(Color(nsColor:.keyboardFocusIndicatorColor),lineWidth:1)
                    .padding(3).allowsHitTesting(false)
            }
        }
        .overlay(alignment:.topTrailing) {
            if value.badgeCount > 0 {
                let badgeText = "\(value.badgeCount)"
                let fontSize: CGFloat = 10
                ZStack {
                    Capsule()
                        .fill(NotificationBadgeStyle.actionFill(dark: dark))
                        .shadow(color: NotificationBadgeStyle.cornerShadowColor, radius: NotificationBadgeStyle.cornerShadowRadius, y: NotificationBadgeStyle.cornerShadowY)
                    BadgeText(text:badgeText,fontSize:fontSize)
                        .foregroundStyle(.white)
                        .padding(.horizontal, value.badgeCount > 9 ? 4 : 0)
                }
                .frame(minWidth: 16, minHeight: 16)
                .frame(height: 16)
                .fixedSize(horizontal: true, vertical: false)
                .offset(x: 3, y: -3)
                .allowsHitTesting(false)
            }
        }
        .help(value.help).accessibilityIdentifier(state.identifier).accessibilityLabel(value.label)
    }
}
@MainActor private final class ShelfHeaderActionHost: NSHostingView<ShelfHeaderActionView> {
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
}

/// SwiftUI owns the control, its glass backing (native `.glassEffect` or calibrated SDR
/// under Genie), and keyboard focus/AX semantics, while `shadowHost` holds the persistent
/// Glass-only drop shadow and pure Core Animation drives hover/press feedback.
@MainActor final class ShelfHeaderAction: NSView {
    private let state: ShelfHeaderActionState
    private let shadowHost: ShelfPassiveTileHost<ShelfHeaderActionShadowContent>
    private let foreground: ShelfHeaderActionHost
    private let hoverLayer = CALayer()
    private var trackingArea: NSTrackingArea?
    private(set) var isHovered = false
    private var isPressed = false
    private(set) var motionSuppressed = false
    var controlStyle = ShelfControlStyle.normal {
        didSet {
            if oldValue != controlStyle { updateGeometry() }
        }
    }
    var action: (() -> Void)?
    var popupMenu: AppMenu? { state.menu }
    var enabled: Bool {
        get { state.presentation.enabled }
        set {
            var value = state.presentation; value.enabled = newValue; state.update(value)
            if !newValue { isPressed = false; isHovered = false; updateInteractionState(animated:false) }
        }
    }
    override var isFlipped: Bool { true }
    override var isHidden: Bool {
        didSet {
            if isHidden { clearPointerFeedback() }
        }
    }
    init(_ content:ShelfHeaderActionContent, identifier:String, label:String, help:String) {
        state = ShelfHeaderActionState(content:content,identifier:identifier,label:label,help:help)
        shadowHost = ShelfPassiveTileHost(rootView:ShelfHeaderActionShadowContent(state:state))
        foreground = ShelfHeaderActionHost(rootView:ShelfHeaderActionView(state:state))
        super.init(frame:.zero); wantsLayer = true; clipsToBounds = false
        setAccessibilityElement(false)
        shadowHost.sizingOptions = []; shadowHost.wantsLayer = true; shadowHost.clipsToBounds = false
        shadowHost.isHidden = true
        shadowHost.setAccessibilityElement(false); shadowHost.setAccessibilityHidden(true)
        foreground.sizingOptions = []; foreground.wantsLayer = true; foreground.clipsToBounds = false
        hoverLayer.cornerCurve = .continuous; hoverLayer.opacity = 0; hoverLayer.zPosition = 10
        addSubview(shadowHost); addSubview(foreground)
        layer?.addSublayer(hoverLayer)
        state.activate = { [weak self] in self?.activate() }
        state.pressedChanged = { [weak self] pressed in
            guard let self, self.isPressed != pressed else { return }
            self.isPressed = pressed
            self.updateInteractionState(animated:true)
        }
    }
    required init?(coder:NSCoder) { fatalError() }
    func configure(_ content:ShelfHeaderActionContent, label:String, help:String, menu:AppMenu? = nil) {
        let hadMenu = state.menu != nil
        state.menu = menu
        var value = state.presentation; value.content = content; value.label = label; value.help = help
        if menu != nil || hadMenu { value.menuRevision &+= 1 }
        state.update(value)
    }
    func setBadgeCount(_ count: Int) {
        var value = state.presentation
        value.badgeCount = max(0,count)
        state.update(value)
    }
    func activate() { guard enabled else { return }; action?() }
    override func layout() { super.layout(); updateGeometry() }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateInteractionState(animated:false)
    }
    override func viewWillMove(toWindow newWindow:NSWindow?) {
        if newWindow == nil { clearPointerFeedback() }
        super.viewWillMove(toWindow:newWindow)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeAlways,.inVisibleRect],owner:self)
        addTrackingArea(area); trackingArea = area
    }
    override func mouseEntered(with event:NSEvent) {
        guard !isHovered else { return }
        isHovered = !motionSuppressed; updateInteractionState(animated:true)
    }
    override func mouseExited(with event:NSEvent) {
        guard isHovered else { return }
        isHovered = false; updateInteractionState(animated:true)
    }
    func setMotionSuppressed(_ suppressed: Bool) {
        guard motionSuppressed != suppressed else { return }
        motionSuppressed = suppressed
        if suppressed {
            clearPointerFeedback()
        } else {
            if let window, window.isVisible {
                isHovered = bounds.contains(convert(window.mouseLocationOutsideOfEventStream,from:nil))
            }
            updateInteractionState(animated:false)
        }
    }
    func clearPointerFeedback() {
        isPressed = false; isHovered = false
        updateInteractionState(animated:false)
    }
    private func updateInteractionState(animated: Bool) {
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        let active = !motionSuppressed && !isHidden && window != nil
        let showPress = (controlStyle == .normal || controlStyle == .calibratedGlass) && isPressed && enabled && active
        let showHover = isHovered && enabled && !isPressed && active
        let color = (dark ? NSColor.white : NSColor.black)
            .withAlphaComponent(showPress ? (dark ? 0.18 : 0.11) : (dark ? 0.11 : 0.065)).cgColor
        CATransaction.begin(); CATransaction.setDisableActions(true)
        hoverLayer.frame = bounds
        hoverLayer.cornerRadius = controlStyle == .normal ? ShelfHeaderGeometry.controlRadius : bounds.height/2
        hoverLayer.backgroundColor = color
        CATransaction.commit()
        ShelfHeaderHover.setOpacity((showPress || showHover) ? 1 : 0,on:hoverLayer,animated:animated)
        if let layer { ShelfHeaderHover.setPressScale(controlStyle == .calibratedGlass && showPress ? 0.97 : 1,on:layer,animated:animated) }
    }
    private func updateGeometry() {
        shadowHost.isHidden = !controlStyle.usesGlass
        let inset = ShelfControlPlate.shadowInset
        let shadowFrame = bounds.insetBy(dx:-inset,dy:-inset)
        if shadowHost.frame != shadowFrame { shadowHost.frame = shadowFrame }
        if foreground.frame != bounds { foreground.frame = bounds }
        var value = state.presentation
        value.size = bounds.size
        value.style = controlStyle
        state.update(value)
        updateInteractionState(animated:false)
    }
}
