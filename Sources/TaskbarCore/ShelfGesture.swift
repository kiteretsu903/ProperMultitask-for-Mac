import Foundation

/// Scroll-event time and raw input are independent of delivery latency and visual bounds.
public struct ShelfGestureInput: Sendable {
    public enum Axis: Sendable { case pending, horizontal, vertical }
    public private(set) var axis: Axis = .pending
    private var travelX = 0.0, travelY = 0.0, pendingX = 0.0
    public static let maximumPagesPerSecond = 3.0
    public private(set) var rawPosition = 0.0
    private var samples: [(time: Double,position: Double)] = []
    private var handoff: (velocity: Double, start: Double, last: Double, room: Double, lead: Double)?
    public init(timestamp: Double) {
        // Keep the start anchor separate from the coalescing slot for the began event.
        samples = [(timestamp,0),(timestamp,0)]
    }
    // The first delta has already followed the finger exactly. Only further
    // movement in the same direction can spend the small remaining lead.
    public mutating func continuePaging(from motion: ShelfPageMotion, delta: Double, timestamp: Double) {
        let room = motion.target-motion.position-delta
        guard delta*motion.velocity > 0, delta*room > 0 else { return }
        handoff = (motion.velocity,timestamp,timestamp,abs(room),0)
    }
    /// Returns page displacement; pending horizontal movement is applied once on lock.
    public mutating func update(dx: Double, dy: Double, width: Double, timestamp: Double) -> Double {
        guard width > 0 else { return 0 }
        var delta = 0.0
        if axis == .pending {
            travelX += abs(dx); travelY += abs(dy); pendingX += dx
            if travelX > 2 && travelX > travelY*1.2 { axis = .horizontal }
            else if travelY > 4 && travelY > travelX*1.2 { axis = .vertical }
            // Ambiguous diagonal scrolling stays pending, then yields to vertical.
            else if max(travelX,travelY) > 16 { axis = .vertical }
            if axis == .horizontal { delta = -pendingX/width; pendingX = 0 }
        } else if axis == .horizontal { delta = -dx/width }
        rawPosition += delta
        sample(timestamp)
        guard let blend = handoff else { return delta }
        let elapsed = timestamp-blend.start, dt = timestamp-blend.last
        guard delta*blend.velocity > 0, dt > 0, dt < 0.025, elapsed < 0.045 else {
            handoff = nil
            return delta
        }
        let excess = max(0,abs(blend.velocity)*dt-abs(delta))
        let room = blend.room-abs(delta)
        let extra = min(room,0.012-blend.lead,min(abs(delta)*0.3,excess)*(1-elapsed/0.045))
        guard extra > 0 else { handoff = nil; return delta }
        handoff = (blend.velocity,blend.start,timestamp,room-extra,blend.lead+extra)
        return delta+(delta > 0 ? extra : -extra)
    }
    private mutating func sample(_ timestamp: Double) {
        if let last = samples.last {
            // Duplicate/coalesced timestamps retain displacement without inventing speed.
            if timestamp == last.time {
                samples[samples.count-1].position = rawPosition
                return
            }
            if timestamp < last.time { return }
            if timestamp-last.time > 0.08 { samples.removeAll(keepingCapacity: true) }
        }
        samples.append((timestamp,rawPosition))
        samples.removeAll { timestamp-$0.time > 0.08 }
        if samples.count > 32 { samples.removeFirst(samples.count-32) }
    }
    public mutating func releaseVelocity(timestamp: Double) -> Double {
        guard axis == .horizontal else { return 0 }
        sample(timestamp)
        guard let last = samples.last, timestamp >= last.time, timestamp-last.time <= 0.08 else { return 0 }
        let threshold = 0.008
        var first = samples.first!
        var minimumTime = 0.005
        // Work back from lift-off to the last turn, ignoring small changes of direction.
        if let index = samples.lastIndex(where:{ abs(last.position-$0.position) >= threshold }) {
            let sign = last.position > samples[index].position ? 1.0 : -1.0
            var extremum = samples[index]
            for sample in samples[..<index].reversed() {
                let change = (sample.position-extremum.position)*sign
                if change >= threshold {
                    if last.time-extremum.time >= 0.004 {
                        first = extremum
                        minimumTime = 0.004
                    }
                    break
                }
                if change <= 0 { extremum = sample }
            }
        }
        guard last.time-first.time >= minimumTime else { return 0 }
        let velocity = (last.position-first.position)/(last.time-first.time)
        return min(Self.maximumPagesPerSecond,max(-Self.maximumPagesPerSecond,velocity))
    }
}

/// A conventional wheel pages vertically or horizontally. One notch responds
/// immediately, including consecutive notches during an unfinished animation.
public struct ShelfWheelInput: Sendable {
    private var sum = 0.0
    private var lastEvent: Double?
    public init() {}
    public mutating func update(dx: Double, dy: Double, timestamp: Double) -> Int? {
        if let lastEvent, timestamp-lastEvent > 0.22 { sum = 0 }
        lastEvent = timestamp
        let delta = -(abs(dx) > abs(dy) ? dx : dy)
        if delta*sum < 0 { sum = 0 }
        sum += delta
        guard abs(sum) >= 1 else { return nil }
        let result = sum > 0 ? 1 : -1
        sum = 0; return result
    }
}

/// The same release policy is used by internal paging and root mode gestures.
public enum ShelfSwipeDecision {
    static let projectionTime = 0.12
    static let threshold = 0.0972
    public static func step(distance:Double, velocity:Double) -> Int {
        let reversing = distance*velocity < 0 && abs(velocity) >= 0.35
        let projected = distance+velocity*projectionTime
        guard !reversing, abs(distance) >= 0.018,
              abs(projected) >= threshold, projected*distance > 0 else { return 0 }
        return distance > 0 ? 1 : -1
    }
}
