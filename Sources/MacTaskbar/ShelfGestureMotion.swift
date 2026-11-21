import Foundation

/// Owns the displayed pose independently of the raw gesture's commit decision.
struct ShelfGesturePlayback {
    private static let regularRate = 5.0
    static let maximumTrackingRate = 11.0
    static let fastestFullReleaseDuration = 0.090
    static let maximumReleaseRate = 1.5/fastestFullReleaseDuration
    private(set) var visibility: Double
    private var requestedVisibility: Double
    private var trackingRate = Self.regularRate
    private var release: (motion: ShelfGestureSettle, elapsed: TimeInterval)?

    init(visibility: Double) {
        self.visibility = visibility
        requestedVisibility = visibility
    }

    var releaseTarget: Double? { release?.motion.target }

    mutating func track(visibility: Double, velocity: Double) {
        requestedVisibility = visibility
        let speed = (visibility-self.visibility)*velocity > 0 ? abs(velocity) : 0
        trackingRate = Self.rate(fastFraction:Self.fastFraction(for:speed),upTo:Self.maximumTrackingRate)
    }

    static func fastFraction(for speed: Double) -> Double {
        let t = min(1,max(0,(speed-2)/6))
        return t*t*(3-2*t)
    }

    static func rate(fastFraction: Double, upTo maximumRate: Double) -> Double {
        regularRate+(maximumRate-regularRate)*fastFraction
    }

    mutating func settle(to target: Double, velocity: Double, paceVelocity: Double? = nil, reduced: Bool) {
        release = (ShelfGestureSettle(from:visibility,target:target,velocity:velocity,
                                      paceVelocity:paceVelocity,reduced:reduced),0)
    }

    /// Advances one displayed pose and returns true when release is complete.
    mutating func advance(seconds: TimeInterval) -> Bool {
        guard seconds > 0 else { return false }
        // A delayed display callback can't skip straight to the endpoint.
        let step = min(seconds,1.0/30)
        if var release {
            release.elapsed += step
            visibility = release.motion.visibility(at:release.elapsed)
            self.release = release
            return release.elapsed >= release.motion.duration
        }
        let remaining = requestedVisibility-visibility, travel = trackingRate*step
        visibility = abs(remaining) <= travel ? requestedVisibility : visibility+min(travel,max(-travel,remaining))
        return false
    }
}

/// Monotonic release from the tracked pose, with zero velocity at rest.
struct ShelfGestureSettle {
    private static let maximumReducedReleaseRate = 12.0
    let from: Double
    let target: Double
    let duration: TimeInterval
    private let initialTangent: Double

    init(from: Double, target: Double, velocity: Double, paceVelocity: Double? = nil, reduced: Bool) {
        self.from = from
        self.target = target
        let distance = target-from
        let magnitude = abs(distance)
        // When a gesture takes over mid-animation, finger speed chooses the
        // pace while the scaled visibility speed sets the curve's entry slope.
        let pace = paceVelocity ?? velocity
        let fastFraction = ShelfGesturePlayback.fastFraction(for:distance*pace > 0 ? abs(pace) : 0)
        let maximumRate = reduced ? Self.maximumReducedReleaseRate : ShelfGesturePlayback.maximumReleaseRate
        let rate = ShelfGesturePlayback.rate(fastFraction:fastFraction,upTo:maximumRate)
        let regularDuration = 0.10+0.18*magnitude
        let fastBase = 0.04
        let fastDuration = fastBase+(ShelfGesturePlayback.fastestFullReleaseDuration-fastBase)*magnitude
        let naturalDuration = regularDuration+(fastDuration-regularDuration)*fastFraction
        // A zero-tangent cubic peaks at 1.5× average speed. With an incoming
        // tangent its peak is bounded by the greater of that and entry speed.
        duration = max(reduced ? 0.10 : naturalDuration,1.5*magnitude/rate)
        // A cubic with a normalized initial slope in 0...3 and a zero final
        // slope never overshoots. A return against the last motion starts at rest.
        let entryVelocity = min(rate,max(-rate,velocity))
        initialTangent = reduced || distance == 0 ? 0 : min(3,max(0,entryVelocity*duration/distance))
    }

    func visibility(at seconds: TimeInterval) -> Double {
        if seconds >= duration { return target }
        let t = max(0,seconds/duration)
        let progress = t*t*(3-2*t) + initialTangent*t*(1-t)*(1-t)
        return from+(target-from)*progress
    }
}
