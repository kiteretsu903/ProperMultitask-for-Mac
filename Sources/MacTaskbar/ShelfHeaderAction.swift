import AppKit
import SwiftUI

enum ShelfHeaderActionContent: Equatable { case symbol(String), text(String) }
@MainActor private final class ShelfHeaderActionState: ObservableObject {
    struct Presentation: Equatable {
        var content: ShelfHeaderActionContent
        var label: String
        var help: String
        var enabled = true
        var glass = false
        var showRestGlyph = true
        var size = CGSize.zero
    }
    let identifier: String
    @Published private(set) var presentation: Presentation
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
    var body: some View {
        switch content {
        case .symbol(let name):
            Image(systemName:name).resizable().scaledToFit().frame(width:16,height:16)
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
            if value.glass, value.size.width > 0, value.size.height > 0 {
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
@MainActor private struct ShelfHeaderActionGlyphContent: View {
    @ObservedObject var state: ShelfHeaderActionState
    var body: some View {
        let value = state.presentation
        ShelfHeaderActionGlyph(content:value.content)
            .foregroundStyle(.primary)
            .opacity(value.enabled ? 1 : 0.35)
            .frame(width:value.size.width,height:value.size.height)
            .accessibilityHidden(true)
    }
}
@MainActor private struct ShelfHeaderActionMotionContent: View {
    @ObservedObject var state: ShelfHeaderActionState
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let value = state.presentation
        let dark = colorScheme == .dark
        ShelfGlassMotionSurface.button(
            shape:Capsule(),
            shapeBounds:CGRect(origin:.zero,size:value.size),
            containerSize:value.size,
            dark:dark,
            opaque:opaque
        )
        .frame(width:value.size.width,height:value.size.height)
        .accessibilityHidden(true)
    }
}
@MainActor private struct ShelfHeaderActionView: View {
    @ObservedObject var state: ShelfHeaderActionState
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let value = state.presentation
        let dark = colorScheme == .dark
        let button = Button { state.activate?() } label: {
            ShelfHeaderActionGlyph(content:value.content)
                .foregroundStyle(.primary)
                .opacity(value.showRestGlyph ? 1 : 0)
                .frame(width:value.size.width,height:value.size.height)
                .contentShape(Capsule())
        }
        .buttonStyle(ShelfHeaderActionStyle(glass:value.glass) { state.pressedChanged?($0) }).disabled(!value.enabled)
        .focused($focused).focusEffectDisabled()

        Group {
            if #available(macOS 26.0,*), value.glass {
                button.glassEffect(.regular.interactive(value.enabled),in:Capsule())
            } else {
                button.background {
                    Capsule()
                        .fill(Color.white.opacity(dark ? 0.12 : 0.8))
                        .overlay(Capsule().stroke(Color.primary.opacity(0.10),lineWidth:0.5))
                }
            }
        }
        .overlay {
            if focused {
                Capsule().stroke(Color(nsColor:.keyboardFocusIndicatorColor),lineWidth:1)
                    .padding(3).allowsHitTesting(false)
            }
        }
        .help(value.help).accessibilityIdentifier(state.identifier).accessibilityLabel(value.label)
    }
}
@MainActor private final class ShelfHeaderActionHost: NSHostingView<ShelfHeaderActionView> {
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
}

/// SwiftUI owns the control, its interactive native Liquid Glass backing, and
/// its keyboard focus/AX semantics, while `shadowHost` holds the persistent
/// Glass-only drop shadow and a lazy SDR `motionOverlay` crossfades back at Genie settle.
@MainActor final class ShelfHeaderAction: NSView {
    private let state: ShelfHeaderActionState
    private let shadowHost: ShelfPassiveTileHost<ShelfHeaderActionShadowContent>
    private let foreground: ShelfHeaderActionHost
    private var motionOverlay: ShelfPassiveTileHost<ShelfHeaderActionMotionContent>?
    private var glyphOverlay: ShelfPassiveTileHost<ShelfHeaderActionGlyphContent>?
    private let handoff = ShelfGlassHandoffController()
    private let hoverLayer = CALayer()
    private var trackingArea: NSTrackingArea?
    private(set) var isHovered = false
    private var isPressed = false
    private(set) var motionPlate = false
    private(set) var renderingMode: SurfaceRenderingMode = .normal
    var usesLiquidGlass: Bool { renderingMode.resolved == .liquidGlass }
    var retainedGlassShadowHost: NSView { shadowHost }
    var faceFrame: CGRect { bounds }
    var outline: CGPath { CGPath(roundedRect:bounds,cornerWidth:bounds.height/2,cornerHeight:bounds.height/2,transform:nil) }
    var action: (() -> Void)?
    var enabled: Bool {
        get { state.presentation.enabled }
        set {
            var value = state.presentation; value.enabled = newValue; state.update(value)
            if !newValue { isHovered = false; updateHoverLayer(animated:false) }
        }
    }
    override var isFlipped: Bool { true }
    override var isHidden: Bool {
        didSet {
            if isHidden {
                isPressed = false
                if isHovered { isHovered = false }
                updateHoverLayer(animated:false)
            }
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
            self.updateHoverLayer(animated:true)
        }
    }
    required init?(coder:NSCoder) { fatalError() }
    func configure(_ content:ShelfHeaderActionContent, label:String, help:String) {
        var value = state.presentation; value.content = content; value.label = label; value.help = help
        state.update(value)
    }
    func activate() { guard enabled else { return }; action?() }
    func style(_ mode:SurfaceRenderingMode) { renderingMode = mode; updateGeometry() }
    override func layout() { super.layout(); updateGeometry() }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateHoverLayer(animated:false)
    }
    override func viewWillMove(toWindow newWindow:NSWindow?) {
        if newWindow == nil {
            isPressed = false; isHovered = false; updateHoverLayer(animated:false)
        }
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
        isHovered = true; updateHoverLayer(animated:true)
    }
    override func mouseExited(with event:NSEvent) {
        guard isHovered else { return }
        isHovered = false; updateHoverLayer(animated:true)
    }
    private func updateHoverLayer(animated: Bool) {
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        let color = (dark ? NSColor.white : NSColor.black).withAlphaComponent(dark ? 0.11 : 0.065).cgColor
        CATransaction.begin(); CATransaction.setDisableActions(true)
        hoverLayer.frame = bounds
        hoverLayer.cornerRadius = bounds.height/2
        hoverLayer.backgroundColor = color
        CATransaction.commit()
        let show = isHovered && enabled && !isPressed && !isHidden && !motionPlate && window != nil
        ShelfHeaderHover.setOpacity(show ? 1 : 0,on:hoverLayer,animated:animated)
    }
    private func setShowRestGlyph(_ visible: Bool) {
        var value = state.presentation
        guard value.showRestGlyph != visible else { return }
        value.showRestGlyph = visible
        state.update(value)
        foreground.layoutSubtreeIfNeeded()
    }
    private func ensureGlyphOverlay(above sibling: NSView) -> ShelfPassiveTileHost<ShelfHeaderActionGlyphContent> {
        let glyphs: ShelfPassiveTileHost<ShelfHeaderActionGlyphContent>
        if let existing = glyphOverlay { glyphs = existing }
        else {
            let created = ShelfPassiveTileHost(rootView:ShelfHeaderActionGlyphContent(state:state))
            created.sizingOptions = []; created.wantsLayer = true; created.clipsToBounds = false
            created.setAccessibilityElement(false); created.setAccessibilityHidden(true)
            addSubview(created,positioned:.above,relativeTo:sibling)
            glyphOverlay = created; glyphs = created
        }
        if glyphs.frame != bounds { glyphs.frame = bounds }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        glyphs.isHidden = false; glyphs.layer?.opacity = 1
        CATransaction.commit()
        glyphs.layoutSubtreeIfNeeded()
        return glyphs
    }
    private func cancelHandoff(hideOverlay: Bool = false) {
        if hideOverlay { setShowRestGlyph(true) }
        handoff.cancel(reveal:[foreground.layer],conceal:[motionOverlay?.layer]) {
            if hideOverlay {
                self.motionOverlay?.isHidden = true
                self.glyphOverlay?.isHidden = true
            }
        }
    }
    private func syncMotionAppearance() {
        let showMotion = motionPlate && usesLiquidGlass
        foreground.isHidden = showMotion
        if showMotion {
            setShowRestGlyph(false)
            let overlay: ShelfPassiveTileHost<ShelfHeaderActionMotionContent>
            if let existing = motionOverlay { overlay = existing }
            else {
                let created = ShelfPassiveTileHost(rootView:ShelfHeaderActionMotionContent(state:state))
                created.sizingOptions = []; created.wantsLayer = true; created.clipsToBounds = false
                created.setAccessibilityElement(false); created.setAccessibilityHidden(true)
                addSubview(created,positioned:.above,relativeTo:foreground)
                motionOverlay = created; overlay = created
            }
            if overlay.frame != bounds { overlay.frame = bounds }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            overlay.isHidden = false; overlay.layer?.opacity = 1
            CATransaction.commit()
            overlay.layoutSubtreeIfNeeded()
            _ = ensureGlyphOverlay(above:overlay)
        } else {
            motionOverlay?.isHidden = true
            if !handoff.active {
                glyphOverlay?.isHidden = true
                setShowRestGlyph(true)
            }
        }
    }
    func setMotionPlate(_ active: Bool, crossfade: TimeInterval = 0) {
        if active {
            cancelHandoff()
            motionPlate = true
            isPressed = false; isHovered = false; updateHoverLayer(animated:false)
            syncMotionAppearance()
            return
        }
        if !motionPlate && !handoff.active,
           motionOverlay == nil || motionOverlay?.isHidden == true,
           glyphOverlay == nil || glyphOverlay?.isHidden == true {
            return
        }
        if !motionPlate && handoff.active && crossfade > 0 { return }
        motionPlate = false
        updateHoverLayer(animated:crossfade > 0)
        setShowRestGlyph(false)
        foreground.isHidden = false
        foreground.layoutSubtreeIfNeeded()
        if let overlay = motionOverlay, !overlay.isHidden, usesLiquidGlass,
           crossfade > 0, !ShelfInteractionMotion.reduced, window?.isVisible == true {
            cancelHandoff()
            _ = ensureGlyphOverlay(above:overlay)
            let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
            ShelfGlassHandoff.crossfade(reveal:foreground.layer,conceal:overlay.layer,duration:crossfade,dark:dark)
            handoff.schedule(after:crossfade) { [weak self] in
                self?.cancelHandoff(hideOverlay:true)
            }
        } else {
            cancelHandoff(hideOverlay:true)
        }
    }
    private func updateGeometry() {
        shadowHost.isHidden = !usesLiquidGlass
        let inset = ShelfControlPlate.shadowInset
        let shadowFrame = bounds.insetBy(dx:-inset,dy:-inset)
        if shadowHost.frame != shadowFrame { shadowHost.frame = shadowFrame }
        if foreground.frame != bounds { foreground.frame = bounds }
        if let overlay = motionOverlay, overlay.frame != bounds { overlay.frame = bounds }
        if let glyphs = glyphOverlay, glyphs.frame != bounds { glyphs.frame = bounds }
        var value = state.presentation
        value.size = bounds.size
        value.glass = usesLiquidGlass
        state.update(value)
        if !usesLiquidGlass && (handoff.active || motionOverlay?.isHidden == false || glyphOverlay?.isHidden == false) {
            motionPlate = false
            cancelHandoff(hideOverlay:true)
            syncMotionAppearance()
        } else if motionPlate {
            syncMotionAppearance()
        }
        updateHoverLayer(animated:false)
    }
}
