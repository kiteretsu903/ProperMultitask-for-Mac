import AppKit

// One held mouse gesture owns the whole rail, including gaps between letters.
@MainActor final class ShelfLetterIndex: NSView {
    let letters = ShelfLibrary.letters
    private(set) var buttons: [NSButton] = []
    private(set) var available: Set<String> = []
    private(set) var currentLetter: String?
    private(set) var scrubbing = false
    private var gestureLetter: String?
    private var gestureOrigin = NSPoint.zero
    private var gestureDragged = false
    private var bubbleHide: DispatchWorkItem?
    private var feedbackGeneration = 0
    var jump: ((String) -> Void)?
    let markerSurface = MaterialSurface(frame:NSRect(x:0,y:0,width:22,height:19))
    let bubbleSurface = MaterialSurface(frame:NSRect(x:0,y:0,width:48,height:48))
    var marker: CALayer { markerSurface.layer! }
    var bubble: CALayer { bubbleSurface.layer! }
    let bubbleText = CATextLayer()
    var renderingMode: SurfaceRenderingMode = .normal {
        didSet { updateColors() }
    }
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame:frame); wantsLayer = true
        setAccessibilityElement(false)
        setAccessibilityLabel("Alphabet index")
        clipsToBounds = false
        for surface in [markerSurface,bubbleSurface] {
            surface.wantsLayer = true
            surface.setAccessibilityElement(false)
            addSubview(surface)
        }
        marker.cornerRadius = 8; marker.cornerCurve = .continuous
        bubble.cornerRadius = 13; bubble.cornerCurve = .continuous; bubble.opacity = 0
        bubbleText.fontSize = 24; bubbleText.alignmentMode = .center
        bubbleText.font = NSFont.systemFont(ofSize:24,weight:.medium)
        let text = NSView(frame:NSRect(x:0,y:0,width:48,height:48))
        text.wantsLayer = true; text.setAccessibilityElement(false)
        text.layer?.addSublayer(bubbleText); bubbleSurface.addContent(text)
        for letter in letters {
            let button = ShelfIndexLetter(title:letter,target:self,action:#selector(pressed(_:)))
            button.owner = self; button.isBordered = false
            button.font = .systemFont(ofSize:12,weight:.medium)
            button.setAccessibilityIdentifier("shelf-index-"+letter)
            button.setAccessibilityLabel("Jump to "+letter)
            buttons.append(button); addSubview(button)
        }
        updateColors()
    }
    required init?(coder:NSCoder) { fatalError() }
    func configure(available: Set<String>) {
        guard self.available != available else { return }
        self.available = available
        if let currentLetter, !available.contains(currentLetter) { self.currentLetter = nil }
        for button in buttons { button.isEnabled = available.contains(button.title) }
        if available.isEmpty { endScrubbing(animated:false) }
        updateMarker(animated:false)
    }
    override func mouseDown(with event:NSEvent) { beginScrubbing(at:convert(event.locationInWindow,from:nil)) }
    override func mouseDragged(with event:NSEvent) { continueScrubbing(at:convert(event.locationInWindow,from:nil)) }
    override func mouseUp(with event:NSEvent) { endScrubbing() }
    override func layout() {
        super.layout()
        let height = bounds.height/CGFloat(letters.count)
        for (index,button) in buttons.enumerated() {
            button.frame = NSRect(x:0,y:CGFloat(index)*height,width:bounds.width,height:height)
        }
        updateMarker(animated:false)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { endScrubbing(animated:false) }
        bubbleText.contentsScale = window?.backingScaleFactor ?? 2
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateColors() }
    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let glass = renderingMode.resolved == .liquidGlass
            for surface in [markerSurface,bubbleSurface] {
                surface.renderingMode = renderingMode
                surface.setBackdropVisible(glass)
            }
            markerSurface.tintColor = glass ? .clear : NSColor.labelColor.withAlphaComponent(0.15)
            bubbleSurface.tintColor = glass ? .clear : NSColor.controlBackgroundColor
            markerSurface.setShape(radius:8)
            bubbleSurface.setShape(radius:13)
            bubbleText.foregroundColor = NSColor.labelColor.cgColor
            for button in buttons {
                button.contentTintColor = button.title == currentLetter ? .labelColor : .secondaryLabelColor
            }
        }
    }
    func setCurrent(_ letter: String, animated: Bool = true) {
        guard available.contains(letter), !scrubbing, currentLetter != letter else { return }
        currentLetter = letter; updateMarker(animated:animated)
    }
    // Empty sections never get launched or materialized; slide to the nearest
    // available letter, including the numeric/symbol section at the bottom.
    func letter(at point: NSPoint) -> String? {
        guard bounds.height > 0, !available.isEmpty else { return nil }
        let row = min(letters.count-1,max(0,Int(point.y/bounds.height*CGFloat(letters.count))))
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
    @objc private func pressed(_ sender:NSButton) {
        guard available.contains(sender.title) else { return }
        cancelBubbleHide()
        jump?(sender.title); setCurrent(sender.title)
        setBubbleVisible(true); lingerBubble()
    }
    private func cancelBubbleHide() {
        feedbackGeneration += 1; bubbleHide?.cancel(); bubbleHide = nil
    }
    private func lingerBubble() {
        let generation = feedbackGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.feedbackGeneration == generation, !self.scrubbing else { return }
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
        bubble.add(motion,forKey:"index-bubble")
    }
    private func updateMarker(animated:Bool) {
        guard let currentLetter, let i = letters.firstIndex(of:currentLetter) else { marker.isHidden = true; return }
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
        bubbleText.frame = CGRect(x:0,y:8,width:48,height:32); bubbleText.string = currentLetter
        CATransaction.commit(); updateColors()
        guard animated, !ShelfInteractionMotion.reduced else { return }
        for (layer,old) in [(marker,oldMarker),(bubble,oldBubble)] {
            let motion = CABasicAnimation(keyPath:"position")
            motion.fromValue = NSValue(point:old); motion.toValue = NSValue(point:layer.position)
            motion.duration = 0.12; motion.timingFunction = CAMediaTimingFunction(controlPoints:0.2,0.8,0.2,1)
            layer.add(motion,forKey:"index-position")
        }
    }
}

@MainActor private final class ShelfIndexLetter: NSButton {
    weak var owner: ShelfLetterIndex?
    override func mouseDown(with event:NSEvent) { guard isEnabled, let owner else { return }; owner.beginScrubbing(at:owner.convert(event.locationInWindow,from:nil)) }
    override func mouseDragged(with event:NSEvent) { guard let owner else { return }; owner.continueScrubbing(at:owner.convert(event.locationInWindow,from:nil)) }
    override func mouseUp(with event:NSEvent) { owner?.endScrubbing() }
}
