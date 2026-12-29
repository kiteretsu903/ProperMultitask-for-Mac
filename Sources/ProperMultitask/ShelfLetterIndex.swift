import AppKit
import SwiftUI
import TaskbarCore

@MainActor private final class ShelfIndexState: ObservableObject {
    struct Presentation: Equatable {
        var available: Set<String> = []
        var current: String?
        var size = CGSize.zero
    }
    @Published var presentation = Presentation()
    var choose: ((String) -> Void)?
}
@MainActor private struct ShelfIndexContent: View {
    @ObservedObject var state: ShelfIndexState
    var body: some View {
        let value = state.presentation
        VStack(spacing:0) {
            ForEach(ShelfLibrary.indexKeys,id:\.self) { key in
                let isMostUsed = key == ShelfLibrary.mostUsedSectionKey
                Button { state.choose?(key) } label: {
                    Group {
                        if isMostUsed {
                            Image(systemName:"star.fill").font(.system(size:10,weight:.semibold))
                        } else {
                            Text(key).font(.system(size:12,weight:.medium))
                        }
                    }
                    .foregroundStyle(key == value.current ? Color.primary : Color.secondary)
                    .frame(width:value.size.width,height:value.size.height/CGFloat(ShelfLibrary.indexKeys.count))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(!value.available.contains(key))
                .accessibilityIdentifier("shelf-index-"+key)
                .accessibilityLabel(L10n.fmt("Jump to %@", isMostUsed ? ShelfLibrary.mostUsedHeaderTitle : key))
                .accessibilityAddTraits(key == value.current ? .isSelected : [])
            }
        }.frame(width:value.size.width,height:value.size.height)
    }
}
@MainActor private struct ShelfIndexBubbleContent: View {
    @ObservedObject var state: ShelfIndexState
    var body: some View {
        Group {
            if state.presentation.current == ShelfLibrary.mostUsedSectionKey {
                Image(systemName:"star.fill").font(.system(size:20,weight:.medium))
            } else {
                Text(state.presentation.current ?? "").font(.system(size:24,weight:.medium))
            }
        }
        .frame(width:48,height:48).accessibilityHidden(true)
    }
}

// One held mouse gesture owns the whole rail, including gaps between letters.
@MainActor final class ShelfLetterIndex: NSView {
    let letters = ShelfLibrary.indexKeys
    private let state = ShelfIndexState()
    private let host: NSHostingView<ShelfIndexContent>
    private let bubbleHost: NSHostingView<ShelfIndexBubbleContent>
    private(set) var available: Set<String> = []
    private(set) var currentLetter: String?
    private(set) var scrubbing = false
    private var gestureLetter: String?
    private var gestureOrigin = NSPoint.zero
    private var gestureDragged = false
    private var bubbleHide: DispatchWorkItem?
    var jump: ((String) -> Void)?
    let markerSurface = MaterialSurface(frame:NSRect(x:0,y:0,width:22,height:19))
    let bubbleSurface = MaterialSurface(frame:NSRect(x:0,y:0,width:48,height:48))
    var marker: CALayer { markerSurface.layer! }
    var bubble: CALayer { bubbleSurface.layer! }
    var renderingMode: SurfaceRenderingMode = .normal {
        didSet { updateColors() }
    }
    var calibratedGlass = false {
        didSet {
            if oldValue != calibratedGlass { updateColors() }
        }
    }
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        host = NSHostingView(rootView:ShelfIndexContent(state:state))
        bubbleHost = NSHostingView(rootView:ShelfIndexBubbleContent(state:state))
        super.init(frame:frame); wantsLayer = true
        setAccessibilityElement(false)
        setAccessibilityLabel(L10n.tr("Alphabet index"))
        clipsToBounds = false
        for surface in [markerSurface,bubbleSurface] {
            surface.wantsLayer = true
            surface.setAccessibilityElement(false)
            addSubview(surface)
        }
        marker.cornerRadius = 8; marker.cornerCurve = .continuous
        bubble.cornerRadius = 13; bubble.cornerCurve = .continuous; bubble.opacity = 0
        host.sizingOptions = []; host.frame = bounds; host.autoresizingMask = [.width,.height]
        addSubview(host)
        bubbleHost.sizingOptions = []; bubbleHost.frame = NSRect(x:0,y:0,width:48,height:48)
        bubbleSurface.addContent(bubbleHost)
        state.choose = { [weak self] in self?.choose($0) }
        updateColors()
    }
    required init?(coder:NSCoder) { fatalError() }
    func configure(available: Set<String>) {
        guard self.available != available else { return }
        self.available = available
        if let currentLetter, !available.contains(currentLetter) { self.currentLetter = nil }
        if available.isEmpty { endScrubbing(animated:false) }
        updateMarker(animated:false)
    }
    // Pointer tracking belongs to this public adapter for the whole held drag;
    // SwiftUI buttons independently own keyboard and accessibility activation.
    override func hitTest(_ point:NSPoint) -> NSView? {
        let local = convert(point,from:superview)
        return !isHidden && bounds.contains(local) ? self : nil
    }
    override func accessibilityHitTest(_ point:NSPoint) -> Any? {
        host.accessibilityHitTest(point)
    }
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    override func mouseDown(with event:NSEvent) {
        let point = convert(event.locationInWindow,from:nil)
        guard let row = row(at:point), available.contains(letters[row]) else { return }
        beginScrubbing(at:point)
    }
    override func mouseDragged(with event:NSEvent) { continueScrubbing(at:convert(event.locationInWindow,from:nil)) }
    override func mouseUp(with event:NSEvent) { endScrubbing() }
    override func layout() {
        super.layout()
        host.frame = bounds
        updateMarker(animated:false)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { endScrubbing(animated:false) }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateColors() }
    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let glass = renderingMode.resolved == .liquidGlass
            for surface in [markerSurface,bubbleSurface] {
                surface.renderingMode = renderingMode
                surface.calibratedGlass = calibratedGlass
                surface.setBackdropVisible(glass)
            }
            markerSurface.tintColor = glass ? .clear : NSColor.labelColor.withAlphaComponent(0.15)
            bubbleSurface.tintColor = glass ? .clear : NSColor.controlBackgroundColor
            markerSurface.setShape(radius:8)
            bubbleSurface.setShape(radius:13)
        }
        publish()
    }
    private func publish() {
        let value = ShelfIndexState.Presentation(available:available,current:currentLetter,size:bounds.size)
        guard state.presentation != value else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { state.presentation = value }
    }
    func frame(for letter:String) -> CGRect {
        guard let index = letters.firstIndex(of:letter) else { return .zero }
        let height = bounds.height/CGFloat(letters.count)
        return CGRect(x:0,y:CGFloat(index)*height,width:bounds.width,height:height)
    }
    private func row(at point:NSPoint) -> Int? {
        guard bounds.height > 0 else { return nil }
        return min(letters.count-1,max(0,Int(point.y/bounds.height*CGFloat(letters.count))))
    }
    func setCurrent(_ letter: String, animated: Bool = true) {
        guard available.contains(letter), !scrubbing, currentLetter != letter else { return }
        currentLetter = letter; updateMarker(animated:animated)
    }
    // Empty sections never get launched or materialized; slide to the nearest
    // available letter, including the numeric/symbol section at the bottom.
    func letter(at point: NSPoint) -> String? {
        guard let row = row(at:point), !available.isEmpty else { return nil }
        return letters.enumerated().filter { available.contains($0.element) }
            .min { abs($0.offset-row) < abs($1.offset-row) }?.element
    }
    func beginScrubbing(at point:NSPoint) {
        guard !isHidden, !available.isEmpty else { return }
        cancelBubbleHide()
        scrubbing = true; gestureLetter = nil; gestureOrigin = point; gestureDragged = false
        continueScrubbing(at:point)
        setBubbleVisible(true)
    }
    func continueScrubbing(at point:NSPoint) {
        guard scrubbing else { return }
        if hypot(point.x-gestureOrigin.x,point.y-gestureOrigin.y) > 3 { gestureDragged = true }
        guard let letter = letter(at:point), letter != gestureLetter else { return }
        gestureLetter = letter
        jump?(letter)
        currentLetter = letter; updateMarker(animated:true)
    }
    func endScrubbing(animated:Bool = true) {
        let tapped = scrubbing && !gestureDragged
        scrubbing = false; gestureLetter = nil
        cancelBubbleHide()
        if animated && tapped { lingerBubble() }
        else { setBubbleVisible(false,animated:animated) }
    }
    func choose(_ letter:String) {
        guard available.contains(letter) else { return }
        cancelBubbleHide()
        jump?(letter); setCurrent(letter)
        setBubbleVisible(true); lingerBubble()
    }
    private func cancelBubbleHide() {
        bubbleHide?.cancel(); bubbleHide = nil
    }
    private func lingerBubble() {
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.scrubbing else { return }
            self.bubbleHide = nil; self.setBubbleVisible(false)
        }
        bubbleHide = work
        DispatchQueue.main.asyncAfter(deadline:.now()+0.6,execute:work)
    }
    private func setBubbleVisible(_ visible:Bool, animated:Bool = true) {
        let old = bubble.presentation()?.opacity ?? bubble.opacity
        CATransaction.begin(); CATransaction.setDisableActions(true); bubble.opacity = visible ? 1 : 0; CATransaction.commit()
        bubble.removeAnimation(forKey:"index-bubble")
        guard animated else { return }
        let motion = CABasicAnimation(keyPath:"opacity")
        motion.fromValue = old; motion.toValue = bubble.opacity
        motion.duration = ShelfInteractionMotion.reduced ? 0.08 : (visible ? 0.12 : 0.15)
        ShelfMotionRate.configure(motion)
        bubble.add(motion,forKey:"index-bubble")
    }
    private func updateMarker(animated:Bool) {
        guard let currentLetter, let i = letters.firstIndex(of:currentLetter) else { marker.isHidden = true; publish(); return }
        let height = bounds.height/CGFloat(letters.count)
        let center = CGPoint(x:bounds.midX,y:(CGFloat(i)+0.5)*height)
        let oldMarker = marker.presentation()?.position ?? marker.position
        let oldBubble = bubble.presentation()?.position ?? bubble.position
        CATransaction.begin(); CATransaction.setDisableActions(true)
        marker.isHidden = false
        let markerHeight = min(19,height)
        markerSurface.frame = NSRect(x:center.x-11,y:center.y-markerHeight/2,width:22,height:markerHeight)
        let bubbleY = min(max(24,center.y),max(24,bounds.height-24))
        bubbleSurface.frame = NSRect(x:-58,y:bubbleY-24,width:48,height:48)
        CATransaction.commit(); updateColors()
        guard animated, !ShelfInteractionMotion.reduced else { return }
        for (layer,old) in [(marker,oldMarker),(bubble,oldBubble)] {
            let motion = CABasicAnimation(keyPath:"position")
            motion.fromValue = NSValue(point:old); motion.toValue = NSValue(point:layer.position)
            motion.duration = 0.12; motion.timingFunction = CAMediaTimingFunction(controlPoints:0.2,0.8,0.2,1)
            ShelfMotionRate.configure(motion)
            layer.add(motion,forKey:"index-position")
        }
    }
}
