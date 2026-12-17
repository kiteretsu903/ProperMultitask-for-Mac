import Foundation

/// One planar pose shared by direct manipulation and prepared CA playback.
public enum ShelfBrowseMotion {
    public static let span = 0.34
    public static let maxOverpull = 0.08
    public struct Pose: Equatable, Sendable {
        public let x: Double
        public let opacity: Double
        public let blur: Double
    }
    private static func smooth(_ a:Double,_ b:Double,_ p:Double) -> Double {
        let t = min(1,max(0,(p-a)/(b-a)))
        return t*t*(3-2*t)
    }
    public static func pose(progress:Double,incoming:Bool,reduced:Bool) -> Pose {
        let p = max(0,progress), c = min(1,p)
        let alpha = incoming ? smooth(0,0.82,c) : 1-smooth(0,0.78,c)
        let blur = reduced ? 0 : 6*(incoming ? 1-smooth(0.35,1,c) : smooth(0,0.65,c))
        return Pose(x:reduced ? 0 : (incoming ? p-1 : p),opacity:alpha,blur:blur)
    }
}

/// Snapshot at the beginning of a fresh gesture. Reaching an edge later in the
/// same gesture cannot change its owner into a root-mode transition.
public struct ShelfBrowseEdgeOrigin: Equatable, Sendable {
    public let mode: ShelfBrowseMode
    public let targetPage: Int
    public let pages: Int
    public init(mode:ShelfBrowseMode,targetPage:Int,pages:Int) {
        self.mode = mode; self.targetPage = targetPage; self.pages = max(1,pages)
    }
    public func neighbor(for displacement:Double) -> ShelfBrowseMode? {
        guard displacement != 0 else { return nil }
        let direction = displacement > 0 ? 1 : -1
        guard direction < 0 ? targetPage <= 0 : targetPage >= pages-1 else { return nil }
        return mode.neighbor(step:direction)
    }
}

public struct ShelfBrowseGestureOwner: Sendable {
    public enum Owner: Equatable, Sendable {
        case pending, pages, vertical
        case mode(ShelfBrowseMode)
    }
    public private(set) var owner: Owner = .pending
    private let origin: ShelfBrowseEdgeOrigin?
    public init(origin:ShelfBrowseEdgeOrigin?) { self.origin = origin }
    @discardableResult public mutating func claim(axis:ShelfGestureInput.Axis,displacement:Double) -> Owner {
        guard owner == .pending else { return owner }
        switch axis {
        case .pending: break
        case .vertical: owner = .vertical
        case .horizontal:
            if displacement != 0 {
                owner = origin?.neighbor(for:displacement).map(Owner.mode) ?? .pages
            }
        }
        return owner
    }
}

/// A preview owns one adjacent destination. It has no persistence or focus side effects.
public struct ShelfBrowseEdgeTransition: Sendable {
    public let target: ShelfBrowseMode
    public let direction: Double
    public private(set) var travel = 0.0
    public var unsignedTravel: Double { travel*direction }
    public init(source:ShelfBrowseMode,target:ShelfBrowseMode,travel initialTravel:Double = 0) {
        let modes = ShelfBrowseMode.allCases
        precondition(abs(modes.firstIndex(of:target)!-modes.firstIndex(of:source)!) == 1)
        self.target = target
        direction = modes.firstIndex(of:target)! > modes.firstIndex(of:source)! ? 1 : -1
        let limit = ShelfBrowseMotion.span+ShelfBrowseMotion.maxOverpull
        travel = min(limit,max(0,initialTravel))*direction
    }
    public mutating func update(displacement:Double) {
        let signed = travel*direction, step = displacement*direction
        if step <= 0 {
            // Pullback moves 1:1 with zero reversal debt.
            travel = max(0,signed+step)*direction
            return
        }
        let span = ShelfBrowseMotion.span, maxOver = ShelfBrowseMotion.maxOverpull
        if signed < span {
            let linearRoom = span-signed
            if step <= linearRoom {
                travel = (signed+step)*direction
            } else {
                let damped = min(maxOver,(step-linearRoom)*0.45)
                travel = (span+damped)*direction
            }
        } else {
            let remaining = max(0,maxOver-(signed-span))
            let damped = remaining > 0 ? min(remaining,step*(remaining/maxOver)*0.45) : 0
            travel = (signed+damped)*direction
        }
    }
    public func finish(velocity:Double) -> ShelfBrowseMode? {
        Double(ShelfSwipeDecision.step(distance:travel,velocity:velocity)) == direction ? target : nil
    }
}

public struct ShelfOuterEdgeBounce: Equatable, Sendable {
    public static let maxOffset = 0.045
    public static let resistance = 0.34
    public static let maxRawPull = 0.28
    public let direction: Double
    private var rawPull: Double?
    public private(set) var offset = 0.0
    public var signedOffset: Double { offset*direction }

    public static func damped(_ raw: Double) -> Double {
        let r = max(0,raw)
        return (maxOffset*resistance*r)/(maxOffset+resistance*r)
    }
    public static func inverseDamped(_ offset: Double) -> Double {
        let clamped = min(damped(maxRawPull),max(0,offset))
        return (maxOffset*clamped)/max(1e-9,resistance*(maxOffset-clamped))
    }
    public init(direction: Double, initialOffset: Double = 0) {
        precondition(direction == 1 || direction == -1)
        self.direction = direction
        offset = min(Self.damped(Self.maxRawPull),max(0,initialOffset))
    }
    @discardableResult public mutating func update(displacement: Double) -> Double {
        let delta = displacement*direction
        // Only outward movement in this gesture builds up resistance to reversal.
        if rawPull == nil, delta <= 0 {
            let next = offset+delta
            offset = max(0,next)
            return min(0,next)*direction
        }
        let next = (rawPull ?? Self.inverseDamped(offset))+delta
        let pull = min(Self.maxRawPull,max(0,next))
        rawPull = pull
        offset = Self.damped(pull)
        return min(0,next)*direction
    }
    public func releaseMotion(rawVelocity: Double) -> ShelfPageMotion {
        let signedVelocity = rawVelocity*direction
        let slope = signedVelocity >= 0 ? Self.resistance*pow(1-offset/Self.maxOffset,2) : Self.resistance
        let bounds: ClosedRange<Double> = direction > 0 ? 0...Self.maxOffset : (-Self.maxOffset)...0
        return ShelfPageMotion(position:signedOffset,velocity:rawVelocity*slope,target:0,bounds:bounds)
    }
}
