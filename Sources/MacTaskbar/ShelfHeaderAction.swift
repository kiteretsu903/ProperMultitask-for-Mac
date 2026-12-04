import AppKit
import SwiftUI

enum ShelfHeaderActionContent: Equatable { case symbol(String), text(String) }
@MainActor private final class ShelfHeaderActionState: ObservableObject {
    struct Presentation: Equatable {
        var content: ShelfHeaderActionContent
        var label: String
        var help: String
        var enabled = true
        var size = CGSize.zero
    }
    let identifier: String
    @Published private(set) var presentation: Presentation
    var activate: (() -> Void)?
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
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
    }
}
@MainActor private struct ShelfHeaderActionView: View {
    @ObservedObject var state: ShelfHeaderActionState
    @FocusState private var focused: Bool
    var body: some View {
        let value = state.presentation
        Button { state.activate?() } label: {
            Group {
                switch value.content {
                case .symbol(let name):
                    Image(systemName:name).resizable().scaledToFit().frame(width:16,height:16)
                case .text(let title): Text(title).font(.system(size:12))
                }
            }.foregroundStyle(.primary)
                .frame(width:value.size.width,height:value.size.height)
                .contentShape(Capsule())
        }
        .buttonStyle(ShelfHeaderActionStyle()).disabled(!value.enabled)
        .focused($focused).focusEffectDisabled()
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

/// SwiftUI owns the control semantics/glyph. The passive optical carrier uses
/// the same local bounds and persists when moved outside a Glass Genie mesh.
@MainActor final class ShelfHeaderAction: NSView {
    private let state: ShelfHeaderActionState
    private let foreground: ShelfHeaderActionHost
    let optics = ShelfControlPlate(role:.button)
    private var opticalSourceFrame: CGRect?
    private(set) var renderingMode: SurfaceRenderingMode = .normal
    var usesLiquidGlass: Bool { renderingMode.resolved == .liquidGlass }
    var action: (() -> Void)?
    var enabled: Bool {
        get { state.presentation.enabled }
        set { var value = state.presentation; value.enabled = newValue; state.update(value) }
    }
    override var isFlipped: Bool { true }
    init(_ content:ShelfHeaderActionContent, identifier:String, label:String, help:String) {
        state = ShelfHeaderActionState(content:content,identifier:identifier,label:label,help:help)
        foreground = ShelfHeaderActionHost(rootView:ShelfHeaderActionView(state:state))
        super.init(frame:.zero); wantsLayer = true; clipsToBounds = false
        setAccessibilityElement(false)
        foreground.sizingOptions = []; addSubview(optics); addSubview(foreground)
        state.activate = { [weak self] in self?.activate() }
    }
    required init?(coder:NSCoder) { fatalError() }
    func configure(_ content:ShelfHeaderActionContent, label:String, help:String) {
        var value = state.presentation; value.content = content; value.label = label; value.help = help
        state.update(value)
    }
    func activate() { guard enabled else { return }; action?() }
    func style(_ mode:SurfaceRenderingMode) { renderingMode = mode; updateGeometry() }
    override func layout() { super.layout(); updateGeometry() }
    private func updateGeometry() {
        foreground.frame = bounds
        var value = state.presentation; value.size = bounds.size; state.update(value)
        guard opticalSourceFrame == nil else { return }
        optics.present(CGPath(roundedRect:bounds,cornerWidth:bounds.height/2,cornerHeight:bounds.height/2,transform:nil),glass:usesLiquidGlass)
    }
    func beginOpticalPlayback() -> [ShelfControlPlate] {
        opticalSourceFrame = optics.faceFrame
        return [optics]
    }
    func endOpticalPlayback() {
        guard let source = opticalSourceFrame else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        addSubview(optics,positioned:.below,relativeTo:foreground); optics.appearance = nil
        optics.present(CGPath(roundedRect:source,cornerWidth:source.height/2,cornerHeight:source.height/2,transform:nil),glass:usesLiquidGlass)
        opticalSourceFrame = nil; updateGeometry()
        CATransaction.commit()
    }
}
