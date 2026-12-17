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
        // Keep the current neighbor pages alive through takeover. Narrowing
        // this to just the travel range evicts a page that direct input may
        // immediately need again, moving expensive host creation into the event.
        let prepared = canvas.content.preparedIndices.map { layout.geometry.page(for:$0) }
        let retainedMinimum = min(minimum,prepared.min() ?? minimum)
        let retainedMaximum = max(maximum,prepared.max() ?? maximum)
        layout.preparedPageRange = retainedMinimum...max(retainedMinimum,retainedMaximum)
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
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.finish() }
        }
        layer.add(animation,forKey:Self.key)
        CATransaction.commit()
    }
    private func motion(at hostTime: TimeInterval) -> ShelfPageMotion {
        timeline.motion(at:hostTime-started)
    }
    var current: ShelfPageMotion {
        guard !finished else { return states.last! }
        let now = CACurrentMediaTime()
        let committed = now-started >= 1.0/120
        var result = motion(at:max(started,now))
        // Presentation is authoritative when the main thread is delayed.
        if committed, let layer = clip.layer?.presentation() {
            result.position = Double(layer.bounds.minX/layout.geometry.width)
        }
        result.position = min(Double(max(0,canvas.pages-1)),max(0,result.position))
        return result
    }
    @discardableResult func cancel() -> ShelfPageMotion {
        let result = current
        stop(at:result.position)
        return result
    }
    func takeOver() -> ShelfPageMotion {
        guard !finished else { return states.last! }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // Keep playback live while AppKit prepares the visible pages.
        canvas.setOffset(current.position)
        canvas.content.layoutSubtreeIfNeeded()
        var result = current
        finished = true; completion = nil
        // Bridge the next compositor submission without advancing past the target.
        let screen = canvas.window?.screen
        let interval = screen.map { $0.minimumRefreshInterval > 0 ? $0.minimumRefreshInterval : $0.displayUpdateGranularity } ?? 0
        let frameInterval = interval > 0 ? interval : 1.0/60
        let submissionAllowance = min(0.002,frameInterval/4)
        let lead = frameInterval+submissionAllowance
        let target = states.last!.target
        let remaining = target-result.position
        if result.velocity*remaining > 0 {
            let step = result.velocity*lead
            result.position = abs(step) >= abs(remaining) ? target : result.position+step
        }
        result.position = min(Double(max(0,canvas.pages-1)),max(0,result.position))
        clip.layer!.removeAnimation(forKey:Self.key)
        canvas.setOffset(result.position)
        CATransaction.commit()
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
        clip.layer!.removeAnimation(forKey:Self.key)
        canvas.setOffset(position)
        layout.preparedPageRange = nil
        canvas.content.layoutSubtreeIfNeeded()
        CATransaction.commit()
    }
}
