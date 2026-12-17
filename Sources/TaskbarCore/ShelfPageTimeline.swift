import Foundation

/// Prepared spring samples shared by native and hosted page renderers. Reading
/// the timeline does no layout and does not depend on a display-link callback.
public struct ShelfPageTimeline: Sendable {
    public static let step = 1.0/240
    public let states: [ShelfPageMotion]
    public let maximumOffset: Double
    public var duration: TimeInterval { Double(states.count-1)*Self.step }
    public init(motion: ShelfPageMotion, maximumOffset: Double) {
        self.maximumOffset = maximumOffset
        var state = motion, samples = [motion]
        for _ in 0..<480 {
            state.advance(seconds:Self.step); samples.append(state)
            if state.settled { break }
        }
        state.position = state.target; state.velocity = 0
        samples[samples.count-1] = state
        states = samples
    }
    public func displayedPosition(_ position: Double) -> Double {
        let minimum = states[0].bounds?.lowerBound ?? 0
        return min(maximumOffset,max(min(0,minimum),position))
    }
    public func motion(at elapsed: TimeInterval) -> ShelfPageMotion {
        let sample = min(Double(states.count-1),max(0,elapsed/Self.step))
        let index = min(states.count-2,Int(sample)), fraction = sample-Double(index)
        let a = states[index], b = states[index+1]
        let from = displayedPosition(a.position), to = displayedPosition(b.position)
        var result = a
        result.position = from+(to-from)*fraction
        if from == a.position && to == b.position {
            result.velocity += (b.velocity-a.velocity)*fraction
        } else {
            result.velocity = (to-from)/Self.step
        }
        return result
    }
}
