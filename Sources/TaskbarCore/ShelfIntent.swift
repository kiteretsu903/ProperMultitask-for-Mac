import Foundation

/// Epochs are independent: navigation cannot accidentally complete a presentation.
public struct ShelfIntent: Equatable, Sendable {
    public enum Lifecycle: Sendable { case stopped, running, stopping }
    public private(set) var lifecycle: Lifecycle = .stopped
    public private(set) var generation: UInt64 = 0
    public private(set) var presentationEpoch: UInt64 = 0
    public private(set) var navigationEpoch: UInt64 = 0
    public private(set) var wantsVisible = false
    public private(set) var occupied = false
    public private(set) var display: UInt32?
    public var rootPage = 0
    public var rootFocus: String?
    public var folder: String?
    public var focus: String?
    public var query = ""
    public var page = 0
    public var target = 0
    public var offset = 0.0
    public private(set) var gesture: UInt64?
    public private(set) var gestureStart = 0
    private var gestureStartOffset = 0.0
    private var gestureTravel = 0.0
    public var drag: UUID?
    public var armed: String?
    public private(set) var launch: UUID?
    private var searchOrigin: Bookmark?
    private struct Bookmark: Equatable, Sendable { let folder: String?; let page: Int; let focus: String? }
    public init() {}
    public mutating func start() { guard lifecycle == .stopped else { return }; generation &+= 1; lifecycle = .running }
    public mutating func toggle(display id: UInt32, preservingContent: Bool = false) {
        guard lifecycle == .running else { return }
        let opening = !wantsVisible || display != id
        if opening && !preservingContent { query = ""; folder = nil; rootPage = 0; rootFocus = nil; page = 0; target = 0; offset = 0; focus = nil; searchOrigin = nil }
        wantsVisible = opening; occupied = true; display = id; presentationEpoch &+= 1
        cancelPointer(); launch = nil
    }
    public mutating func dismiss(immediate: Bool) {
        wantsVisible = false; presentationEpoch &+= 1; cancelPointer(); launch = nil
        if immediate { occupied = false; display = nil }
    }
    @discardableResult public mutating func presented(epoch: UInt64) -> Bool {
        guard epoch == presentationEpoch else { return false }
        if !wantsVisible { occupied = false; display = nil }
        return true
    }
    public mutating func beginStop() { dismiss(immediate: true); lifecycle = .stopping; generation &+= 1 }
    public mutating func finishStop() { lifecycle = .stopped }
    public mutating func cancelPointer() { drag = nil; armed = nil; gesture = nil; navigationEpoch &+= 1 }
    public mutating func navigate(to value: Int, pages: Int, visual: Double) {
        armed = nil; gesture = nil; navigationEpoch &+= 1; offset = visual; target = max(0,min(max(0,pages-1),value))
    }
    public mutating func settle(epoch: UInt64) {
        guard epoch == navigationEpoch else { return }
        page = target; offset = Double(page)
        if folder == nil && query.isEmpty { rootPage = page; rootFocus = focus }
    }
    public mutating func beginGesture(visual: Double, fromPage: Int? = nil) -> UInt64 {
        armed = nil; navigationEpoch &+= 1; gesture = navigationEpoch
        gestureStart = max(0,fromPage ?? Int(visual.rounded()))
        gestureStartOffset = visual; gestureTravel = 0; offset = visual
        return navigationEpoch
    }
    public func gestureBounds(pages: Int) -> ClosedRange<Double> {
        let last = max(0,pages-1), origin = min(last,gestureStart)
        // A chain of swipes can advance its destination ahead of the visible
        // viewport. Start settling inside the bounds even in that case.
        let visible = min(Double(last),max(0,offset))
        return min(Double(max(0,origin-1)),visible)...max(Double(min(last,origin+1)),visible)
    }
    public mutating func updateGesture(_ token: UInt64, offset value: Double, pages: Int, visualCarry: Double = 0) {
        guard gesture == token else { return }
        let last = max(0,pages-1), origin = min(last,gestureStart)
        let start = min(Double(last),max(0,gestureStartOffset))
        // At an edge the viewport can stop before the user's swipe does.
        // When heading into an outermost page, count the visible distance
        // still available so a partial pullback retains the original sign.
        let minimumTravel = origin > 0 ? -1.0 : -min(1,start)
        let maximumTravel = origin < last ? 1.0 : min(1,Double(last)-start)
        gestureTravel = min(maximumTravel,max(minimumTravel,gestureTravel+(value-offset)))
        offset = min(min(Double(last),start+1),max(max(0,start-1),value+visualCarry))
    }
    public mutating func endGesture(_ token: UInt64, velocity: Double, cancelled: Bool, pages: Int, allowShortFlick: Bool = false) {
        guard gesture == token else { return }
        let distance = gestureTravel
        let destination: Int
        if cancelled { destination = gestureStart }
        else {
            let speed = velocity.isFinite ? min(6,max(-6,velocity)) : 0
            // A pullback on this side of the origin cancels, rather than crossing
            // the origin and committing the opposite page from velocity alone.
            let reversing = distance*speed < 0 && abs(speed) >= 0.35
            let projected = distance+speed*0.12
            if !reversing, (allowShortFlick || abs(distance) >= 0.018), abs(projected) >= 0.0972, projected*distance > 0 {
                destination = gestureStart+(distance > 0 ? 1 : -1)
            } else { destination = gestureStart }
        }
        navigate(to: destination,pages: pages,visual: offset)
    }
    public mutating func search(_ text: String) {
        cancelPointer()
        if query.isEmpty && !text.isEmpty { searchOrigin = Bookmark(folder: folder,page: page,focus: focus) }
        query = text
        if text.isEmpty, let origin = searchOrigin { folder = origin.folder; page = origin.page; focus = origin.focus; searchOrigin = nil }
        else { page = 0; focus = nil }
        target = page; offset = Double(page)
    }
    public mutating func openFolder(_ id: String) {
        cancelPointer(); rootPage = page; rootFocus = focus; folder = id; page = 0; target = 0; offset = 0; focus = nil
    }
    public mutating func back() { cancelPointer(); folder = nil; page = rootPage; target = page; offset = Double(page); focus = rootFocus }
    /// Recover the original scope only if no newer presentation superseded launch.
    @discardableResult public mutating func restoreFailedLaunch(_ snapshot: Self, epoch: UInt64) -> Bool {
        guard lifecycle == .running, generation == snapshot.generation,
              presentationEpoch == epoch, !wantsVisible else { return false }
        let nextPresentation = presentationEpoch &+ 1, nextNavigation = navigationEpoch
        self = snapshot
        presentationEpoch = nextPresentation; navigationEpoch = nextNavigation
        cancelPointer(); launch = nil; wantsVisible = true; occupied = true
        return true
    }
    public mutating func beginLaunch() -> UUID? { guard wantsVisible, launch == nil else { return nil }; let id = UUID(); launch = id; return id }
    public mutating func finishLaunch(_ id: UUID) -> Bool { guard launch == id, wantsVisible else { return false }; launch = nil; return true }
}
