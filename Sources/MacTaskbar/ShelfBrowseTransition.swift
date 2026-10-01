import AppKit

/// Retain the outgoing collection's visible native cells instead of flattening Glass.
/// Only content moves; the panel material and segmented control stay live.
@MainActor final class ShelfBrowseTransition {
    static let animationKey = "shelf-browse-transition"
    static let duration: TimeInterval = 0.24
    private weak var canvas: ShelfCanvas?
    private(set) var retiring: [NSView] = []
    private var incoming: [NSView] = []
    private var completion: DispatchWorkItem?
    private var retiredTiles: [ObjectIdentifier:[ShelfTile]] = [:]
    init(canvas: ShelfCanvas) { self.canvas = canvas }

    func perform(to mode: ShelfBrowseMode, reduced: Bool, update: () -> Void) {
        guard let canvas else { update(); return }
        completion?.cancel(); completion = nil
        let direction: CGFloat = (ShelfBrowseMode.allCases.firstIndex(of:mode) ?? 0) >
            (ShelfBrowseMode.allCases.firstIndex(of:canvas.browseMode) ?? 0) ? -1 : 1
        let oldCollection = canvas.collection
        let viewport = canvas.convert(canvas.scroll.contentView.bounds,from:canvas.scroll.contentView)
        let oldPose = canvas.scroll.layer?.presentation() ?? canvas.scroll.layer
        let opacity = oldPose?.opacity ?? 1
        let translation = oldPose?.transform.m41 ?? 0
        let plane = ShelfBrowsePlane(frame:canvas.bounds)
        plane.wantsLayer = true
        let clip = ShelfBrowsePlane(frame:viewport)
        clip.wantsLayer = true; clip.clipsToBounds = true
        var cells: [(NSView,NSRect)] = []
        // Index and page dots are ordinary artwork; folder materials remain
        // native inside the retained collection below.
        if !reduced {
            for item in oldCollection.visibleItems() {
                let tile = item.view
                let frame = canvas.convert(tile.bounds,from:tile).offsetBy(dx:-viewport.minX,dy:-viewport.minY)
                // Detach ownership before replacing the projection. Collection
                // recycling can then mutate only its discarded placeholder view.
                item.view = NSView(frame:tile.frame)
                cells.append((tile,frame))
            }
            plane.addSubview(clip)
            for view in canvas.browseMotionViews where view !== canvas.scroll && !view.isHidden {
                guard let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { continue }
                view.cacheDisplay(in:view.bounds,to:rep)
                let image = NSImage(size:view.bounds.size); image.addRepresentation(rep)
                let copy = NSImageView(frame:canvas.convert(view.bounds,from:view))
                copy.image = image; copy.imageScaling = .scaleAxesIndependently
                copy.wantsLayer = true; copy.layer?.contentsFormat = .RGBA8Uint
                if #available(macOS 26.0, *) { copy.layer?.preferredDynamicRange = .standard }
                plane.addSubview(copy)
            }
        }
        let previous = retiring.map { view in
            (view,view.layer?.presentation()?.opacity ?? 1,view.layer?.presentation()?.transform.m41 ?? 0)
        }
        for view in incoming { view.layer?.removeAnimation(forKey:Self.animationKey) }
        incoming.removeAll()
        if reduced {
            retiring.forEach(recycle); retiring.removeAll()
        }
        update()
        guard canvas.window != nil else { cancel(); return }
        if !reduced, oldCollection !== canvas.collection {
            // The obsolete collection removes its old section backing during
            // projection replacement. Attach retained views only after that teardown.
            for (tile,frame) in cells { clip.addSubview(tile); tile.frame = frame }
            plane.setAccessibilityElement(false); plane.setAccessibilityHidden(true)
            canvas.addSubview(plane,positioned:.above,relativeTo:canvas.rootBackdrop)
            retiring.append(plane)
            retiredTiles[ObjectIdentifier(plane)] = cells.compactMap { $0.0 as? ShelfTile }
        }
        // Bound retained collections during rapid repeated input. Remove the
        // faintest old plane first so the dominant visible pose is preserved.
        if retiring.count > 3, let faintest = previous.min(by:{ $0.1 < $1.1 })?.0 {
            recycle(faintest); retiring.removeAll { $0 === faintest }
        }
        let duration = reduced ? 0.10 : Self.duration
        for (view,alpha,x) in previous where retiring.contains(where:{ $0 === view }) {
            animate(view,fromAlpha:alpha,toAlpha:0,fromX:x,toX:x+direction*18,duration:duration)
        }
        if retiring.contains(where:{ $0 === plane }) {
            animate(plane,fromAlpha:opacity,toAlpha:0,fromX:translation,toX:translation+direction*18,duration:duration)
        }
        incoming = canvas.browseMotionViews.filter { !$0.isHidden }
        for view in incoming {
            animate(view,fromAlpha:reduced ? 0.5 : 0,toAlpha:1,fromX:reduced ? 0 : -direction*18,toX:0,duration:duration)
        }
        let end = DispatchWorkItem { [weak self] in self?.cancel() }
        completion = end; DispatchQueue.main.asyncAfter(deadline:.now()+duration,execute:end)
    }

    private func animate(_ view: NSView, fromAlpha: Float, toAlpha: Float,
                         fromX: CGFloat, toX: CGFloat, duration: TimeInterval) {
        view.wantsLayer = true
        let fade = CABasicAnimation(keyPath:"opacity")
        fade.fromValue = fromAlpha; fade.toValue = toAlpha
        let slide = CABasicAnimation(keyPath:"transform.translation.x")
        slide.fromValue = fromX; slide.toValue = toX
        let group = CAAnimationGroup(); group.animations = [fade,slide]
        group.duration = duration; group.fillMode = .both; group.isRemovedOnCompletion = false
        group.timingFunction = CAMediaTimingFunction(controlPoints:0.2,0.8,0.2,1)
        view.layer?.add(group,forKey:Self.animationKey)
    }
    func cancel() {
        completion?.cancel(); completion = nil
        retiring.forEach(recycle); retiring.removeAll()
        incoming.forEach { $0.layer?.removeAnimation(forKey:Self.animationKey) }; incoming.removeAll()
    }
    private func recycle(_ plane: NSView) {
        // Only reuse cells after their outgoing animation stops. Taking cells
        // from a still-visible plane would tear interrupted reversals apart.
        retiredTiles.removeValue(forKey:ObjectIdentifier(plane))?.forEach { canvas?.cacheBrowseTile($0) }
        plane.removeFromSuperview()
    }
}

private final class ShelfBrowsePlane: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
