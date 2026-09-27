import AppKit
import TaskbarCore

/// A proposal belongs to one source, projection, scope and page. A release may
/// commit exactly that proposal, never an old folder target or insertion index.
enum ShelfDropAction {
    case place([ShelfGrid.Position])
    case insert(Int)
    case extract(ShelfGrid.Position)
    case folder(String)
}
struct ShelfDropProposal {
    let source: String
    let identities: [String]
    let scope: String?
    let page: Int
    let action: ShelfDropAction
}
struct ShelfFolderHover {
    private(set) var target: String?
    private(set) var armed = false
    private var enteredAt = 0.0
    // Acceptance is spatial. Only spring-opening an existing folder waits.
    mutating func update(_ candidate: String?, point: NSPoint, time: Double) -> Bool {
        if target != candidate { target = candidate; enteredAt = time }
        armed = candidate != nil
        return armed
    }
    func shouldOpen(at time: Double) -> Bool { armed && time-enteredAt >= 0.8 }
    func contains(_ point: NSPoint, in artwork: NSRect, target id: String) -> Bool {
        // A smaller entry zone and larger exit zone prevent boundary flicker.
        let inset: CGFloat = armed && target == id ? 0.08 : 0.20
        return artwork.insetBy(dx:artwork.width*inset,dy:artwork.height*inset).contains(point)
    }
}

/// The native drag source must outlive recycled collection cells and scope changes.
@MainActor final class ShelfNativeDragSource: NSObject, NSDraggingSource {
    var moved: ((NSPoint) -> Void)?
    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) { moved?(screenPoint) }
    let finished: () -> Void
    init(finished: @escaping () -> Void) { self.finished = finished }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { context == .withinApplication ? .move : [] }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { finished() }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
}
