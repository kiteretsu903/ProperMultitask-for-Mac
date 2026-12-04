import TaskbarCore
import AppKit
import SwiftUI

@MainActor private final class ShelfModeState: ObservableObject {
    struct Presentation: Equatable {
        var mode = ShelfBrowseMode.custom
        var size = CGSize.zero
        var glass = false
    }
    @Published var presentation = Presentation()
    var choose: ((ShelfBrowseMode) -> Void)?
}
@MainActor private struct ShelfModeContent: View {
    @ObservedObject var state: ShelfModeState
    var body: some View {
        let value = state.presentation
        HStack(spacing:0) {
            ForEach(ShelfBrowseMode.allCases,id:\.self) { mode in
                Button { state.choose?(mode) } label: {
                    Text(mode.title).font(.system(size:value.glass ? 13 : 12,weight:.medium))
                        .foregroundStyle(value.glass || value.mode == mode ? Color.primary : Color.secondary)
                        .frame(width:max(0,(value.size.width-8)/3),height:max(0,value.size.height-8))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("shelf-mode-"+mode.rawValue)
                .accessibilityValue(value.mode == mode ? "Selected" : "")
                .accessibilityAddTraits(value.mode == mode ? .isSelected : [])
            }
        }.padding(4)
        .frame(width:value.size.width,height:value.size.height)
        .accessibilityElement(children:.contain)
        .accessibilityIdentifier("shelf-mode-tabs").accessibilityLabel("App Panel view")
    }
}
@MainActor private final class ShelfModeHost: NSHostingView<ShelfModeContent> {
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
}
@MainActor final class ShelfModePicker: NSView {
    private let state = ShelfModeState()
    private let foreground: ShelfModeHost
    let trackOptics = ShelfControlPlate(role:.track)
    let selectionOptics = ShelfControlPlate(role:.selection)
    var plate: CALayer { selectionOptics.layer! }
    private(set) var mode = ShelfBrowseMode.custom
    private var pendingChange: DispatchWorkItem?
    private var opticalSourceFrames: [CGRect]?
    var changed: ((ShelfBrowseMode) -> Void)?
    var renderingMode: SurfaceRenderingMode = .normal {
        didSet {
            guard oldValue != renderingMode else { return }
            pendingChange?.cancel(); pendingChange = nil
            update(animated:false)
        }
    }
    static func backgroundColor(dark:Bool) -> NSColor {
        NSColor.black.withAlphaComponent(dark ? 0.20 : 0.055)
    }
    override var isFlipped: Bool { true }
    override init(frame:NSRect) {
        foreground = ShelfModeHost(rootView:ShelfModeContent(state:state))
        super.init(frame:frame); wantsLayer = true; clipsToBounds = false
        setAccessibilityElement(false)
        for view in [trackOptics,selectionOptics,foreground] { addSubview(view) }
        foreground.sizingOptions = []
        state.choose = { [weak self] in self?.choose($0) }
        update(animated:false)
    }
    required init?(coder:NSCoder) { fatalError() }
    func choose(_ value:ShelfBrowseMode) {
        pendingChange?.cancel()
        let change = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingChange = nil
            self.changed?(value)
        }
        pendingChange = change
        // Complete button tracking before the controller replaces its content.
        RunLoop.main.perform(inModes:[.default]) { change.perform() }
    }
    func select(_ value:ShelfBrowseMode, animated:Bool = true) {
        guard mode != value else { return }
        pendingChange?.cancel(); pendingChange = nil
        mode = value; update(animated:animated)
    }
    override func layout() { super.layout(); update(animated:false) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); update(animated:false) }
    func frame(for value:ShelfBrowseMode) -> CGRect {
        let index = ShelfBrowseMode.allCases.firstIndex(of:value)!
        let width = max(0,(bounds.width-8)/3)
        return CGRect(x:4+CGFloat(index)*width,y:4,width:width,height:max(0,bounds.height-8))
    }
    private func update(animated:Bool, fromPosition:CGPoint? = nil) {
        let glass = renderingMode.resolved == .liquidGlass
        foreground.frame = bounds
        let value = ShelfModeState.Presentation(mode:mode,size:bounds.size,glass:glass)
        if state.presentation != value {
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) { state.presentation = value }
        }
        guard opticalSourceFrames == nil else { return }
        trackOptics.present(CGPath(roundedRect:bounds,cornerWidth:bounds.height/2,cornerHeight:bounds.height/2,transform:nil),glass:glass)
        let face = frame(for:mode)
        let previous = fromPosition ?? plate.presentation()?.position ?? plate.position
        let moved = selectionOptics.faceFrame != face
        CATransaction.begin(); CATransaction.setDisableActions(true)
        selectionOptics.present(CGPath(roundedRect:face,cornerWidth:face.height/2,cornerHeight:face.height/2,transform:nil),glass:glass)
        CATransaction.commit()
        if moved && animated {
            let motion = CABasicAnimation(keyPath:"position")
            motion.fromValue = NSValue(point:previous); motion.toValue = NSValue(point:plate.position)
            motion.duration = ShelfInteractionMotion.reduced ? 0.10 : 0.24
            motion.timingFunction = CAMediaTimingFunction(controlPoints:0.2,0.8,0.2,1)
            plate.add(motion,forKey:"shelf-position")
        } else if moved { plate.removeAnimation(forKey:"shelf-position") }
    }
    func beginOpticalPlayback() -> [ShelfControlPlate] {
        selectionOptics.freezePosition()
        let optics = [trackOptics,selectionOptics]
        opticalSourceFrames = optics.map(\.faceFrame)
        return optics
    }
    func endOpticalPlayback() {
        guard let sources = opticalSourceFrames else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (optical,source) in zip([trackOptics,selectionOptics],sources) {
            addSubview(optical,positioned:.below,relativeTo:foreground)
            optical.appearance = nil
            optical.present(CGPath(roundedRect:source,cornerWidth:source.height/2,cornerHeight:source.height/2,transform:nil),glass:renderingMode.resolved == .liquidGlass)
        }
        opticalSourceFrames = nil
        let sourcePosition = plate.position
        CATransaction.commit()
        // A presentation layer can still describe the former Genie parent
        // until commit. Resume from the restored picker-local model position.
        update(animated:true,fromPosition:sourcePosition)
    }
}
