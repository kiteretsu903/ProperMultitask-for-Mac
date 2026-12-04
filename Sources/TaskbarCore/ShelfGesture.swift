import Foundation

/// Scroll-event time and raw input are independent of delivery latency and visual bounds.
public struct ShelfGestureInput: Sendable {
    public enum Axis: Sendable { case pending, horizontal, vertical }
    public private(set) var axis: Axis = .pending
    public private(set) var wasLimited = false
    private var travelX = 0.0, travelY = 0.0, pendingX = 0.0
    /// Normal drags remain linear. Excess fast input is discarded, not queued.
    public static let maximumPagesPerSecond = 3.0
    private var lastInputTime: Double?
    private var rawPosition = 0.0
    private var samples: [(time: Double,position: Double)] = []
    public init(timestamp: Double) {
        if timestamp.isFinite { samples = [(timestamp,0)]; lastInputTime = timestamp-1.0/60 }
    }
    /// Returns page displacement; pending horizontal movement is applied once on lock.
    public mutating func update(dx: Double, dy: Double, width: Double, timestamp: Double) -> Double {
        guard dx.isFinite, dy.isFinite, width.isFinite, width > 0 else { return 0 }
        let elapsed: Double
        if timestamp.isFinite, let lastInputTime, timestamp >= lastInputTime {
            elapsed = min(1.0/30,timestamp-lastInputTime)
            self.lastInputTime = timestamp
        } else { elapsed = 0 }
        let limit = Self.maximumPagesPerSecond*elapsed
        var delta = 0.0
        if axis == .pending {
            travelX += abs(dx); travelY += abs(dy); pendingX += dx
            if travelX > 2 && travelX > travelY*1.2 { axis = .horizontal }
            else if travelY > 4 && travelY > travelX*1.2 { axis = .vertical }
            // Ambiguous diagonal scrolling stays pending, then yields to vertical.
            else if max(travelX,travelY) > 16 { axis = .vertical }
            if axis == .horizontal { delta = -pendingX/width; pendingX = 0 }
        } else if axis == .horizontal { delta = -dx/width }
        let accepted = min(limit,max(-limit,delta))
        if limit > 0 && abs(delta) > limit { wasLimited = true }
        // Estimate release speed from accepted input, before the visual page-edge clamp.
        // Discarded overshoot must not overwhelm the next reversal's velocity estimate.
        rawPosition += accepted
        sample(timestamp)
        return accepted
    }
    private mutating func sample(_ timestamp: Double) {
        guard timestamp.isFinite else { return }
        if let last = samples.last {
            // Duplicate/coalesced timestamps retain displacement without inventing speed.
            guard timestamp > last.time else { return }
            if timestamp-last.time > 0.08 { samples.removeAll(keepingCapacity: true) }
        }
        samples.append((timestamp,rawPosition))
        samples.removeAll { timestamp-$0.time > 0.08 }
        if samples.count > 32 { samples.removeFirst(samples.count-32) }
    }
    public mutating func releaseVelocity(timestamp: Double) -> Double {
        guard axis == .horizontal, timestamp.isFinite else { return 0 }
        sample(timestamp)
        guard let first = samples.first, let last = samples.last,
              timestamp >= last.time, timestamp-last.time <= 0.08,
              last.time-first.time >= 0.005 else { return 0 }
        let velocity = (last.position-first.position)/(last.time-first.time)
        return min(Self.maximumPagesPerSecond,max(-Self.maximumPagesPerSecond,velocity))
    }
}

/// A short same-direction continuation from a settling page into direct input.
public struct ShelfSwipeCarry {
    private static let duration = 0.055
    private let speed: Double
    private let direction: Double
    private let started: Double
    private var lastEvent: Double
    private var remaining: Double

    public init?(motion: ShelfPageMotion, firstDelta: Double, timestamp: Double) {
        let room = motion.target-motion.position
        guard motion.velocity*firstDelta > 0, room*firstDelta > 0, timestamp.isFinite else { return nil }
        speed = abs(motion.velocity); direction = firstDelta > 0 ? 1 : -1
        started = timestamp; lastEvent = timestamp
        remaining = min(abs(room),0.12)
    }

    public mutating func advance(delta: Double,timestamp: Double) -> Double {
        guard remaining > 0, timestamp.isFinite, timestamp > lastEvent else { return 0 }
        let interval = timestamp-lastEvent
        guard delta*direction > 0, interval <= 0.032 else { remaining = 0; return 0 }
        let from = min(Self.duration,lastEvent-started)
        let to = min(Self.duration,timestamp-started)
        lastEvent = timestamp
        let weight = 1-(from+to)/(2*Self.duration)
        let distance = min(remaining,max(0,speed-abs(delta)/interval)*(to-from)*weight)
        remaining -= distance
        return direction*distance
    }
}

/// A conventional wheel pages vertically or horizontally. One notch responds
/// immediately, including consecutive notches during an unfinished animation.
public struct ShelfWheelInput: Sendable {
    private var sum = 0.0
    private var lastEvent: Double?
    public init() {}
    public mutating func update(dx: Double, dy: Double, timestamp: Double) -> Int? {
        guard dx.isFinite, dy.isFinite, timestamp.isFinite else { return nil }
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
    public static func step(distance:Double, velocity:Double, allowShortFlick:Bool = false) -> Int {
        let speed = velocity.isFinite ? min(6,max(-6,velocity)) : 0
        let reversing = distance*speed < 0 && abs(speed) >= 0.35
        let projected = distance+speed*0.12
        guard !reversing, (allowShortFlick || abs(distance) >= 0.018),
              abs(projected) >= 0.0972, projected*distance > 0 else { return 0 }
        return distance > 0 ? 1 : -1
    }
}
