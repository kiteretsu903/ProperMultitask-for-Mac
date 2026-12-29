import Foundation

enum ShelfGestureTiming {
    static let fullTravelReference = 0.100
    static let animationSpeed = 1.47
    static let outwardAnimationSpeed = 1.25
}

enum ShelfGestureOverpull {
    static let shadowPadding: CGFloat = 48
    static let fullTravel = ShelfPinchOpening.fullTravel
    static let minimumProgress = (0.85-0.92)/0.08

    static func dailyTarget(limit: Double) -> Double { min(0.03,limit*0.60) }

    static func progress(rawAmount: Double, origin: Double, limit: Double) -> Double {
        let raw = max(0,rawAmount), origin = min(1,max(minimumProgress,origin))
        if raw <= fullTravel { return origin+(1-origin)*raw/fullTravel }
        let excess = raw-fullTravel
        // A takeover may have no remaining reveal distance. Ramp its extra
        // travel in continuously rather than multiplying that travel by zero.
        let transition = 0.08
        let travel = excess-origin*transition*(1-exp(-excess/transition))
        guard limit > 0 else { return 1 }
        let stretch = resistance(travel:travel,limit:limit)
        // Track effective scale, so deeply saturated raw input cannot store
        // invisible travel that must later unwind before the panel responds.
        return 1+stretch/0.08
    }

    /// Daily travel ends at 103% with a soft resistance shoulder. Continued
    /// deliberate travel passes that shoulder and approaches the 110% cap.
    private static func resistance(travel: Double, limit: Double) -> Double {
        let daily = dailyTarget(limit:limit), span = 0.28*daily/0.03
        let shoulderSlope = 0.005
        if travel <= span {
            let t = max(0,travel/span), entry = 0.08/fullTravel*span, exit = shoulderSlope*span
            if entry+exit > 3*daily {
                // Earlier full-size entry can make the cubic turn backward.
                // A monotone Bezier retains both boundary slopes and103%.
                let degree = max(4,Int(ceil((entry+exit)/daily)))
                let middle = (Double(degree)*daily-entry-exit)/Double(degree-2)
                var controls = [0.0,entry/Double(degree)]
                for _ in 0..<(degree-2) { controls.append(controls.last!+middle/Double(degree)) }
                controls.append(daily)
                return bezier(controls,at:t)
            }
            let value = daily*t*t*(3-2*t)+entry*t*(1-t)*(1-t)-exit*t*t*(1-t)
            return value
        }
        let extra = travel-span, remaining = limit-daily, forceTravel = 1.3
        let drive = shoulderSlope*extra/remaining+pow(extra/forceTravel,3)
        let saturation = tanh(drive)
        return daily+remaining*saturation
    }

    private static func bezier(_ controls: [Double], at t: Double) -> Double {
        var values = controls
        for remaining in stride(from:values.count-1,through:1,by:-1) {
            for index in 0..<remaining { values[index] = (1-t)*values[index]+t*values[index+1] }
        }
        return values[0]
    }

    static func presentationFrame(_ frame: CGRect, progress: Double) -> CGRect {
        let scale = 0.92+0.08*progress
        return CGRect(x:frame.midX-frame.width*scale/2,y:frame.midY-frame.height*scale/2,
                      width:frame.width*scale,height:frame.height*scale)
    }

    static func limit(frame: CGRect) -> Double {
        frame.width > 0 && frame.height > 0 ? 0.10 : 0
    }

    static func envelope(frame: CGRect, limit: Double, shadowInset: CGFloat) -> CGRect {
        frame.union(presentationFrame(frame,progress:1+limit/0.08))
            .insetBy(dx:-shadowInset,dy:-shadowInset).integral
    }
}

/// Exact critical-damping step (with optional continuous speed saturation).
/// Updating a target preserves displayed position and velocity without restarting.
private enum ShelfGestureFollower {
    @discardableResult static func advance(position: inout Double, velocity: inout Double, target: Double,
                        seconds: Double, frequency: Double, maximumSpeed: Double = .infinity,
                        bounds: ClosedRange<Double>? = nil) -> Bool {
        var remaining = max(0,seconds), bounded = false
        let hasCap = maximumSpeed.isFinite
        let reach = hasCap ? 2*maximumSpeed/frequency : Double.infinity
        for _ in 0..<16 where remaining > 1e-11 {
            if let bounds {
                if position >= bounds.upperBound && (velocity > 0 || (velocity == 0 && target > bounds.upperBound)) {
                    position = bounds.upperBound
                    if velocity > 0 { velocity = 0; bounded = true }
                    if target >= bounds.upperBound { break }
                }
                if position <= bounds.lowerBound && (velocity < 0 || (velocity == 0 && target < bounds.lowerBound)) {
                    position = bounds.lowerBound
                    if velocity < 0 { velocity = 0; bounded = true }
                    if target <= bounds.lowerBound { break }
                }
            }
            let diff = target-position
            let saturated: Bool
            if !hasCap {
                saturated = false
            } else if abs(diff) > reach+1e-12 {
                saturated = true
            } else if abs(diff) < reach-1e-12 {
                saturated = false
            } else {
                // On the regime boundary: stay saturated only when velocity drives away from target.
                saturated = (diff > 0 && velocity < 0) || (diff < 0 && velocity > 0)
            }
            let x0 = position, v0 = velocity
            let dir = diff >= 0 ? 1.0 : -1.0
            let vLim = dir*maximumSpeed
            func eval(_ dt: Double) -> (x: Double, v: Double) {
                if saturated {
                    let e2 = exp(-2*frequency*dt)
                    let dv = v0-vLim
                    return (x0+vLim*dt+dv/(2*frequency)*(1-e2),vLim+dv*e2)
                } else {
                    let d = exp(-frequency*dt)
                    let err = x0-target, coeff = v0+frequency*err
                    return (target+(err+coeff*dt)*d,(v0-frequency*coeff*dt)*d)
                }
            }
            var stepDt = remaining
            if saturated {
                if (dir > 0 && v0 < 0) || (dir < 0 && v0 > 0) {
                    let tStar = log(1-v0/vLim)/(2*frequency)
                    if tStar > 1e-11 && tStar < stepDt { stepDt = tStar }
                }
            } else {
                let coeff = v0+frequency*(x0-target)
                if abs(coeff) > 1e-14 {
                    let tStar = v0/(frequency*coeff)
                    if tStar > 1e-11 && tStar < stepDt { stepDt = tStar }
                }
            }
            let end = eval(stepDt)
            var hitTime: Double? = nil
            var hitThreshold = 0.0
            var hitIsBound = false
            func testCrossing(_ threshold: Double, isBound: Bool) {
                guard (x0 < threshold && end.x > threshold) || (x0 > threshold && end.x < threshold) else { return }
                var lo = 0.0, hi = stepDt
                let rising = end.x > x0
                for _ in 0..<22 {
                    let mid = 0.5*(lo+hi)
                    let xm = eval(mid).x
                    if abs(xm-threshold) <= 1e-12 { lo = mid; hi = mid; break }
                    if (rising && xm < threshold) || (!rising && xm > threshold) { lo = mid } else { hi = mid }
                }
                let tc = 0.5*(lo+hi)
                if hitTime == nil || tc < hitTime! {
                    hitTime = tc; hitThreshold = threshold; hitIsBound = isBound
                }
            }
            if hasCap {
                if saturated {
                    testCrossing(dir > 0 ? target-reach : target+reach,isBound:false)
                } else {
                    testCrossing(target-reach,isBound:false)
                    testCrossing(target+reach,isBound:false)
                }
            }
            if let bounds {
                testCrossing(bounds.lowerBound,isBound:true)
                testCrossing(bounds.upperBound,isBound:true)
            }
            if let tc = hitTime {
                let stopped = eval(tc)
                position = hitThreshold
                velocity = hitIsBound ? 0 : stopped.v
                if hitIsBound { bounded = true }
                remaining -= tc
            } else {
                position = end.x; velocity = end.v
                remaining -= stepDt
            }
        }
        if abs(position-target) < 0.000001, abs(velocity) < 0.0001 {
            position = target; velocity = 0
        }
        return bounded
    }
}

/// Visible takeovers share geometry with opacity. A fresh opening can establish
/// its hidden geometry up to normal size, then pace size and opacity separately.
struct ShelfGesturePlayback {
    static let maximumReleaseRate = 1.5/ShelfGestureTiming.fullTravelReference
    static let maximumTrackingRate = 1/ShelfGestureTiming.fullTravelReference
    private(set) var visibility: Double
    private(set) var progress: Double
    private(set) var velocity: Double
    private var opacityVelocity = 0.0
    private(set) var requestedProgress: Double
    private var requestedVisibility: Double
    private let limit: Double
    private let maximumProgress: Double

    private enum Phase {
        case tracking(OpacityProjection?), freshTracking
        case opening(ShelfGestureRelease, Fade)
        case cancelling(Cancellation)
        case outward(ShelfGestureSettle, Fade)
        case reduced(ShelfGestureSettle)
    }

    private enum Fade {
        case paced
        case projected(OpacityProjection)
        case timed(ShelfGestureSettle)
    }

    private var phase: Phase
    private var elapsed = 0.0
    var releaseTarget: Double? {
        switch phase {
        case .tracking, .freshTracking: return nil
        case .opening: return 1
        case .cancelling: return 0
        case .outward(let motion, _): return motion.target == 1 ? 1 : 0
        case .reduced(let fade): return fade.target
        }
    }
    var releasePath: String {
        switch phase {
        case .tracking, .freshTracking: return "tracking"
        case .opening(let release, _): return release.isElastic ? "elastic" : "openingMomentum"
        case .cancelling: return "cancelling"
        case .outward: return "monotonic"
        case .reduced: return "reduced"
        }
    }
    private(set) var velocityBounds = 0
    private(set) var monotonicVelocityResets = 0
    private var minimumProgress: Double
    let direction: ShelfPinchDirection
    let reduced: Bool
    let origin: Double
    private let clockRate: Double
    private let opacityOrigin: Double

    /// Share one accelerating fraction so neither channel lingers after the other.
    private struct Cancellation {
        let from: Double
        let opacity: Double
        let distance: Double
        let duration: Double
        let entry: Double

        init(from: Double, opacity: Double, lower: Double, velocity: Double) {
            self.from = from
            self.opacity = opacity
            distance = from-lower
            let travel = distance/max(1,from)
            let natural = 0.10+0.18*travel
            let speed = distance > 0 ? max(0,-velocity)/distance : 0
            // Peak fractional speed is 2/duration minus the incoming speed.
            // Reserve 20% of travel for acceleration even on a fast reversal.
            let atLimit = max(travel/maximumReleaseRate,opacity/maximumTrackingRate)
            let minimum = max(2*atLimit/(1+speed*atLimit),1.2*atLimit)
            duration = max(minimum,speed > 0 ? min(natural,0.8/speed) : natural)
            entry = min(0.8,speed*duration)
        }

        func pose(at time: Double) -> (progress: Double, opacity: Double, velocity: Double) {
            let t = time/duration
            let fraction = t*(entry+(1-entry)*t)
            return (from-distance*fraction,opacity*(1-fraction),
                    -distance*(entry+2*(1-entry)*t)/duration)
        }
    }

    private struct OpacityProjection {
        let from: Double
        let opacity: Double
        let target: Double
        let targetOpacity: Double

        init?(from: Double, opacity: Double, target: Double, targetOpacity: Double) {
            guard abs(target-from) > 0.0000001 else { return nil }
            self.from = from; self.opacity = opacity
            self.target = target; self.targetOpacity = targetOpacity
        }
        var slope: Double { (targetOpacity-opacity)/(target-from) }
        func value(at progress: Double) -> Double {
            if progress == target { return targetOpacity }
            if progress == from { return opacity }
            let fraction = min(1,max(0,(progress-from)/(target-from)))
            return opacity+(targetOpacity-opacity)*fraction
        }
        func speed(at progress: Double, velocity: Double) -> Double {
            let fraction = (progress-from)/(target-from)
            return fraction > 0 && fraction < 1 ? slope*velocity : 0
        }
    }

    var hasPendingInwardStretch: Bool { direction == .inward && !reduced && requestedProgress > 1.0001 }
    var releaseCrossingSpeed: Double {
        guard case .opening(let release, _) = phase else { return 0 }
        return release.crossingSpeed*clockRate
    }

    init(visibility: Double, progress: Double, velocity: Double, direction: ShelfPinchDirection,
         reduced: Bool, limit: Double) {
        self.direction = direction; self.reduced = reduced; self.limit = limit
        clockRate = reduced ? 1 : direction == .inward ? ShelfGestureTiming.animationSpeed : ShelfGestureTiming.outwardAnimationSpeed
        self.visibility = visibility; opacityOrigin = visibility; requestedVisibility = visibility
        self.progress = progress; origin = progress; requestedProgress = progress
        self.velocity = velocity
        minimumProgress = progress < 0 ? ShelfGestureOverpull.minimumProgress : 0
        maximumProgress = direction == .inward && !reduced ? 1+limit/0.08 : max(1,progress)
        phase = .tracking(reduced ? nil : OpacityProjection(from:progress,opacity:visibility,
            target:direction == .inward ? 1 : minimumProgress,targetOpacity:direction == .inward ? 1 : 0))
    }

    mutating func track(amount: Double) {
        if direction == .outward {
            requestedProgress = minimumProgress+(origin-minimumProgress)*(1-amount)
            requestedVisibility = opacityOrigin*(1-amount)
        } else {
            requestedProgress = reduced ? origin+(1-origin)*amount
                : ShelfGestureOverpull.progress(rawAmount:amount,origin:origin,limit:limit)
            let fraction = reduced ? amount : min(1,max(0,amount/ShelfGestureOverpull.fullTravel))
            requestedVisibility = opacityOrigin+(1-opacityOrigin)*fraction
        }
    }

    /// Start the fresh visible reveal at 85%, retaining its real input target.
    /// The hidden initialization carries zero displayed momentum.
    mutating func beginFreshInwardDisplay() {
        guard case .tracking = phase else { return }
        minimumProgress = ShelfGestureOverpull.minimumProgress
        progress = minimumProgress; velocity = 0; opacityVelocity = 0
        phase = .freshTracking
    }

    /// Evaluate the hidden part of a still-active gesture once, using only the
    /// targets that had actually arrived at each point in the interval.
    mutating func advanceToFirstDisplay(_ history: ShelfPinchTrackingHistory, through end: TimeInterval)
        -> (seconds: TimeInterval, startProgress: Double)? {
        guard case .tracking = phase, end > history.confirmedAt else { return nil }
        // Match the admission window and avoid unbounded work after a stall.
        let start = max(history.confirmedAt,end-0.4)
        let samples = history.samples.filter { $0.time <= end }
        let first = samples.last(where:{ $0.time <= start }) ?? samples.first
        guard let first, first.time < end else { return nil }
        track(amount:first.rawAmount)
        beginFreshInwardDisplay()
        let startProgress = progress
        var cursor = max(start,first.time)
        let evaluatedFrom = cursor
        // Keep the first submitted geometry close to the requested 85% start.
        // Opacity can account for elapsed input while size starts visibly.
        let geometryStart = max(cursor,end-1.0/120)
        func advanceInterval(to time: TimeInterval) {
            advanceTracking(motionSeconds:max(0,time-max(cursor,geometryStart))*clockRate)
            followOpacity(target:requestedVisibility,motionSeconds:(time-cursor)*clockRate,paced:true)
            cursor = time
        }
        for sample in samples where sample.time > cursor {
            advanceInterval(to:sample.time)
            track(amount:sample.rawAmount)
        }
        if cursor < end { advanceInterval(to:end) }
        return (end-evaluatedFrom,startProgress)
    }

    mutating func settle(to target: Double, velocity inputVelocity: Double,
                         paceVelocity: Double, releaseMotion: ShelfPinchReleaseMotion?) {
        elapsed = 0
        func timedFade() -> ShelfGestureSettle {
            .init(from:visibility,target:target,velocity:opacityVelocity,
                  paceVelocity:paceVelocity,reduced:reduced)
        }
        if reduced {
            progress = 1; velocity = 0
            phase = .reduced(timedFade())
            return
        }
        let destination = target == 0 ? minimumProgress : target
        func fade() -> Fade {
            if case .freshTracking = phase { return .paced }
            if let projection = OpacityProjection(from:progress,opacity:visibility,target:destination,targetOpacity:target) {
                return .projected(projection)
            }
            return .timed(timedFade())
        }
        if direction == .inward {
            if target == 0 {
                let cancel = Cancellation(from:progress,opacity:visibility,lower:minimumProgress,velocity:velocity/clockRate)
                phase = .cancelling(cancel)
                velocity = cancel.pose(at:0).velocity*clockRate
                return
            }
            let state = releaseMotion ?? .init(velocity:inputVelocity,confidence:1,braking:1)
            let crossing = min(state.crossingSpeed,
                               ShelfGestureRelease.crossingLimit(excursion:requestedProgress-1))
            let release = ShelfGestureRelease(position:progress,velocity:velocity/clockRate,crossingSpeed:crossing,
                                              limit:limit,lower:minimumProgress)
            if release.velocityWasBounded {
                velocity = release.velocity*clockRate; velocityBounds += 1
            }
            phase = .opening(release,fade())
        } else {
            let motion = ShelfGestureSettle(from:progress,target:destination,velocity:velocity/clockRate,
                                            paceVelocity:paceVelocity,reduced:false,distanceScale:target == 0 ? max(1,progress) : 1)
            let entry = motion.pose(at:0).velocity
            if abs(entry-velocity/clockRate) >= 0.000001 { monotonicVelocityResets += 1 }
            velocity = entry*clockRate
            phase = .outward(motion,fade())
        }
    }

    mutating func advance(seconds: TimeInterval, firstGeometryStep: TimeInterval? = nil) -> Bool {
        guard seconds.isFinite, seconds > 0 else { return false }
        let realStep = min(seconds,1.0/30)
        let step = realStep*clockRate
        let geometryStep = min(realStep,firstGeometryStep ?? realStep)*clockRate
        elapsed += step
        let target: Double
        switch phase {
        case .freshTracking:
            advanceTracking(motionSeconds:geometryStep)
            followOpacity(target:requestedVisibility,motionSeconds:step,paced:true)
            return false
        case .tracking(let projection):
            advanceTracking(motionSeconds:geometryStep)
            if let projection { projectOpacity(projection,opening:false) }
            else { followOpacity(target:requestedVisibility,motionSeconds:step) }
            return false
        case .cancelling(let cancel):
            target = 0
            if elapsed < cancel.duration {
                (progress,visibility,velocity) = cancel.pose(at:elapsed)
                velocity *= clockRate
                return false
            }
        case .opening(var release, let fade):
            target = 1
            let done = release.advance(seconds:geometryStep)
            progress = release.position; velocity = release.velocity*clockRate
            phase = .opening(release,fade)
            guard advanceFade(fade,target:target,step:step), done else { return false }
        case .outward(let motion, let fade):
            target = motion.target == 1 ? 1 : 0
            (progress,velocity) = motion.pose(at:elapsed)
            velocity *= clockRate
            guard advanceFade(fade,target:target,step:step), elapsed >= motion.duration else { return false }
        case .reduced(let fade):
            target = fade.target
            guard advanceFade(.timed(fade),target:target,step:step) else { return false }
        }
        progress = reduced || target == 1 ? 1 : minimumProgress
        visibility = target; velocity = 0; opacityVelocity = 0
        return true
    }

    private mutating func advanceFade(_ fade: Fade, target: Double, step: Double) -> Bool {
        switch fade {
        case .paced:
            followOpacity(target:target,motionSeconds:step,paced:true)
            return visibility == target && opacityVelocity == 0
        case .projected(let projection):
            projectOpacity(projection,opening:target == 1)
            return visibility == target
        case .timed(let motion):
            visibility = motion.pose(at:elapsed).position
            return elapsed >= motion.duration
        }
    }

    private mutating func advanceTracking(motionSeconds: Double) {
        guard motionSeconds > 0 else { return }
        let rate = Self.maximumTrackingRate
        let boundedVelocity = min(rate,max(-rate,velocity/clockRate))
        if boundedVelocity != velocity/clockRate { velocityBounds += 1 }
        var modelVelocity = boundedVelocity
        if ShelfGestureFollower.advance(position:&progress,velocity:&modelVelocity,target:requestedProgress,
                                        seconds:motionSeconds,frequency:180,maximumSpeed:rate,
                                        bounds:minimumProgress...maximumProgress) { velocityBounds += 1 }
        velocity = modelVelocity*clockRate
    }

    private mutating func followOpacity(target: Double, motionSeconds: Double, paced: Bool = false) {
        ShelfGestureFollower.advance(position:&visibility,velocity:&opacityVelocity,target:target,
                                     seconds:motionSeconds,frequency:paced ? 180 : 220,
                                     maximumSpeed:paced ? Self.maximumTrackingRate : .infinity,
                                     bounds:paced ? 0...1 : nil)
        if visibility >= 1 { visibility = 1; opacityVelocity = min(0,opacityVelocity) }
        if visibility <= 0 { visibility = 0; opacityVelocity = max(0,opacityVelocity) }
    }

    private mutating func projectOpacity(_ projection: OpacityProjection, opening: Bool) {
        let value = min(1,max(0,projection.value(at:progress)))
        // A committed opening may cross below rest while its spring settles.
        // Its opacity must never follow that undershoot back toward hidden.
        let next = opening ? max(visibility,value) : value
        opacityVelocity = next == value ? projection.speed(at:progress,velocity:velocity/clockRate) : 0
        visibility = next
    }


}

/// Monotonic release from the tracked pose, with zero velocity at rest.
private struct ShelfGestureSettle {
    private static let maximumReducedReleaseRate = 12.0
    let from: Double
    let target: Double
    let duration: TimeInterval
    private let initialTangent: Double

    init(from: Double, target: Double, velocity: Double, paceVelocity: Double, reduced: Bool,
         distanceScale: Double = 1) {
        self.from = from
        self.target = target
        let distance = target-from
        let magnitude = abs(distance)
        // When a gesture takes over mid-animation, finger speed chooses the
        // pace while the scaled visibility speed sets the curve's entry slope.
        let speed = distance*paceVelocity > 0 ? abs(paceVelocity) : 0
        let t = min(1,max(0,(speed-2)/6))
        let fastFraction = t*t*(3-2*t)
        let maximumRate = reduced ? Self.maximumReducedReleaseRate : ShelfGesturePlayback.maximumReleaseRate
        let scale = max(1,distanceScale), normalizedDistance = magnitude/scale
        let rate = scale*(5+(maximumRate-5)*fastFraction)
        let regularDuration = (0.10+0.18*normalizedDistance)*(reduced ? 1 : ShelfGestureTiming.fullTravelReference/0.1)
        let fullReference = reduced ? 0.10 : ShelfGestureTiming.fullTravelReference
        let fastBase = 0.4*fullReference
        let fastDuration = fastBase+(fullReference-fastBase)*normalizedDistance
        let naturalDuration = regularDuration+(fastDuration-regularDuration)*fastFraction
        // A zero-tangent cubic peaks at 1.5× average speed. With an incoming
        // tangent its peak is bounded by the greater of that and entry speed.
        duration = magnitude < 0.0000001 && (!reduced || abs(velocity) < 0.000001) ? 0
            : max(reduced ? 0.10 : naturalDuration,1.5*magnitude/rate)
        // A cubic with a normalized initial slope in 0...3 and a zero final
        // slope never overshoots. A return against the last motion starts at rest.
        let entryVelocity = min(rate,max(-rate,velocity))
        initialTangent = reduced || distance == 0 ? 0 : min(3,max(0,entryVelocity*duration/distance))
    }

    func pose(at seconds: TimeInterval) -> (position: Double, velocity: Double) {
        guard seconds < duration else { return (target,0) }
        let t = seconds/duration
        let progress = t*t*(3-2*t) + initialTangent*t*(1-t)*(1-t)
        let slope = 6*t*(1-t)+initialTangent*(1-4*t+3*t*t)
        return (from+(target-from)*progress,(target-from)/duration*slope)
    }
}
