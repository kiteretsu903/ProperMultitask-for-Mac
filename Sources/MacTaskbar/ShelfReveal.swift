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
    // Cubic-bezier(.16, 1, .3, 1): decisive departure, long gentle landing, no overshoot.
    static func ease(_ fraction: Double) -> Double {
        let x = min(1,max(0,fraction))
        if x == 0 || x == 1 { return x }
        var low = 0.0, high = 1.0
        for _ in 0..<18 {
            let t = (low+high)/2, u = 1-t
            let sample = 3*u*u*t*0.16+3*u*t*t*0.3+t*t*t
            if sample < x { low = t } else { high = t }
        }
        return 1-pow(1-(low+high)/2,3)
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
