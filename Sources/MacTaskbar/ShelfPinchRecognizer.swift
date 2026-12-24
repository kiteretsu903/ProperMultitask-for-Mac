import Foundation

enum ShelfPinchDirection: String, Sendable { case inward, outward }
struct ShelfPinchContact { let id: Int; let x: Double; let y: Double }

/// The opening target and release decision share input-space landmarks.
/// Recognition/ownership and the outward-close threshold remain independent.
enum ShelfPinchOpening {
    static let fullTravel = 0.40
    static let retreatMargin = 0.08
    static let retreatBoundary = fullTravel-retreatMargin

    static func retains(_ confirmed: Bool, at amount: Double) -> Bool {
        // Radial geometry can put an exact boundary a few ulps below itself.
        amount+1e-12 >= (confirmed ? retreatBoundary : fullTravel)
    }
}

struct ShelfPinchSnapshot: Equatable, Sendable {
    enum Phase: Sendable { case tracking, ended, cancelled }
    static let commitAmount = 0.65
    var token: UInt = 0
    var direction: ShelfPinchDirection?
    var ownsGesture = false
    var awaitingSwipeArbitration = false
    var amount = 0.0
    var velocity = 0.0
    var phase: Phase = .tracking
    var releasePaceVelocity: Double?
    var releaseMotion: ShelfPinchReleaseMotion?
    // Preserve travel beyond the commit endpoint without changing its contract.
    var rawAmount: Double?
    // Presentation-only radial motion, independent of clipped commit velocity.
    var rawVelocity: Double?
    var inputTime: Double?
    // Callback receipt uses systemUptime; the hardware's inputTime has its own
    // epoch and must not be subtracted directly from application timestamps.
    var receivedTime: Double?
    var terminalReceivedTime: Double?
    // Hardware snapshots carry the hysteresis state through partial lift and
    // delivery delays. Direct/synthetic snapshots have no history to retain.
    var openingConfirmed: Bool?
    var commitsOnRelease: Bool {
        if direction == .inward {
            return openingConfirmed ?? ShelfPinchOpening.retains(false,at:rawAmount ?? amount)
        }
        return amount >= Self.commitAmount || (amount >= 0.35 && velocity > 1.6)
    }
    var releasesVisible: Bool { direction == .inward ? commitsOnRelease : !commitsOnRelease }
    func isOlderTracking(than previous: Self) -> Bool {
        guard token == previous.token, phase == .tracking, previous.phase == .tracking else { return false }
        if let time = inputTime, let oldTime = previous.inputTime, time != oldTime { return time < oldTime }
        if let received = receivedTime, let oldReceived = previous.receivedTime { return received < oldReceived }
        return false
    }
}

private struct ShelfPinchReleasePace {
    private typealias Frame = (amount: Double, time: Double)
    private static let lifetime = 0.10
    // Ignore small changes in spread, including a slight rebound before lift.
    private static let minimumTravel = 0.025
    private static let stationaryTravel = minimumTravel/4
    private static let stationaryInterval = 0.025
    private var previous: Frame?
    private var anchor: Frame?
    private var extremum: Frame?
    private var stationarySince: Frame?
    private var recent: [(time: Double, velocity: Double)] = []

    mutating func observe(amount: Double, at time: Double) {
        guard let previous, var start = anchor else {
            self.previous = (amount,time)
            anchor = (amount,time)
            return
        }
        guard time > previous.time else { return }
        defer { self.previous = (amount,time) }
        let rest = stationarySince ?? previous
        if abs(amount-rest.amount) < Self.stationaryTravel {
            stationarySince = rest
            if time-rest.time >= Self.stationaryInterval {
                // Rebase the next speed measurement without refreshing the peak.
                anchor = (amount,time)
                if let last = recent.last, abs(amount-(extremum?.amount ?? amount)) < Self.minimumTravel,
                   time-last.time <= Self.lifetime { extremum = (amount,time) }
                return
            }
        } else {
            stationarySince = nil
        }
        if time-start.time > Self.lifetime {
            start = previous
            // Start timing again when movement resumes after a hold.
            if abs(amount-start.amount) >= Self.stationaryTravel { anchor = start }
        }
        // A reversal is measured from the true turning point, even if the
        // last advance was too small to count as a new velocity sample.
        if let extremum, let last = recent.last, time-last.time <= Self.lifetime {
            let displacement = amount-extremum.amount
            if displacement*last.velocity >= 0 { self.extremum = (amount,time) }
            else if abs(displacement) >= Self.minimumTravel { start = extremum }
        }
        let travel = amount-start.amount
        guard abs(travel) >= Self.minimumTravel else { return }
        let velocity = min(8,max(-8,travel/max(0.008,time-start.time)))
        // A real reversal starts a new window even if the displayed progress
        // is still at its endpoint. Otherwise keep the strongest recent speed.
        recent.removeAll { time-$0.time > Self.lifetime }
        if recent.last?.velocity.sign != velocity.sign {
            recent.removeAll(keepingCapacity:true)
            extremum = (amount,time)
        }
        recent.append((time,velocity))
        anchor = (amount,time)
    }

    func velocity(at time: Double) -> Double {
        var velocity = 0.0
        for sample in recent.reversed() {
            guard time.isFinite, time >= sample.time, time-sample.time <= Self.lifetime else { break }
            if abs(sample.velocity) > abs(velocity) { velocity = sample.velocity }
        }
        return velocity
    }
}

/// Recognition uses changing radial spread, never the scrolling inversion flag.
/// Any extra finger, replaced identity or overlapping device blocks the entire
/// contact session until every participating device has lifted.
struct ShelfPinchRecognizer {
    private struct ContactIDSet: Equatable {
        private var mask: UInt64 = 0
        private var overflow: [Int] = []
        private(set) var hasDuplicates = false
        init() {}
        init(_ contacts: [ShelfPinchContact]) {
            for contact in contacts {
                let id = contact.id
                if id >= 0 && id < 64 {
                    let bit = UInt64(1) &<< UInt64(id)
                    if mask & bit != 0 { hasDuplicates = true }
                    mask |= bit
                } else {
                    if overflow.contains(id) { hasDuplicates = true }
                    else { overflow.append(id); overflow.sort() }
                }
            }
        }
        func isSubset(of other: ContactIDSet) -> Bool {
            guard (mask & ~other.mask) == 0 else { return false }
            return overflow.allSatisfy { other.overflow.contains($0) }
        }
    }
    private var devices: [UInt:Int] = [:]
    private var baseline: [ShelfPinchContact] = []
    private var baselineIDs = ContactIDSet()
    private var center = (x:0.0,y:0.0)
    private var radius = 0.0
    private var blocked = false
    private var visibleAtStart = false
    private var inwardAtStart = true
    private var outwardAtStart = true
    private var confirmedPinch = false
    private var previousTime: Double?
    private var motionTime: Double?
    private var lastMovementTime: Double?
    private var lastRawMovementTime: Double?
    private var releasePace = ShelfPinchReleasePace()
    private var motionHistory = ShelfPinchMotionHistory()
    private static let releaseVelocityLifetime = 0.10
    private(set) var snapshot = ShelfPinchSnapshot()
    mutating func reset() { self = .init() }
    var isBlocked: Bool { blocked }
    var hasContacts: Bool { !devices.isEmpty }
    func hasContacts(on device: UInt) -> Bool { devices[device] != nil }
    mutating func cancelUntilLift() {
        guard hasContacts else { reset(); return }
        blocked = true; snapshot = .init()
    }
    mutating func retainDevices(_ available: Set<UInt>) {
        devices = devices.filter { available.contains($0.key) }
        if devices.isEmpty { reset() }
    }
    mutating func receive(device: UInt, contacts: [ShelfPinchContact], time: Double, visible: Bool, inwardAllowed: Bool = true, outwardAllowed: Bool = true) -> ShelfPinchSnapshot {
        if contacts.isEmpty, devices[device] == nil, hasContacts { return snapshot }
        if devices.isEmpty, !contacts.isEmpty {
            visibleAtStart = visible; inwardAtStart = inwardAllowed; outwardAtStart = outwardAllowed
        }
        devices[device] = contacts.count
        devices = devices.filter { $0.value > 0 }
        if devices.isEmpty { reset(); return snapshot }
        guard devices.count == 1 else { blocked = true; snapshot.direction = nil; snapshot.ownsGesture = false; return snapshot }
        guard time.isFinite, contacts.allSatisfy({ $0.x.isFinite && $0.y.isFinite && (0...1).contains($0.x) && (0...1).contains($0.y) }) else {
            blocked = true; snapshot = .init(); return snapshot
        }
        let contactIDs = ContactIDSet(contacts)
        guard !contactIDs.hasDuplicates else { blocked = true; snapshot = .init(); return snapshot }
        if let previousTime, time < previousTime || time-previousTime > 0.5 { blocked = true }
        previousTime = time
        if contacts.count > 5 { blocked = true }
        guard !blocked else { snapshot.direction = nil; snapshot.ownsGesture = false; return snapshot }
        if snapshot.phase == .ended {
            if !contactIDs.isSubset(of:baselineIDs) { blocked = true; snapshot = .init() }
            return snapshot
        }
        if snapshot.direction != nil, contacts.count < baseline.count {
            if !contactIDs.isSubset(of:baselineIDs) { blocked = true; snapshot = .init() }
            else { snapshot = releaseSnapshot(at:time); snapshot.phase = .ended }
            return snapshot
        }
        if baseline.isEmpty {
            guard contacts.count == 4 || contacts.count == 5 else { return snapshot }
            baseline = contacts.sorted { $0.id < $1.id }
            baselineIDs = ContactIDSet(baseline)
            center = Self.center(baseline); radius = Self.radius(baseline,center:center)
            motionTime = time
            releasePace.observe(amount:0,at:time)
            motionHistory.observe(position:0,time:time)
            if radius < 0.07 { blocked = true }
            return snapshot
        }
        if snapshot.direction == nil, baseline.count == 4, contacts.count == 5,
           baselineIDs.isSubset(of:contactIDs) {
            baseline = contacts.sorted { $0.id < $1.id }
            baselineIDs = ContactIDSet(baseline)
            center = Self.center(baseline); radius = Self.radius(baseline,center:center)
            motionTime = time
            releasePace = ShelfPinchReleasePace()
            motionHistory = ShelfPinchMotionHistory()
            releasePace.observe(amount:0,at:time)
            motionHistory.observe(position:0,time:time)
            if radius < 0.07 { blocked = true }
            return snapshot
        }
        guard contacts.count == baseline.count, contactIDs == baselineIDs else {
            blocked = true; snapshot.direction = nil; snapshot.ownsGesture = false; return snapshot
        }
        let current = Self.center(contacts), spread = Self.radius(contacts,center:current)
        let drift = hypot(current.x-center.x,(current.y-center.y)*0.65)
        let change = (spread-radius)/radius
        let travel = max(0.30,0.025/radius)
        let radialDirection: ShelfPinchDirection = change < 0 ? .inward : .outward
        let eligible = radialDirection == .inward ? inwardAtStart : visibleAtStart && outwardAtStart
        // Thumb and fingers can move unevenly in either direction. Require strong
        // radial evidence before ignoring translation, then keep tracking
        // spread (including a deliberate reversal) for those same contacts.
        if drift > max(0.04,radius*0.35), !confirmedPinch {
            let strongRadialMotion = eligible && (snapshot.direction == nil || snapshot.direction == radialDirection)
                && abs(change) >= ShelfPinchSnapshot.commitAmount*travel
            guard strongRadialMotion,
                  abs(spread-radius) > drift || hasAnchoredRadialMotion(contacts,direction:radialDirection) else {
                blocked = true; snapshot.direction = nil; snapshot.ownsGesture = false; return snapshot
            }
        }
        defer { motionTime = time }
        releasePace.observe(amount:change/travel,at:time)
        motionHistory.observe(position:change/travel,time:time)
        if snapshot.direction == nil, abs(change) >= 0.035 {
            snapshot.direction = radialDirection
            snapshot.ownsGesture = eligible
        }
        if let direction = snapshot.direction {
            let previous = snapshot.amount
            let previousRaw = snapshot.rawAmount ?? 0
            let rawAmount = max(0,(direction == .inward ? -change : change)/travel)
            let interval = max(0.008,time-(motionTime ?? time))
            let radialSpeed = min(8,max(-8,(rawAmount-previousRaw)/interval))
            let blend = 1-exp(-interval/0.012)
            snapshot.rawVelocity = (snapshot.rawVelocity ?? 0)+(radialSpeed-(snapshot.rawVelocity ?? 0))*blend
            snapshot.inputTime = time
            if rawAmount != previousRaw { lastRawMovementTime = time }
            snapshot.rawAmount = rawAmount
            snapshot.amount = min(1,rawAmount)
            if direction == .inward {
                snapshot.openingConfirmed = ShelfPinchOpening.retains(snapshot.openingConfirmed ?? false,at:rawAmount)
            }
            // A duplicate frame just before lift must not erase a fresh flick.
            // A direction change replaces its velocity, and a hold expires it.
            if snapshot.amount != previous {
                snapshot.velocity = motionTime.map { min(8,max(-8,(snapshot.amount-previous)/max(0.008,time-$0))) } ?? 0
                lastMovementTime = time
            } else if let lastMovementTime, time-lastMovementTime > Self.releaseVelocityLifetime {
                snapshot.velocity = 0
            }
            if snapshot.ownsGesture, snapshot.amount >= ShelfPinchSnapshot.commitAmount {
                confirmedPinch = true
            }
        }
        return snapshot
    }
    func releaseSnapshot(at time: Double) -> ShelfPinchSnapshot {
        var value = snapshot
        guard value.phase != .ended else { return value }
        if let direction = value.direction {
            let velocity = releasePace.velocity(at:time)
            value.releasePaceVelocity = direction == .inward ? -velocity : velocity
            value.releaseMotion = motionHistory.release(at:time,inward:direction == .inward)
        }
        if let lastMovementTime,
           !time.isFinite || time-lastMovementTime > Self.releaseVelocityLifetime { value.velocity = 0 }
        if let lastRawMovementTime,
           !time.isFinite || time-lastRawMovementTime > Self.releaseVelocityLifetime { value.rawVelocity = 0 }
        return value
    }
    private static func center(_ points: [ShelfPinchContact]) -> (x:Double,y:Double) {
        (points.map(\.x).reduce(0,+)/Double(points.count),points.map(\.y).reduce(0,+)/Double(points.count))
    }
    private static func radius(_ points: [ShelfPinchContact],center: (x:Double,y:Double)) -> Double {
        points.map { hypot($0.x-center.x,($0.y-center.y)*0.65) }.reduce(0,+)/Double(points.count)
    }
    private func hasAnchoredRadialMotion(_ contacts: [ShelfPinchContact], direction: ShelfPinchDirection) -> Bool {
        let current = contacts.sorted { $0.id < $1.id }
        func distance(_ first: ShelfPinchContact, _ second: ShelfPinchContact) -> Double {
            hypot(first.x-second.x,(first.y-second.y)*0.65)
        }
        // Spreading around a stationary thumb can translate the center more
        // than the radius changes. Check the shape independently of that drift.
        guard zip(baseline,current).contains(where:{ distance($0,$1) <= max(0.015,radius*0.15) }) else { return false }
        for first in 0..<baseline.count {
            for second in (first+1)..<baseline.count {
                let before = distance(baseline[first],baseline[second])
                let after = distance(current[first],current[second])
                if direction == .inward ? after > before*0.90 : after < before*1.10 { return false }
            }
        }
        return true
    }
}

extension Settings {
    var shelfGestureEnabled: Bool {
        get { defaults.object(forKey:"shelfGestureEnabled") as? Bool ?? true }
        set { defaults.set(newValue,forKey:"shelfGestureEnabled"); changed?() }
    }
}
