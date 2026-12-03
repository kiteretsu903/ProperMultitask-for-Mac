import Foundation
import SwiftUI

/// Presentation-only kinematics. Recognition and commit thresholds keep their
/// original velocity channel. Positions here use the hardware sample clock.
struct ShelfPinchReleaseMotion: Equatable, Sendable {
    let velocity: Double
    let confidence: Double
    let braking: Double

    var crossingSpeed: Double {
        guard velocity.isFinite, confidence.isFinite, braking.isFinite else { return 0 }
        return ShelfGesturePlayback.maximumTrackingRate * tanh(max(0,velocity)/16)
            * min(1,max(0,confidence)) * min(1,max(0,braking))
    }
}

struct ShelfPinchMotionHistory {
    private struct Sample { let position: Double; let time: Double }
    private var samples: [Sample] = []

    mutating func observe(position: Double, time: Double) {
        guard position.isFinite, time.isFinite,
              samples.last.map({ time > $0.time }) ?? true else { return }
        samples.append(.init(position:position,time:time))
        samples.removeAll { time-$0.time > 0.12 }
        if samples.count > 24 { samples.removeFirst(samples.count-24) }
    }

    func release(at time: Double, inward: Bool) -> ShelfPinchReleaseMotion {
        guard let last = samples.last, time.isFinite, time >= last.time,
              samples.count >= 2 else { return .init(velocity:0,confidence:0,braking:0) }
        let intervals = zip(samples.dropFirst(),samples).map { $0.time-$1.time }.sorted()
        let cadence = intervals[intervals.count/2]
        guard time-last.time <= min(0.1,max(0.04,cadence*1.8)) else {
            return .init(velocity:0,confidence:0,braking:0)
        }
        let sign = inward ? -1.0 : 1.0
        let horizon = max(0.033,min(0.08,cadence*2.4))
        let recent = samples.filter { last.time-$0.time <= horizon }
        let earlier = samples.filter { last.time-$0.time >= horizon-cadence/2
            && last.time-$0.time <= horizon+max(0.05,cadence*2.4) }
        func estimate(_ points: [Sample]) -> (speed: Double, confidence: Double) {
            guard points.count >= 2 else { return (0,0) }
            var slopes: [Double] = []
            for i in 0..<(points.count-1) {
                for j in (i+1)..<points.count where points[j].time-points[i].time >= 0.007 {
                    slopes.append(sign*(points[j].position-points[i].position)/(points[j].time-points[i].time))
                }
            }
            guard !slopes.isEmpty else { return (0,0) }
            func median(_ values: [Double]) -> Double {
                let sorted = values.sorted(), middle = sorted.count/2
                return sorted.count.isMultiple(of:2) ? (sorted[middle-1]+sorted[middle])/2 : sorted[middle]
            }
            let speed = median(slopes), deviation = median(slopes.map { abs($0-speed) })
            let coverage = min(1,(points.last!.time-points.first!.time)/max(0.028,cadence*2))
            return (speed,coverage/(1+deviation/max(1,abs(speed))))
        }
        let end = estimate(recent), previous = estimate(earlier)
        let ratio = max(0,end.speed)/max(1,max(end.speed,previous.speed))
        let t = min(1,max(0,(ratio-0.25)/0.4))
        let brake = t*t*(3-2*t)
        // Invalid/unusually large estimates reduce confidence rather than
        // turning a noisy last frame into a maximum-strength flick.
        let quality = abs(end.speed) <= 40 ? end.confidence : 0
        return .init(velocity:end.speed,confidence:quality,braking:brake)
    }
}

/// Bounded-speed opening with continuous velocity at both ends. The end speed
/// is an allowance, never an extra impulse added to displayed momentum.
private struct ShelfGestureOpeningTravel {
    struct Segment {
        let from: Double; let to: Double; let duration: Double
        func distance(at time: Double) -> Double {
            let t = min(duration,max(0,time))
            guard duration > 0 else { return 0 }
            return (from+to)*t/2+(from-to)*duration*sin(.pi*t/duration)/(2 * .pi)
        }
        func speed(at time: Double) -> Double {
            to+(from-to)*(1+cos(.pi*min(duration,max(0,time))/duration))/2
        }
    }
    let from: Double
    let crossing: Double
    let segments: [Segment]
    var duration: Double { segments.reduce(0) { $0+$1.duration } }

    init(from: Double, velocity: Double, crossing: Double, lower: Double) {
        self.from = from
        let cap = ShelfGesturePlayback.maximumTrackingRate
        var q = from, v = velocity, pieces: [Segment] = []
        if v < 0 {
            let approachTravel = max(0.0005,(1-q)*0.25)
            let time = min(ShelfGestureTiming.fullTravelReference*5/24,
                           max(0,2*(q-lower)/(-v)),2*approachTravel/(-v))
            if time > 0 {
                let brake = Segment(from:v,to:0,duration:time)
                pieces.append(brake); q += brake.distance(at:time)
            }
            v = 0
        }
        let distance = max(0,1-q)
        // Once already near native size, a slow panel must not accelerate just
        // to satisfy a remembered hand speed. Fresh hidden reveals may build
        // speed as part of the ordinary opening below the old 92% origin.
        let end = min(crossing,q >= 0 ? max(0,v) : cap)
        self.crossing = end
        let up = v < cap-1e-8 ? ShelfGestureTiming.fullTravelReference*5/24 : 0.0
        let down = ShelfGestureTiming.fullTravelReference*11/24
        let rampDistance = (v+cap)*up/2+(cap+end)*down/2
        if distance >= rampDistance {
            if up > 0 { pieces.append(.init(from:v,to:cap,duration:up)) }
            let coast = (distance-rampDistance)/cap
            if coast > 0 { pieces.append(.init(from:cap,to:cap,duration:coast)) }
            pieces.append(.init(from:cap,to:end,duration:down))
        } else if distance > 0 {
            // A short remainder has no room for another speed-up. Preserve
            // entry speed and taper it; never reset it at 100%.
            let peak = min(cap,max(v,end,sqrt(distance*120)))
            let time = 2*distance/(v+2*peak+end)
            pieces.append(.init(from:v,to:peak,duration:time))
            pieces.append(.init(from:peak,to:end,duration:time))
        }
        segments = pieces
    }

    func pose(at time: Double) -> (position: Double, velocity: Double) {
        var position = from, remaining = max(0,time)
        for segment in segments {
            if remaining < segment.duration {
                return (position+segment.distance(at:remaining),segment.speed(at:remaining))
            }
            position += segment.distance(at:segment.duration); remaining -= segment.duration
        }
        return (1,crossing)
    }
}

/// A release has one stored crossing allowance and one continuous elastic
/// state. It never waits for a requested stretch position or solves for a peak.
struct ShelfGestureRelease {
    private static let returnSpring = Spring(duration:0.26,bounce:0.22)
    private static let outwardStiffness = 190.0
    static func crossingLimit(excursion: Double) -> Double {
        // The softest restoring force stores at least K*x²/2. Bound a new
        // crossing allowance by the real input's available excursion; damping
        // spends energy, so this is a ceiling and never a promised peak.
        sqrt(outwardStiffness)*max(0,excursion)
    }
    private var opening: ShelfGestureOpeningTravel?
    private var openingTime = 0.0
    private(set) var position: Double
    private(set) var velocity: Double
    private let limit: Double
    private var quietTime = 0.0
    private var rest: Rest?
    private var restTime = 0.0
    private var wallBrake: WallBrake?
    let velocityWasBounded: Bool
    var isElastic: Bool { opening == nil }
    let crossingSpeed: Double

    /// Exact tight-approach damping avoids a stiff RK stage crossing identity
    /// and creating a new opposite-side bounce. Entry pose and speed are exact.
    private struct Rest {
        let from: Double; let speed: Double; let frequency: Double
        init(position: Double, velocity: Double) {
            from = position-1; speed = velocity
            frequency = max(30,abs(velocity)/max(0.001,abs(position-1)))
        }
        func pose(at time: Double) -> (Double, Double) {
            let coefficient = speed+frequency*from, decay = exp(-frequency*time)
            return (1+(from+coefficient*time)*decay,(speed-frequency*coefficient*time)*decay)
        }
    }
    private struct WallBrake {
        let from: Double; let speed: Double; let duration: Double
        var elapsed = 0.0
        func pose() -> (Double,Double) {
            let t = min(duration,elapsed), phase = .pi*t/duration
            return (from+speed*(t+duration*sin(phase)/Double.pi)/2,speed*(1+cos(phase))/2)
        }
    }

    init(position: Double, velocity: Double, crossingSpeed: Double, limit: Double, lower: Double) {
        let cap = ShelfGesturePlayback.maximumTrackingRate
        let atWall = (position >= 1+limit/0.08 && velocity > 0) || (position <= lower && velocity < 0)
        let bounded = atWall ? 0 : min(cap,max(-cap,velocity))
        self.position = position; self.velocity = bounded; self.limit = limit/0.08
        velocityWasBounded = abs(bounded-velocity) > 1e-8
        if abs(position-1) <= 0.006, bounded <= 0 {
            rest = .init(position:position,velocity:bounded)
        } else if position < 1 {
            opening = .init(from:position,velocity:bounded,crossing:crossingSpeed,lower:lower)
        }
        self.crossingSpeed = opening?.crossing ?? 0
    }

    mutating func advance(seconds: Double) -> Bool {
        var remaining = seconds
        if rest != nil { return advanceRest(seconds:remaining) }
        consumeWallBrake(seconds:&remaining)
        if let opening {
            let used = min(remaining,max(0,opening.duration-openingTime))
            openingTime += used; remaining -= used
            let pose = opening.pose(at:openingTime)
            position = pose.position; velocity = pose.velocity
            if openingTime < opening.duration { return false }
            self.opening = nil
        }
        if opening == nil, position == 1, velocity == 0 { return true }
        // Small fixed upper step keeps the force field consistent at 30/60/120Hz.
        let count = max(1,Int(ceil(remaining*2400))), dt = remaining/Double(count)
        func acceleration(_ q: Double, _ v: Double) -> Double {
            let x = q-1
            // Soft near identity, progressively firmer around the daily3%
            // shoulder. Static and moving releases use the same restoring force.
            let shoulder = 0.03/0.08
            let returnFraction = min(1,max(0,-v/1.5))
            let restFraction = max(0,1-max(abs(x)/0.04,abs(v)/0.8))
            let blend = max(returnFraction,restFraction)
            let returning = blend*blend*(3-2*blend)
            let native = Self.returnSpring
            let stiffness = Self.outwardStiffness+(native.stiffness/native.mass-Self.outwardStiffness)*returning
                + 1400*pow(max(0,x-shoulder),2)
            let damping = 4+(native.damping/native.mass-4)*returning
            var force = -stiffness*x-damping*v
            let returnReference = ShelfGestureTiming.fullTravelReference*5/12
            if x > 0, v < -x/returnReference {
                // A fast incoming return must brake continuously before a
                // tiny remaining stretch flashes through native size. Unlike
                // the old spring's entry clamp, this preserves real velocity.
                let gain = min(1800,max(240,3*abs(v)/max(x,0.001)))
                force = max(force,gain*(-x/returnReference-v))
            }
            let margin = max(0.001,limit-max(0,x))
            if v > 0, x > 0 {
                // Spend incoming kinetic energy before the hard envelope. This
                // is braking, not a pose or velocity clamp at the wall.
                force = min(force,-v*v/(2*margin))
            }
            let cap = ShelfGesturePlayback.maximumTrackingRate
            if force > 0, v >= 0 { force = min(force,180*max(0,cap-v)) }
            else if force < 0, v <= 0 { force = max(force,-180*max(0,cap+v)) }
            return force
        }
        for index in 0..<count where dt > 0 {
            if abs(position-1) <= 0.006, velocity < 0 {
                rest = .init(position:position,velocity:velocity)
                return advanceRest(seconds:Double(count-index)*dt)
            }
            let distance = 1+limit-position
            if velocity > 0, distance > 0, distance < max(0.002,velocity*dt*4) {
                let duration = min(ShelfGestureTiming.fullTravelReference*5/24,2*distance/velocity)
                wallBrake = .init(from:position,speed:velocity,duration:duration)
                var wallTime = Double(count-index)*dt
                consumeWallBrake(seconds:&wallTime)
                if wallTime > 0 { return advance(seconds:wallTime) }
                return false
            }
            let q = position, v = velocity
            let a = acceleration(q,v)
            let bq = v+a*dt/2, bv = acceleration(q+v*dt/2,bq)
            let cq = v+bv*dt/2, cv = acceleration(q+bq*dt/2,cq)
            let dq = v+cv*dt, dv = acceleration(q+cq*dt,dq)
            position += dt*(v+2*bq+2*cq+dq)/6
            velocity += dt*(a+2*bv+2*cv+dv)/6
            if abs(position-1) < 0.0005, abs(velocity) < 0.01 { quietTime += dt }
            else { quietTime = 0 }
        }
        if quietTime >= 0.016 {
            position = 1; velocity = 0; return true
        }
        return false
    }

    private mutating func advanceRest(seconds: Double) -> Bool {
        guard let rest else { return false }
        restTime += seconds
        (position,velocity) = rest.pose(at:restTime)
        if abs(position-1) < 0.0005, abs(velocity) < 0.01 {
            position = 1; velocity = 0; return true
        }
        return false
    }

    private mutating func consumeWallBrake(seconds: inout Double) {
        guard var brake = wallBrake else { return }
        let used = min(seconds,brake.duration-brake.elapsed)
        brake.elapsed += used; seconds -= used
        (position,velocity) = brake.pose()
        if brake.elapsed >= brake.duration { wallBrake = nil; velocity = 0 }
        else { wallBrake = brake }
    }
}
