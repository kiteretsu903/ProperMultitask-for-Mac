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

@MainActor final class ShelfCategoryBackButton: NSButton {
    weak var canvas: ShelfCanvas?
    private var hover: DispatchWorkItem?
    override init(frame: NSRect) {
        super.init(frame:frame)
        registerForDraggedTypes([ShelfCanvas.dragType,ShelfCanvas.nonceType])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let canvas, canvas.scope != nil, canvas.browseMode == .categories, canvas.validDrag(sender) else { return [] }
        hover?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.canvas?.scope != nil, self.canvas?.draggingProjection == true else { return }
            self.hover = nil; self.canvas?.dragBack()
        }
        hover = work; DispatchQueue.main.asyncAfter(deadline:.now()+0.45,execute:work)
        return .move
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { canvas?.validDrag(sender) == true ? .move : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { cancelHover() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { false }
    func cancelHover() { hover?.cancel(); hover = nil }
}
