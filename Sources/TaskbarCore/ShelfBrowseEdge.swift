import Foundation

/// Snapshot at the beginning of a fresh gesture. Reaching an edge later in the
/// same gesture cannot change its owner into a root-mode transition.
public struct ShelfBrowseEdgeOrigin: Equatable, Sendable {
    public let mode: ShelfBrowseMode
    public let page: Int
    public let pages: Int
    public let settled: Bool
    public init(mode:ShelfBrowseMode,page:Int,pages:Int,settled:Bool) {
        self.mode = mode; self.page = page; self.pages = pages; self.settled = settled
    }
    public func neighbor(for displacement:Double) -> ShelfBrowseMode? {
        guard settled, displacement != 0 else { return nil }
        let direction = displacement > 0 ? 1 : -1
        guard direction < 0 ? page == 0 : page == pages-1 else { return nil }
        let modes = ShelfBrowseMode.allCases, index = modes.firstIndex(of:mode)!+direction
        return modes.indices.contains(index) ? modes[index] : nil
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

public struct ShelfBrowseBookmark: Equatable, Sendable {
    public var page: Int
    public var focus: String?
    public var listOffset: Double
    public init(page:Int,focus:String?,listOffset:Double = 0) {
        self.page = page; self.focus = focus; self.listOffset = listOffset
    }
}

/// A preview owns one adjacent destination and two immutable bookmarks. It has
/// no persistence or focus side effects; a matching session can commit once.
public struct ShelfBrowseEdgeTransition: Sendable {
    public let epoch: UInt64
    public let source: ShelfBrowseMode
    public let target: ShelfBrowseMode
    public let sourceBookmark: ShelfBrowseBookmark
    public let targetBookmark: ShelfBrowseBookmark
    public let direction: Double
    public private(set) var travel = 0.0
    public private(set) var finished = false
    public var progress: Double { min(1,max(0,travel*direction)*4) }
    public init(epoch:UInt64,source:ShelfBrowseMode,target:ShelfBrowseMode,
                sourceBookmark:ShelfBrowseBookmark,targetBookmark:ShelfBrowseBookmark) {
        let modes = ShelfBrowseMode.allCases
        precondition(abs(modes.firstIndex(of:target)!-modes.firstIndex(of:source)!) == 1)
        self.epoch = epoch; self.source = source; self.target = target
        self.sourceBookmark = sourceBookmark; self.targetBookmark = targetBookmark
        direction = modes.firstIndex(of:target)! > modes.firstIndex(of:source)! ? 1 : -1
    }
    public mutating func update(displacement:Double) {
        guard !finished else { return }
        travel += displacement
    }
    public mutating func finish(epoch:UInt64,velocity:Double,cancelled:Bool,allowShortFlick:Bool = false) -> ShelfBrowseMode? {
        guard self.epoch == epoch, !finished else { return nil }
        finished = true
        guard !cancelled,
              Double(ShelfSwipeDecision.step(distance:travel,velocity:velocity,allowShortFlick:allowShortFlick)) == direction else { return nil }
        return target
    }
}
