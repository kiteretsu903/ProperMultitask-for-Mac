import AppKit
import TaskbarCore

/// Autonomous settling only. Direct touch deltas continue to use setOffset.
/// Prepare the existing analytic spring once; CA owns all intermediate frames.
@MainActor final class ShelfPagePlayback {
    static let key = "shelf-page-settle"
    private let canvas: ShelfCanvas
    private let clip: NSClipView
    private let layout: ShelfPageLayout
    private let states: [ShelfPageMotion]
    private let step = 1.0/240
    private var started: TimeInterval = 0
    private var finished = false
    private var completion: (() -> Void)?
    let duration: TimeInterval
    init(canvas: ShelfCanvas, motion: ShelfPageMotion, completion: @escaping () -> Void) {
        self.canvas = canvas; clip = canvas.scroll.contentView; layout = canvas.pageLayout
        self.completion = completion
        var state = motion, samples = [motion]
        for _ in 0..<480 {
            state.advance(seconds:step); samples.append(state)
            if state.settled { break }
        }
        state.position = state.target; state.velocity = 0
        samples[samples.count-1] = state
        states = samples; duration = Double(samples.count-1)*step
        let minimum = max(0,Int(floor(samples.map(\.position).min() ?? motion.position)))
        let maximum = min(canvas.pages-1,Int(ceil(samples.map(\.position).max() ?? motion.position)))
        layout.preparedPageRange = minimum...max(minimum,maximum)
        clip.wantsLayer = true
        CATransaction.begin(); CATransaction.setDisableActions(true)
        canvas.setOffset(state.target)
        layout.invalidateLayout(); canvas.collection.layoutSubtreeIfNeeded()
        let animation = CAKeyframeAnimation(keyPath:"bounds.origin.x")
        animation.values = samples.map { min(Double(canvas.pages-1),max(0,$0.position))*Double(layout.width) }
        animation.keyTimes = samples.indices.map { NSNumber(value:Double($0)/Double(samples.count-1)) }
        animation.duration = duration; animation.calculationMode = .linear
        animation.timingFunction = CAMediaTimingFunction(name:.linear)
        started = CACurrentMediaTime()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.finish() }
        }
        clip.layer?.add(animation,forKey:Self.key)
        CATransaction.commit()
    }
    var current: ShelfPageMotion {
        guard !finished else { return states.last! }
        let sample = min(Double(states.count-1),max(0,(CACurrentMediaTime()-started)/step))
        let index = min(states.count-2,Int(sample)), fraction = sample-Double(index)
        var result = states[index]
        result.velocity += (states[index+1].velocity-result.velocity)*fraction
        // Presentation is authoritative when the main thread is delayed.
        if let layer = clip.layer?.presentation() {
            result.position = Double(layer.bounds.minX/layout.width)
        } else { result.position = states.first!.position }
        result.position = min(Double(canvas.pages-1),max(0,result.position))
        return result
    }
    @discardableResult func cancel() -> ShelfPageMotion {
        let result = current
        guard !finished else { return result }
        finished = true; completion = nil
        restore(at:result.position)
        return result
    }
    private func finish() {
        guard !finished else { return }
        finished = true
        restore(at:states.last!.target)
        let done = completion; completion = nil; done?()
    }
    private func restore(at position: Double) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        clip.layer?.removeAnimation(forKey:Self.key)
        canvas.setOffset(position)
        layout.preparedPageRange = nil; layout.invalidateLayout()
        canvas.collection.layoutSubtreeIfNeeded()
        CATransaction.commit()
    }
}
