import Foundation

enum ShelfPinchDirection: String, Sendable { case inward, outward }
struct ShelfPinchContact { let id: Int; let x: Double; let y: Double }
struct ShelfPinchSnapshot: Equatable, Sendable {
    enum Phase: Sendable { case tracking, ended, cancelled }
    var token: UInt = 0
    var direction: ShelfPinchDirection?
    var ownsGesture = false
    var trigger: ShelfPinchDirection?
    var amount = 0.0
    var velocity = 0.0
    var phase: Phase = .tracking
}

/// Recognition uses changing radial spread, never the scrolling inversion flag.
/// Any extra finger, replaced identity or overlapping device blocks the entire
/// contact session until every participating device has lifted.
struct ShelfPinchRecognizer {
    private var devices: [UInt:Int] = [:]
    private var baseline: [ShelfPinchContact] = []
    private var center = (x:0.0,y:0.0)
    private var radius = 0.0
    private var blocked = false
    private var fired = false
    private var visibleAtStart = false
    private var inwardAtStart = true
    private var outwardAtStart = true
    private var previousTime: Double?
    private var motionTime: Double?
    private(set) var snapshot = ShelfPinchSnapshot()
    mutating func reset() { self = .init() }
    var isBlocked: Bool { blocked }
    var hasContacts: Bool { !devices.isEmpty }
    mutating func cancelUntilLift() {
        guard hasContacts else { reset(); return }
        blocked = true; snapshot = .init()
    }
    mutating func retainDevices(_ available: Set<UInt>) {
        devices = devices.filter { available.contains($0.key) }
        if devices.isEmpty { reset() }
    }
    mutating func receive(device: UInt, contacts: [ShelfPinchContact], time: Double, visible: Bool, inwardAllowed: Bool = true, outwardAllowed: Bool = true) -> ShelfPinchSnapshot {
        snapshot.trigger = nil
        if contacts.isEmpty, devices[device] == nil, hasContacts { return snapshot }
        if devices.isEmpty, !contacts.isEmpty {
            visibleAtStart = visible; inwardAtStart = inwardAllowed; outwardAtStart = outwardAllowed
        }
        devices[device] = contacts.count
        devices = devices.filter { $0.value > 0 }
        if devices.isEmpty { reset(); return snapshot }
        guard devices.count == 1 else { blocked = true; snapshot.direction = nil; snapshot.ownsGesture = false; return snapshot }
        guard time.isFinite, contacts.allSatisfy({ $0.x.isFinite && $0.y.isFinite && (0...1).contains($0.x) && (0...1).contains($0.y) }),
              Set(contacts.map(\.id)).count == contacts.count else { blocked = true; snapshot = .init(); return snapshot }
        if let previousTime, time < previousTime || time-previousTime > 0.5 { blocked = true }
        previousTime = time
        if contacts.count > 4 { blocked = true }
        guard !blocked else { snapshot.direction = nil; snapshot.ownsGesture = false; return snapshot }
        if snapshot.phase == .ended {
            if !Set(contacts.map(\.id)).isSubset(of:Set(baseline.map(\.id))) { blocked = true; snapshot = .init() }
            return snapshot
        }
        if snapshot.direction != nil, contacts.count < 4 {
            if !Set(contacts.map(\.id)).isSubset(of:Set(baseline.map(\.id))) { blocked = true; snapshot = .init() }
            else { snapshot = releaseSnapshot(at:time); snapshot.phase = .ended }
            return snapshot
        }
        if baseline.isEmpty {
            guard contacts.count == 4 else { return snapshot }
            baseline = contacts.sorted { $0.id < $1.id }
            center = Self.center(baseline); radius = Self.radius(baseline,center:center)
            if radius < 0.07 { blocked = true }
            return snapshot
        }
        guard contacts.count == 4, Set(contacts.map(\.id)) == Set(baseline.map(\.id)) else {
            blocked = true; snapshot.direction = nil; snapshot.ownsGesture = false; return snapshot
        }
        let current = Self.center(contacts), spread = Self.radius(contacts,center:current)
        let drift = hypot(current.x-center.x,(current.y-center.y)*0.65)
        // A directional swipe translates the centroid; a pinch changes spread.
        guard drift <= max(0.04,radius*0.35) else {
            blocked = true; snapshot.direction = nil; snapshot.ownsGesture = false; return snapshot
        }
        let change = (spread-radius)/radius
        if snapshot.direction == nil, abs(change) >= 0.035 {
            let direction: ShelfPinchDirection = change < 0 ? .inward : .outward
            snapshot.direction = direction
            snapshot.ownsGesture = direction == .inward ? inwardAtStart : visibleAtStart && outwardAtStart
        }
        if let direction = snapshot.direction {
            let previous = snapshot.amount
            snapshot.amount = min(1,max(0,(direction == .inward ? -change : change)/max(0.30,0.025/radius)))
            snapshot.velocity = motionTime.map { min(8,max(-8,(snapshot.amount-previous)/max(0.008,time-$0))) } ?? 0
            motionTime = time
            if !fired, (direction == .inward ? -change : change) >= 0.20, abs(spread-radius) >= 0.025 {
                fired = true
                if snapshot.ownsGesture { snapshot.trigger = direction }
            }
        }
        return snapshot
    }
    func releaseSnapshot(at time: Double) -> ShelfPinchSnapshot {
        var value = snapshot
        if snapshot.phase != .ended, let motionTime, !time.isFinite || time-motionTime > 0.10 { value.velocity = 0 }
        return value
    }
    private static func center(_ points: [ShelfPinchContact]) -> (x:Double,y:Double) {
        (points.map(\.x).reduce(0,+)/Double(points.count),points.map(\.y).reduce(0,+)/Double(points.count))
    }
    private static func radius(_ points: [ShelfPinchContact],center: (x:Double,y:Double)) -> Double {
        points.map { hypot($0.x-center.x,($0.y-center.y)*0.65) }.reduce(0,+)/Double(points.count)
    }
}

extension Settings {
    var shelfGestureEnabled: Bool {
        get { defaults.bool(forKey:"shelfGestureEnabled") }
        set { defaults.set(newValue,forKey:"shelfGestureEnabled"); changed?() }
    }
}
