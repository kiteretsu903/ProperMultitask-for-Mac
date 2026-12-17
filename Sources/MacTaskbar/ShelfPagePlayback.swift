import AppKit
import TaskbarCore

/// Autonomous settling only. Direct touch deltas continue to use setOffset.
/// Prepare the existing analytic spring once; CA owns all intermediate frames.
@MainActor final class ShelfPagePlayback {
    static let key = "shelf-page-settle"
    private let canvas: ShelfCanvas
    private let clip: NSClipView
    private let layout: ShelfPageLayout
    private let timeline: ShelfPageTimeline
    private var states: [ShelfPageMotion] { timeline.states }
    private var started: TimeInterval = 0
    private final class PlaybackStart: NSObject, CAAnimationDelegate {
        private(set) var committed = false
        func animationDidStart(_ anim: CAAnimation) { committed = true }
    }
    private let playbackStart = PlaybackStart()
    private var finished = false
    private var completion: (() -> Void)?
    let duration: TimeInterval
    init(canvas: ShelfCanvas, motion: ShelfPageMotion, completion: @escaping () -> Void) {
        self.canvas = canvas; clip = canvas.scroll.contentView; layout = canvas.pageLayout
        timeline = ShelfPageTimeline(motion:motion,maximumOffset:Double(max(0,canvas.pages-1)))
        self.completion = completion
        duration = timeline.duration
        let samples = timeline.states
        let state = samples.last!
        let minimum = max(0,Int(floor(samples.map(\.position).min()!)))
        let maximum = min(canvas.pages-1,Int(ceil(samples.map(\.position).max()!)))
        layout.preparedPageRange = minimum...max(minimum,maximum)
        clip.wantsLayer = true
        CATransaction.begin(); CATransaction.setDisableActions(true)
        canvas.setOffset(state.target)
        canvas.content.layoutSubtreeIfNeeded()
        let animation = CAKeyframeAnimation(keyPath:"bounds.origin.x")
        animation.values = samples.map { timeline.displayedPosition($0.position)*Double(layout.geometry.width) }
        animation.keyTimes = samples.indices.map { NSNumber(value:Double($0)/Double(samples.count-1)) }
        animation.duration = duration; animation.calculationMode = .linear
        animation.timingFunction = CAMediaTimingFunction(name:.linear)
        ShelfMotionRate.configure(animation)
        started = CACurrentMediaTime()
        let layer = clip.layer!
        animation.beginTime = layer.convertTime(started,from:nil)
        animation.delegate = playbackStart
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.finish() }
        }
        layer.add(animation,forKey:Self.key)
        CATransaction.commit()
    }
    var current: ShelfPageMotion {
        guard !finished else { return states.last! }
        // The animation key can already be visible on a presentation layer
        // whose bounds still belong to the frame before the gesture.
        guard playbackStart.committed else {
            var initial = states[0]
            initial.velocity = 0
            return initial
        }
        var result = timeline.motion(at:CACurrentMediaTime()-started)
        if let layer = clip.layer?.presentation() {
            result.position = min(timeline.maximumOffset,max(0,Double(layer.bounds.minX/layout.geometry.width)))
        }
        return result
    }
    func cancel(retainingPath: Bool) -> ShelfPageMotion {
        let result = current
        guard !finished else { return result }
        finished = true; completion = nil
        restore(at:result.position,retainingPath:retainingPath)
        return result
    }
    private func finish() {
        guard !finished else { return }
        finished = true
        restore(at:states.last!.target,retainingPath:false)
        let done = completion; completion = nil; done?()
    }
    private func restore(at position: Double,retainingPath: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        clip.layer!.removeAnimation(forKey:Self.key)
        if !retainingPath { layout.preparedPageRange = nil }
        canvas.setOffset(position)
        CATransaction.commit()
    }
}
