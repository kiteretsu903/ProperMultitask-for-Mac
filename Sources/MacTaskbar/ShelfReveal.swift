import AppKit

/// A uniform expansion: the grid keeps its final layout throughout the reveal.
enum ShelfReveal {
    static func frame(progress: Double, anchor: NSRect, destination: NSRect) -> NSRect {
        let p = min(1,max(0,progress))
        let seedScale = min(1,max(1,anchor.width)/max(1,destination.width))
        let scale = seedScale+(1-seedScale)*p
        let size = NSSize(width: destination.width*scale,height: destination.height*scale)
        let center = NSPoint(x: anchor.midX+(destination.midX-anchor.midX)*p,
                             y: anchor.midY+(destination.midY-anchor.midY)*p)
        return NSRect(x: center.x-size.width/2,y: center.y-size.height/2,width: size.width,height: size.height)
    }
    /// Critically damped, display-paced motion with continuous velocity on reversal.
    struct Motion {
        var position: Double
        var velocity: Double = 0
        let target: Double
        // Opening gets a longer landing; closing remains responsive.
        private var omega: Double { target == 1 ? 24 : 30 }
        mutating func advance(seconds: Double) {
            let time = max(0,seconds), displacement = position-target
            let coefficient = velocity+omega*displacement, decay = exp(-omega*time)
            position = target+(displacement+coefficient*time)*decay
            velocity = (velocity-omega*coefficient*time)*decay
            // Keep the rendered surface inside its fixed envelope on rapid reversals.
            if position < 0 || position > 1 {
                position = min(1,max(0,position)); velocity = 0
            }
        }
        var settled: Bool { abs(position-target) < 0.0005 && abs(velocity) < 0.01 }
    }
    static func opacity(progress: Double) -> Double {
        let t = min(1,max(0,progress/0.35))
        return t*t*(3-2*t)
    }
}

/// Transform the rendered tree without resizing AppKit controls or their field editor.
@MainActor final class ShelfRevealHost: NSView {
    let canvas: ShelfCanvas
    var logicalSize: NSSize
    init(canvas: ShelfCanvas) {
        self.canvas = canvas; logicalSize = canvas.bounds.size
        super.init(frame: canvas.frame); wantsLayer = true
        canvas.autoresizingMask = []; addSubview(canvas)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func resizeSubviews(withOldSize oldSize: NSSize) {}
    func present(_ frame: NSRect) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        canvas.frame = NSRect(origin: .zero,size: logicalSize)
        canvas.layer?.anchorPoint = .zero
        canvas.layer?.position = frame.origin
        canvas.layer?.setAffineTransform(CGAffineTransform(scaleX: frame.width/logicalSize.width,y: frame.height/logicalSize.height))
        CATransaction.commit()
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard canvas.layer?.affineTransform().isIdentity == true, canvas.layer?.position == .zero else { return nil }
        return super.hitTest(point)
    }
}
