import AppKit
import TaskbarCore

/// Independent center and size responses fitted to 60 Hz App Library footage.
/// Rescale the entire reference timeline, including the cubic landing.
enum ShelfSpring {
    struct Pose {
        let position, size: Double
    }

    static let openingInteractionDelay = 0.55
    static func duration(closing:Bool) -> Double { closing ? 0.775 : 0.80 }

    // Follow the fitted spring, then join its position and velocity to a
    // cubic that coasts to rest. No late acceleration to meet a deadline.
    private static func spring(_ time:Double, duration:Double, omega:Double, damping:Double) -> Double {
        let tail = 0.20
        let join = duration-tail
        let t = min(time,join)*omega
        let k = sqrt(abs(damping*damping-1))
        let sine = (damping < 1 ? sin(t*k) : sinh(t*k))/k
        let cosine = damping < 1 ? cos(t*k) : cosh(t*k)
        let decay = exp(-damping*t)
        let value = 1-decay*(cosine+damping*sine)
        guard time > join else { return value }
        let velocity = omega*decay*sine
        let u = (time-join)/tail
        return value+(1-value)*u*u*(3-2*u)+velocity*tail*u*(1-u)*(1-u)
    }

    static func travel(from:Double,prior:Double,to:Double,progress:Double,
                       elapsed:Double,referenceTime:Double,fraction:Double) -> Double {
        // Preserve the incoming velocity in wall-clock units, even at a new rate.
        let velocity = (from-prior)*120
        let carry = velocity*elapsed*exp(-22*referenceTime)*(1-fraction)
        return min(1,max(0,from+(to-from)*progress+carry))
    }

    private static func response(at time:Double,closing:Bool) -> Pose {
        let duration = Self.duration(closing:closing)
        return Pose(position:spring(time,duration:duration,omega:closing ? 15.729 : 11.879,damping:closing ? 1.0688 : 0.9583),
                    size:spring(time,duration:duration,omega:closing ? 13.168 : 12.551,damping:closing ? 1.0258 : 0.9905))
    }

    // A fresh Scale launch leaves Apps along the return path in reverse.
    // Compress the long settling tail, then match the original spring with
    // zero blend velocity at both ends. Fast playback uses the same poses.
    static let scaleOpening: [Pose] = {
        let origin = Pose(position:0,size:0)
        let duration = Self.duration(closing:false)
        var poses = samples(closing:false,duration:duration,from:origin,prior:origin)
        for i in poses.indices {
            let time = duration*Double(i)/Double(poses.count-1)
            guard time < 0.20 else { break }
            let stretch = 1+time/0.12
            let back = response(at:Self.duration(closing:true)/(stretch*stretch),closing:true)
            let blend = ShelfFolderMorph.fade(time,from:1.0/30,to:0.20)
            let position = 1-back.position, size = 1-back.size
            poses[i] = Pose(position:position+(poses[i].position-position)*blend,
                            size:size+(poses[i].size-size)*blend)
        }
        return poses
    }()

    static func samples(closing:Bool,duration:Double,from:Pose,prior:Pose) -> [Pose] {
        let reference = Self.duration(closing:closing)
        let steps = Int(ceil(reference*120))
        return (0...steps).map { i in
            let time = reference*Double(i)/Double(steps)
            let fraction = time/reference
            let progress = response(at:time,closing:closing)
            func value(_ key:KeyPath<Pose,Double>) -> Double {
                travel(from:from[keyPath:key],prior:prior[keyPath:key],to:closing ? 0 : 1,
                       progress:progress[keyPath:key],elapsed:duration*fraction,referenceTime:time,fraction:fraction)
            }
            return Pose(position:value(\.position),size:value(\.size))
        }
    }

    static func track(_ key:String,values:[Any],duration:Double) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath:key)
        animation.values = values
        animation.calculationMode = .linear
        animation.duration = duration
        return animation
    }
}

extension ShelfAnimation {
    var usesScale: Bool { self == .scale || self == .scaleFast }
}

final class ShelfRevealMotion {
    var start: CFTimeInterval
    let duration: Double
    let reduced, spatial, closing, fullTravel: Bool
    let poses: [ShelfSpring.Pose]

    init(animation:ShelfAnimation,closing:Bool,reduced:Bool,from:Double,previous:ShelfRevealMotion?) {
        let now = CACurrentMediaTime()
        start = now
        self.reduced = reduced
        self.closing = closing
        spatial = animation.usesScale
        if reduced {
            fullTravel = false
            duration = 0.10
            poses = (0...12).map { i in
                let p = from+((closing ? 0.0 : 1.0)-from)*ShelfReveal.ease(Double(i)/12)
                return .init(position:p,size:p)
            }
        } else {
            let rate = animation.usesGenie ? 1 : animation.playbackRate
            duration = ShelfSpring.duration(closing:closing)/rate
            let source = previous?.sample(at:now) ?? .init(position:from,size:from)
            let prior = previous?.sample(at:now-1.0/120) ?? source
            let endpoint = closing ? 1.0 : 0.0
            fullTravel = source.position == endpoint && source.size == endpoint &&
                prior.position == endpoint && prior.size == endpoint
            poses = spatial && !closing && fullTravel ? ShelfSpring.scaleOpening :
                ShelfSpring.samples(closing:closing,duration:duration,from:source,prior:prior)
        }
    }

    func sample(at time:CFTimeInterval) -> ShelfSpring.Pose {
        let index = min(1,max(0,(time-start)/duration))*Double(poses.count-1)
        let i = min(Int(index),poses.count-2)
        let a = poses[i], b = poses[i+1], t = index-Double(i)
        return .init(position:a.position+(b.position-a.position)*t,size:a.size+(b.size-a.size)*t)
    }
}
