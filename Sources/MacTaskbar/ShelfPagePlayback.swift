import AppKit
import TaskbarCore

/// Autonomous settling only. Direct touch deltas continue to use setOffset.
/// Prepare the existing analytic spring once; CA owns all intermediate frames.
@MainActor final class ShelfPagePlayback {
    static let key = "shelf-page-settle"
    private let canvas: ShelfCanvas
    private let clip: NSClipView
    private let layout: ShelfPageLayout
    private let maximumOffset: Double
    private let states: [ShelfPageMotion]
    private let step = 1.0/240
    private var started: TimeInterval = 0
    private var finished = false
    private var completion: (() -> Void)?
    let duration: TimeInterval
    init(canvas: ShelfCanvas, motion: ShelfPageMotion, completion: @escaping () -> Void) {
        self.canvas = canvas; clip = canvas.scroll.contentView; layout = canvas.pageLayout
        maximumOffset = Double(max(0,canvas.pages-1))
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
        animation.values = samples.map { displayedPosition($0.position)*Double(layout.width) }
        animation.keyTimes = samples.indices.map { NSNumber(value:Double($0)/Double(samples.count-1)) }
        animation.duration = duration; animation.calculationMode = .linear
        animation.timingFunction = CAMediaTimingFunction(name:.linear)
        started = CACurrentMediaTime()
        if let layer = clip.layer { animation.beginTime = layer.convertTime(started,from:nil) }
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.finish() }
        }
        clip.layer?.add(animation,forKey:Self.key)
        CATransaction.commit()
    }
    private func displayedPosition(_ position: Double) -> Double {
        min(maximumOffset,max(0,position))
    }
    private func motion(at hostTime: TimeInterval) -> ShelfPageMotion {
        let sample = min(Double(states.count-1),max(0,(hostTime-started)/step))
        let index = min(states.count-2,Int(sample)), fraction = sample-Double(index)
        let a = states[index], b = states[index+1]
        let from = displayedPosition(a.position), to = displayedPosition(b.position)
        var result = a
        result.position = from+(to-from)*fraction
        if from == a.position && to == b.position {
            result.velocity += (b.velocity-a.velocity)*fraction
        } else {
            // The compositor interpolates the clamped keyframes. At a pinned
            // edge its velocity is zero, even if the spring is still moving.
            result.velocity = (to-from)/step
        }
        return result
    }
    var current: ShelfPageMotion {
        guard !finished else { return states.last! }
        var result = motion(at:CACurrentMediaTime())
        // Presentation is authoritative when the main thread is delayed.
        if let layer = clip.layer?.presentation() {
            result.position = Double(layer.bounds.minX/layout.width)
        } else { result.position = states.first!.position }
        result.position = min(Double(canvas.pages-1),max(0,result.position))
        return result
    }
    @discardableResult func cancel() -> ShelfPageMotion {
        let result = current
        stop(at:result.position)
        return result
    }
    func takeOver(scrollingBy delta: Double) -> ShelfPageMotion {
        guard !finished else { return states.last! }
        finished = true; completion = nil
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // Leave the settle on the layer while AppKit prepares the viewport.
        // Layout can outlast a display frame, so sampling before it can rewind.
        canvas.setOffset(motion(at:CACurrentMediaTime()).position+delta)
        layout.preparedPageRange = nil; layout.invalidateLayout()
        canvas.collection.layoutSubtreeIfNeeded()
        // The renderer may already have submitted another frame. Match the
        // running timeline when the replacement can reach the compositor.
        let screen = canvas.window?.screen
        let minimumInterval = screen?.minimumRefreshInterval ?? 0
        let interval = minimumInterval > 0 ? minimumInterval : screen?.displayUpdateGranularity ?? 0
        let frameInterval = interval.isFinite && interval > 0 ? interval : 1.0/60
        // Allow for the layout and transaction submission before that frame.
        let submissionAllowance = min(0.002,frameInterval/4)
        let result = motion(at:CACurrentMediaTime()+frameInterval+submissionAllowance)
        clip.layer?.removeAnimation(forKey:Self.key)
        canvas.setOffset(result.position+delta)
        CATransaction.commit()
        CATransaction.flush()
        return result
    }
    private func stop(at position: Double) {
        guard !finished else { return }
        finished = true; completion = nil
        restore(at:position)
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
