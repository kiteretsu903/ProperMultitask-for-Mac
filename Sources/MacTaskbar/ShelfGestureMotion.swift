import Foundation
import SwiftUI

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

    /// One extended display coordinate: below 1 reveals, above 1 stretches.
    /// The scale derivative at 1 is .08 on both sides for every panel size.
    static func offset(progress: Double, limit: Double) -> Double {
        guard progress > 1, limit > 0 else { return 0 }
        return min(limit,0.08*(progress-1))
    }

    static func progress(rawAmount: Double, origin: Double, limit: Double) -> Double {
        let raw = max(0,rawAmount), origin = min(1,max(minimumProgress,origin))
        if raw <= fullTravel { return origin+(1-origin)*raw/fullTravel }
        let excess = raw-fullTravel
        // A takeover may have no remaining reveal distance. Ramp its extra
        // travel in continuously rather than multiplying that travel by zero.
        let transition = 0.08
        let travel = excess-origin*transition*(1-exp(-excess/transition))
        guard limit > 0 else { return 1 }
        let stretch = resistance(travel:travel,limit:limit).value
        // Track effective scale, so deeply saturated raw input cannot store
        // invisible travel that must later unwind before the panel responds.
        return 1+stretch/0.08
    }

    static func derivative(rawAmount: Double, origin: Double, limit: Double) -> Double {
        let raw = max(0,rawAmount), origin = min(1,max(minimumProgress,origin))
        if raw <= fullTravel { return (1-origin)/fullTravel }
        guard limit > 0 else { return 0 }
        let excess = raw-fullTravel, transition = 0.08
        let travel = excess-origin*transition*(1-exp(-excess/transition))
        return resistance(travel:travel,limit:limit).slope *
            (1-origin*exp(-excess/transition))/0.08
    }

    /// Daily travel ends at 103% with a soft resistance shoulder. Continued
    /// deliberate travel passes that shoulder and approaches the 110% cap.
    private static func resistance(travel: Double, limit: Double) -> (value: Double, slope: Double) {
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
                let derivatives = (0..<degree).map { Double(degree)*(controls[$0+1]-controls[$0]) }
                return (bezier(controls,at:t),bezier(derivatives,at:t)/span)
            }
            let value = daily*t*t*(3-2*t)+entry*t*(1-t)*(1-t)-exit*t*t*(1-t)
            let slope = (daily*6*t*(1-t)+entry*(1-4*t+3*t*t)-exit*(2*t-3*t*t))/span
            return (value,slope)
        }
        let extra = travel-span, remaining = limit-daily, forceTravel = 1.3
        let drive = shoulderSlope*extra/remaining+pow(extra/forceTravel,3)
        let saturation = tanh(drive)
        let slope = (1-saturation*saturation) *
            (shoulderSlope+remaining*3*pow(extra/forceTravel,2)/forceTravel)
        return (daily+remaining*saturation,slope)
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

    static func presentationFrame(_ frame: CGRect, visibility: Double = 1, overpull: Double) -> CGRect {
        let base = 0.92+0.08*min(1,max(0,visibility))
        let width = frame.width*base*(1+overpull), height = frame.height*base*(1+overpull)
        return CGRect(x:frame.midX-width/2,y:frame.midY-height/2,width:width,height:height)
    }

    static func envelope(frame: CGRect, limit: Double, shadowInset: CGFloat) -> CGRect {
        frame.union(presentationFrame(frame,overpull:limit))
            .insetBy(dx:-shadowInset,dy:-shadowInset).integral
    }
}

/// Exact critical-damping step. Updating a target preserves displayed position
/// and velocity; it does not restart a timed animation on each input packet.
private enum ShelfGestureFollower {
    @discardableResult static func advance(position: inout Double, velocity: inout Double, target: Double,
                        seconds: Double, frequency: Double, maximumSpeed: Double = .infinity,
                        bounds: ClosedRange<Double>? = nil) -> Bool {
        // Bound the attracting error, rather than clipping the resulting speed.
        // This preserves the displayed velocity when a large target step arrives.
        let reach = 2*maximumSpeed/frequency
        // A limited goal moves with the current position. Recompute it within
        // the frame; freezing it for a whole 60 Hz frame falsely damps the
        // terminal velocity almost to rest before the next goal moves again.
        // This is a numerical resolution, not an additional animation duration.
        let count = maximumSpeed.isFinite ? max(1,Int(ceil(seconds*frequency*128))) : 1
        let step = seconds/Double(count), decay = exp(-frequency*step)
        var bounded = false
        for _ in 0..<count {
            let goal = position+min(reach,max(-reach,target-position))
            let error = position-goal, coefficient = velocity+frequency*error
            position = goal+(error+coefficient*step)*decay
            velocity = (velocity-frequency*coefficient*step)*decay
            if let bounds {
                if position > bounds.upperBound {
                    position = bounds.upperBound
                    if velocity > 0 { velocity = 0; bounded = true }
                }
                if position < bounds.lowerBound {
                    position = bounds.lowerBound
                    if velocity < 0 { velocity = 0; bounded = true }
                }
            }
        }
        if abs(position-target) < 0.000001, abs(velocity) < 0.0001 {
            position = target; velocity = 0
        }
        return bounded
    }
}

/// The accepted spring, expressed in the same geometry coordinate used while
/// tracking. Range and pacing limits take priority over inherited momentum.
struct ShelfGestureSpring {
    static let spring = Spring(duration:0.26,bounce:0.22)
    static let minimumMainReturnDuration = ShelfGestureTiming.fullTravelReference
    let from: Double
    let velocity: Double
    let duration: TimeInterval
    let velocityWasBounded: Bool
    private let sourceVelocity: Double
    private let timeScale: Double

    init(progress: Double, velocity: Double, limit: Double) {
        let from = progress-1
        self.from = from
        let upper = limit/0.08
        // Near rest, a large inward impulse must not flash through identity
        // or create a huge undershoot whose long tail defeats the pacing cap.
        let entryLimit = ShelfGesturePlayback.maximumTrackingRate
        var speed = min(entryLimit,max(-entryLimit,velocity))
        if from*speed < 0 {
            speed = (speed < 0 ? -1 : 1)*min(abs(speed),abs(from)/Self.minimumMainReturnDuration)
        }
        if Self.extrema(from:from,velocity:speed).maximum > upper+1e-10 {
            var low = 0.0, high = 1.0
            for _ in 0..<44 {
                let scale = (low+high)/2
                if Self.extrema(from:from,velocity:speed*scale).maximum <= upper { low = scale }
                else { high = scale }
            }
            speed *= low
        }
        // The epsilon is in scale-offset units, matching the accepted rebound.
        let sourceDuration = min(0.35,max(0.12,Self.spring.settlingDuration(target:-0.08*from,
                             initialVelocity:0.08*speed,epsilon:0.0001)))
        // Measure the moving curve, not an idle tail after an already-fast
        // return. Locate the dominant excursion and its first 95% return.
        let samples = 512
        let offsets = (0...samples).map { index in
            from+Self.spring.value(target:-from,initialVelocity:speed,
                                   time:sourceDuration*Double(index)/Double(samples))
        }
        let side = from < 0 || (from == 0 && speed < 0) ? -1.0 : 1.0
        let peak = offsets.indices.max { side*offsets[$0] < side*offsets[$1] } ?? 0
        var peakTime = sourceDuration*Double(peak)/Double(samples)
        if peak > 0 && peak < samples {
            var low = sourceDuration*Double(peak-1)/Double(samples)
            var high = sourceDuration*Double(peak+1)/Double(samples)
            let lowSpeed = Self.spring.velocity(target:-from,initialVelocity:speed,time:low)
            for _ in 0..<24 {
                let middle = (low+high)/2
                let value = Self.spring.velocity(target:-from,initialVelocity:speed,time:middle)
                if value*lowSpeed > 0 { low = middle } else { high = middle }
            }
            peakTime = (low+high)/2
        }
        let amplitude = abs(from+Self.spring.value(target:-from,initialVelocity:speed,time:peakTime))
        let returned = offsets.indices.dropFirst(peak).first { side*offsets[$0] <= amplitude*0.05 } ?? samples
        var lowTime = sourceDuration*Double(max(peak,returned-1))/Double(samples)
        var highTime = sourceDuration*Double(returned)/Double(samples)
        for _ in 0..<24 {
            let middle = (lowTime+highTime)/2
            let value = from+Self.spring.value(target:-from,initialVelocity:speed,time:middle)
            if side*value > amplitude*0.05 { lowTime = middle } else { highTime = middle }
        }
        let mainTime = (lowTime+highTime)/2-peakTime
        timeScale = amplitude < 1e-10 ? 1 : max(1,
            Self.minimumMainReturnDuration/max(mainTime,1e-9),
            Self.maximumSpeed(from:from,velocity:speed)/ShelfGesturePlayback.maximumTrackingRate)
        sourceVelocity = speed
        self.velocity = speed/timeScale
        velocityWasBounded = abs(self.velocity-velocity) > 1e-8
        duration = amplitude < 1e-10 ? 0 : sourceDuration*timeScale
    }

    private static func maximumSpeed(from: Double, velocity: Double) -> Double {
        let decay = spring.damping/(2*spring.mass)
        let squared = spring.stiffness/spring.mass
        let frequency = sqrt(squared-decay*decay)
        let sine = -(decay*velocity+squared*from)/frequency
        let phase = atan2(-(sine*frequency-decay*velocity),-velocity*frequency-decay*sine)
        var maximum = abs(velocity)
        for turn in 0...4 {
            let time = (phase+Double(turn)*Double.pi)/frequency
            guard time >= 0 else { continue }
            maximum = max(maximum,abs(spring.velocity(target:-from,initialVelocity:velocity,time:time)))
        }
        return maximum
    }

    private static func extrema(from: Double, velocity: Double) -> (minimum: Double, maximum: Double) {
        let decay = spring.damping/(2*spring.mass)
        let naturalSquared = spring.stiffness/spring.mass
        let frequency = sqrt(naturalSquared-decay*decay)
        let sine = -(decay*velocity+naturalSquared*from)/frequency
        var minimum = min(0,from), maximum = max(0,from)
        // Every stationary point of the actual underdamped spring. Each later
        // extremum has a smaller envelope, so two periods cover both signs.
        let phase = atan2(-velocity,sine)
        for turn in 0...4 {
            let time = (phase+Double(turn)*Double.pi)/frequency
            guard time >= 0 else { continue }
            let value = from+spring.value(target:-from,initialVelocity:velocity,time:time)
            minimum = min(minimum,value); maximum = max(maximum,value)
        }
        return (minimum,maximum)
    }

    func progress(at time: TimeInterval) -> Double {
        time >= duration ? 1 : 1+from+Self.spring.value(target:-from,initialVelocity:sourceVelocity,time:time/timeScale)
    }
    func speed(at time: TimeInterval) -> Double {
        time >= duration ? 0 : Self.spring.velocity(target:-from,initialVelocity:sourceVelocity,time:time/timeScale)/timeScale
    }
}

/// Visible takeovers share geometry with opacity. A fresh opening can establish
/// its hidden geometry up to normal size, then pace size and opacity separately.
struct ShelfGesturePlayback {
    private static let regularRate = 5.0
    static let fastestFullReleaseDuration = ShelfGestureTiming.fullTravelReference
    static let maximumReleaseRate = 1.5/fastestFullReleaseDuration
    static let maximumMonotonicEntryRate = maximumReleaseRate
    static let fastestFullTrackingDuration = ShelfGestureTiming.fullTravelReference
    static let maximumTrackingRate = 1/fastestFullTrackingDuration
    // The dynamics above use canonical animation seconds. These ceilings use
    // real seconds, matching the velocity exposed to Portal and takeovers.
    static let maximumDisplayedTrackingRate = maximumTrackingRate*ShelfGestureTiming.animationSpeed
    static let maximumDisplayedReleaseRate = maximumReleaseRate*ShelfGestureTiming.animationSpeed
    private(set) var visibility: Double
    private(set) var progress: Double
    private(set) var velocity: Double
    private var opacityVelocity = 0.0
    private var requestedProgress: Double
    private var requestedVisibility: Double
    private var inwardLimit: Double?
    private var maximumProgress: Double
    private var motion: ShelfGestureSettle?
    private var opacityMotion: ShelfGestureSettle?
    private var elapsed = 0.0
    private(set) var releaseTarget: Double?
    private(set) var releasePath = "tracking"
    private(set) var velocityBounds = 0
    private(set) var monotonicVelocityResets = 0
    private var reducedRelease = false
    private var freshOpening = false
    private var independentFreshOpacity = false
    private var physicalRelease: ShelfGestureRelease?
    private var pendingCrossingSpeed: Double?
    private var minimumProgress = 0.0
    static let freshStartProgress = ShelfGestureOverpull.minimumProgress
    private let couplesOpacity: Bool
    private let playbackRate: Double
    private var clockRate: Double { reducedRelease || !couplesOpacity ? 1 : playbackRate }
    private let opacityOriginProgress: Double
    private let opacityOrigin: Double
    private var trackingOpacity: OpacityProjection?
    private var releaseOpacity: OpacityProjection?
    private var cancelledOpeningFade: CancelledOpeningFade?

    private struct CancelledOpeningFade {
        let opacity: Double
        let duration: TimeInterval

        init(opacity: Double, geometryDuration: TimeInterval) {
            self.opacity = opacity
            // Quadratic ease-in peaks at2*opacity/duration. Preserve the
            // existing fade speed ceiling without retiming the geometry.
            duration = max(geometryDuration,2*opacity/ShelfGesturePlayback.maximumTrackingRate)
        }
        func value(at time: TimeInterval) -> Double {
            guard duration > 0, time < duration else { return 0 }
            let t = max(0,time/duration)
            return opacity*(1-t*t)
        }
        func speed(at time: TimeInterval) -> Double {
            guard duration > 0, time < duration else { return 0 }
            return -2*opacity*max(0,time)/(duration*duration)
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

    var overpull: Double { progress > 1 || physicalRelease?.isElastic == true ? 0.08*(progress-1) : 0 }
    var overpullVelocity: Double { progress > 1 || physicalRelease?.isElastic == true ? 0.08*velocity : 0 }
    var hasPendingInwardStretch: Bool { inwardLimit != nil && requestedProgress > 1.0001 }
    var requestedPose: Double { requestedProgress }
    var releaseCrossingSpeed: Double { (physicalRelease?.crossingSpeed ?? pendingCrossingSpeed ?? 0)*clockRate }
    var hiddenPose: Double { minimumProgress }

    init(visibility: Double, overpull: Double = 0, overpullVelocity: Double = 0,
         progress: Double? = nil, velocity: Double? = nil, couplesOpacity: Bool = true,
         animationSpeed: Double = ShelfGestureTiming.animationSpeed) {
        precondition(animationSpeed.isFinite && animationSpeed > 0)
        playbackRate = animationSpeed
        self.visibility = visibility
        self.progress = progress ?? ((0.92+0.08*visibility)*(1+overpull)-0.92)/0.08
        self.velocity = velocity ?? (0.92+0.08*visibility)*overpullVelocity/0.08
        minimumProgress = self.progress < 0 ? Self.freshStartProgress : 0
        maximumProgress = max(1,self.progress)
        if overpull != 0 { inwardLimit = max(0.1,abs(overpull)) }
        requestedProgress = self.progress; requestedVisibility = visibility
        self.couplesOpacity = couplesOpacity
        opacityOriginProgress = self.progress; opacityOrigin = visibility
    }

    mutating func trackInward(rawAmount: Double, origin: Double, velocity: Double, limit: Double,
                              initializeHidden: Bool = false, opacityOrigin: Double? = nil) {
        let target = ShelfGestureOverpull.progress(rawAmount:rawAmount,origin:origin,limit:limit)
        if initializeHidden, inwardLimit == nil {
            freshOpening = true
        }
        inwardLimit = limit; maximumProgress = 1+limit/0.08; requestedProgress = target
        let alphaOrigin = opacityOrigin ?? min(1,max(0,origin))
        requestedVisibility = alphaOrigin+(1-alphaOrigin)*min(1,max(0,rawAmount/ShelfGestureOverpull.fullTravel))
        // At identity with a partial fade there is no reveal distance from
        // which to derive opacity. Keep the timed channel for that flat case.
        trackingOpacity = couplesOpacity && !independentFreshOpacity
            ? OpacityProjection(from:opacityOriginProgress,opacity:self.opacityOrigin,target:1,targetOpacity:1) : nil
    }

    /// Start the fresh visible reveal at 85%, retaining its real input target.
    /// The hidden initialization carries zero displayed momentum.
    mutating func beginFreshInwardDisplay() {
        guard freshOpening, !independentFreshOpacity, visibility == 0 else { return }
        minimumProgress = Self.freshStartProgress
        progress = minimumProgress; velocity = 0; opacityVelocity = 0
        independentFreshOpacity = true
        trackingOpacity = nil; releaseOpacity = nil
    }

    /// Evaluate the hidden part of a still-active gesture once, using only the
    /// targets that had actually arrived at each point in the interval.
    mutating func advanceToFirstDisplay(_ history: ShelfPinchTrackingHistory, through end: TimeInterval,
                                        limit: Double) -> (seconds: TimeInterval, startProgress: Double)? {
        guard freshOpening, !independentFreshOpacity, releaseTarget == nil,
              history.confirmedAt.isFinite, end.isFinite, end > history.confirmedAt else { return nil }
        // Match the admission window and avoid unbounded work after a stall.
        let start = max(history.confirmedAt,end-0.4)
        let samples = history.samples.filter { $0.time.isFinite && $0.rawAmount.isFinite && $0.time <= end }
        let first = samples.last(where:{ $0.time <= start }) ?? samples.first
        guard let first, first.time < end else { return nil }
        func setTarget(_ sample: ShelfPinchTrackingSample, playback: inout Self) {
            playback.trackInward(rawAmount:sample.rawAmount,origin:0,velocity:0,limit:limit,opacityOrigin:0)
        }
        setTarget(first,playback:&self)
        beginFreshInwardDisplay()
        let startProgress = progress
        var cursor = max(start,first.time)
        let evaluatedFrom = cursor
        // Keep the first submitted geometry close to the requested 85% start.
        // Opacity can account for elapsed input while size starts visibly.
        let geometryStart = max(cursor,end-1.0/120)
        for sample in samples where sample.time > cursor {
            advanceTracking(motionSeconds:max(0,sample.time-max(cursor,geometryStart))*clockRate)
            followOpacity(target:requestedVisibility,motionSeconds:(sample.time-cursor)*clockRate,paced:true)
            setTarget(sample,playback:&self)
            cursor = sample.time
        }
        if cursor < end {
            advanceTracking(motionSeconds:max(0,end-max(cursor,geometryStart))*clockRate)
            followOpacity(target:requestedVisibility,motionSeconds:(end-cursor)*clockRate,paced:true)
        }
        return (end-evaluatedFrom,startProgress)
    }

    /// Refresh the newest input while preparation is hidden. Displayed pose and
    /// momentum remain at the actual paced state, even for an ended gesture.
    mutating func refreshUnpresentedInwardTarget(rawAmount: Double, origin: Double, velocity: Double,
                                         limit: Double, opacityOrigin: Double) {
        freshOpening = true
        trackInward(rawAmount:rawAmount,origin:origin,velocity:velocity,limit:limit,opacityOrigin:opacityOrigin)
    }

    mutating func track(visibility: Double, velocity: Double, overpull: Double = 0, alpha: Double? = nil) {
        inwardLimit = nil
        requestedProgress = ((0.92+0.08*visibility)*(1+overpull)-0.92)/0.08
        maximumProgress = max(maximumProgress,requestedProgress)
        requestedVisibility = min(1,max(0,alpha ?? visibility))
        trackingOpacity = couplesOpacity
            ? OpacityProjection(from:opacityOriginProgress,opacity:opacityOrigin,target:minimumProgress,targetOpacity:0) : nil
    }

    static func fastFraction(for speed: Double) -> Double {
        let t = min(1,max(0,(speed-2)/6))
        return t*t*(3-2*t)
    }
    static func rate(fastFraction: Double, upTo maximumRate: Double) -> Double {
        regularRate+(maximumRate-regularRate)*fastFraction
    }

    mutating func settle(to target: Double, velocity inputVelocity: Double,
                         paceVelocity: Double? = nil, reduced: Bool,
                         releaseMotion: ShelfPinchReleaseMotion? = nil) {
        let previousRate = clockRate
        releaseTarget = target; elapsed = 0; reducedRelease = reduced
        // Opacity velocity is canonical; preserve its physical derivative if
        // an explicit accessibility release changes the time domain.
        opacityVelocity *= previousRate/clockRate
        let pace = paceVelocity ?? inputVelocity
        let geometryTarget = target == 0 ? minimumProgress : target
        opacityMotion = ShelfGestureSettle(from:visibility,target:target,velocity:opacityVelocity,
                                          paceVelocity:pace,reduced:reduced)
        motion = nil; physicalRelease = nil; pendingCrossingSpeed = nil; cancelledOpeningFade = nil
        releaseOpacity = !reduced && couplesOpacity && !independentFreshOpacity
            ? OpacityProjection(from:progress,opacity:visibility,target:geometryTarget,targetOpacity:target) : nil
        if reduced {
            progress = 1; velocity = 0; releasePath = "reduced"
            return
        }
        if target == 1, let limit = inwardLimit {
            let state = releaseMotion ?? .init(velocity:inputVelocity,confidence:1,braking:1)
            let crossing = min(state.crossingSpeed,
                               ShelfGestureRelease.crossingLimit(excursion:requestedProgress-1))
            requestedVisibility = 1
            releasePath = progress > 1 ? "elastic" : "openingMomentum"
            if freshOpening, !independentFreshOpacity, visibility == 0 {
                // First-display geometry still gets its one-frame budget.
                // Build the release from that actual85% pose, not hidden q=0.
                pendingCrossingSpeed = crossing
            } else {
                physicalRelease = .init(position:progress,velocity:velocity/clockRate,crossingSpeed:crossing,
                                        limit:limit,lower:minimumProgress)
                if let release = physicalRelease, release.velocityWasBounded {
                    velocity = release.velocity*clockRate; velocityBounds += 1
                }
            }
            return
        }
        let candidate = ShelfGestureSettle(from:progress,target:geometryTarget,velocity:velocity/clockRate,
                                          paceVelocity:pace,reduced:false,distanceScale:target == 0 ? max(1,progress) : 1)
        motion = candidate; releasePath = "monotonic"
        if target == 0, independentFreshOpacity, inwardLimit != nil, couplesOpacity {
            cancelledOpeningFade = .init(opacity:visibility,geometryDuration:candidate.duration)
        }
        if !candidate.preservesEntryVelocity(velocity/clockRate) { monotonicVelocityResets += 1 }
        velocity = candidate.speed(at:0)*clockRate
        requestedVisibility = target
    }

    /// Returns true only after both channels are at exact native rest.
    mutating func advance(seconds: TimeInterval, firstGeometryStep: TimeInterval? = nil) -> Bool {
        guard seconds.isFinite, seconds > 0 else { return false }
        // Clamp a real callback interval before scaling. Clamping again after
        // the conversion would lose the playback gain at30Hz or after a long frame.
        let realStep = min(seconds,1.0/30)
        let step = realStep*clockRate
        let geometryStep = min(realStep,firstGeometryStep ?? realStep)*clockRate
        if let target = releaseTarget {
            elapsed += step
            var geometryDone = reducedRelease
            if let crossing = pendingCrossingSpeed {
                beginFreshInwardDisplay()
                physicalRelease = .init(position:progress,velocity:velocity/clockRate,crossingSpeed:crossing,
                                        limit:inwardLimit ?? 0.1,lower:minimumProgress)
                pendingCrossingSpeed = nil
            }
            if var release = physicalRelease {
                geometryDone = release.advance(seconds:geometryStep)
                progress = release.position; velocity = release.velocity*clockRate
                physicalRelease = release
                if progress > 1 { releasePath = "elastic" }
            } else {
                if let motion, !reducedRelease {
                    progress = motion.visibility(at:elapsed); velocity = motion.speed(at:elapsed)*clockRate
                    geometryDone = elapsed >= motion.duration
                }
            }
            let pacedFade = !reducedRelease && independentFreshOpacity && cancelledOpeningFade == nil
            if let fade = cancelledOpeningFade {
                visibility = fade.value(at:elapsed)
                opacityVelocity = fade.speed(at:elapsed)
            } else if pacedFade { followOpacity(target:target,motionSeconds:step,paced:true) }
            else if let projection = releaseOpacity {
                projectOpacity(projection,opening:target == 1)
            } else if let opacityMotion {
                visibility = opacityMotion.visibility(at:elapsed)
                opacityVelocity = opacityMotion.speed(at:elapsed)
            }
            let opacityDone = cancelledOpeningFade.map { elapsed >= $0.duration }
                ?? (pacedFade ? visibility == target && opacityVelocity == 0
                : releaseOpacity != nil ? visibility == target
                : elapsed >= (opacityMotion?.duration ?? 0))
            if geometryDone && opacityDone {
                progress = reducedRelease ? 1 : target == 0 ? minimumProgress : target; velocity = 0
                visibility = target; opacityVelocity = 0
                return true
            }
            return false
        }
        advanceTracking(motionSeconds:geometryStep)
        if independentFreshOpacity { followOpacity(target:requestedVisibility,motionSeconds:step,paced:true) }
        else if let projection = trackingOpacity { projectOpacity(projection,opening:false) }
        else { followOpacity(target:requestedVisibility,motionSeconds:step) }
        return false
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
struct ShelfGestureSettle {
    private static let maximumReducedReleaseRate = 12.0
    let from: Double
    let target: Double
    let duration: TimeInterval
    private let initialTangent: Double

    func preservesEntryVelocity(_ velocity: Double) -> Bool {
        abs(speed(at:0)-velocity) < 0.000001
    }

    init(from: Double, target: Double, velocity: Double, paceVelocity: Double? = nil, reduced: Bool,
         distanceScale: Double = 1) {
        self.from = from
        self.target = target
        let distance = target-from
        let magnitude = abs(distance)
        // When a gesture takes over mid-animation, finger speed chooses the
        // pace while the scaled visibility speed sets the curve's entry slope.
        let pace = paceVelocity ?? velocity
        let fastFraction = ShelfGesturePlayback.fastFraction(for:distance*pace > 0 ? abs(pace) : 0)
        let maximumRate = reduced ? Self.maximumReducedReleaseRate : ShelfGesturePlayback.maximumReleaseRate
        let scale = max(1,distanceScale), normalizedDistance = magnitude/scale
        let rate = scale*ShelfGesturePlayback.rate(fastFraction:fastFraction,upTo:maximumRate)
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
        // Slower completion must not clip momentum already displayed during
        // contact. The cubic's monotonic tangent bound still applies below.
        let entryRate = reduced ? rate : scale*ShelfGesturePlayback.rate(
            fastFraction:fastFraction,upTo:ShelfGesturePlayback.maximumMonotonicEntryRate)
        let entryVelocity = min(entryRate,max(-entryRate,velocity))
        initialTangent = reduced || distance == 0 ? 0 : min(3,max(0,entryVelocity*duration/distance))
    }

    func visibility(at seconds: TimeInterval) -> Double {
        if seconds >= duration { return target }
        let t = max(0,seconds/duration)
        let progress = t*t*(3-2*t) + initialTangent*t*(1-t)*(1-t)
        return from+(target-from)*progress
    }

    func speed(at seconds: TimeInterval) -> Double {
        guard seconds < duration, duration > 0 else { return 0 }
        let t = max(0,seconds/duration)
        return (target-from)/duration*(6*t*(1-t)+initialTangent*(1-4*t+3*t*t))
    }
}
