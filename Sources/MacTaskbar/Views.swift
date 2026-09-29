import AppKit
import TaskbarCore

final class TaskButton: NSButton, NSDraggingSource {
    static let reorderType = NSPasteboard.PasteboardType("app.mactaskbar.window-order")
    var reorderItem: LayoutItem?
    var groupsReorderPreview = true
    private(set) var draggedItem: LayoutItem?
    var reorderStarted: (() -> Void)?
    var reorderEnded: (() -> Void)?
    private struct ReorderPreview {
        let frame: NSRect // Source-button coordinates, preserving the pointer anchor.
        let image: NSImage
    }
    private var singleReorderPreview: ReorderPreview?
    private var groupReorderPreview: ReorderPreview?
    private var reorderSession: NSDraggingSession?
    private var showingGroupReorderPreview = false
    var icon: NSImage?
    var text = ""
    var count = 1
    var isMergedApp = false
    var compactContent = false
    var roundedSquare = false
    var fillsControlWithIcon = false
    var isLaunchpadGrid = false
    private var launchpadPressActive = false
    private static let titleWidths: NSCache<NSString,NSNumber> = {
        let cache = NSCache<NSString,NSNumber>(); cache.countLimit = 1024; return cache
    }()
    static func titleWidth(_ text: String) -> CGFloat {
        // Keep a generous cached title width so focus and count changes do not resize the capsule.
        let title = text
        if let width = titleWidths.object(forKey: title as NSString) { return CGFloat(width.doubleValue) }
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12,weight: .semibold)
        // NSTextField intrinsic width omits the cell's horizontal text padding.
        let width = ceil(label.cell!.cellSize.width) + 42
        titleWidths.setObject(NSNumber(value: Double(width)),forKey: title as NSString)
        return width
    }
    var selected = false
    func setSelectionFeedback(_ value: Bool) {
        setWindowStateFeedback(selected: value,parked: parked)
    }
    func setWindowStateFeedback(selected: Bool,parked: Bool) {
        guard self.selected != selected || self.parked != parked else { return }
        self.selected = selected; self.parked = parked
        controlSurface?.update(button: self)
    }
    var parked = false
    var hovered = false
    private(set) var style = TaskbarStyle()
    var floating: Bool { style.layout.isFloating }
    private var controlSurface: ControlSurface?
    var clicked: (() -> Void)?
    var enter: (() -> Void)?
    var leave: (() -> Void)?
    var fileDragEntered: (() -> Void)?
    var fileDragActivate: (() -> Void)? {
        didSet {
            if fileDragActivate == nil { unregisterDraggedTypes(); endFileDrag() }
            else if oldValue == nil { registerForDraggedTypes([.fileURL]) }
        }
    }
    private var fileDragHover = FileDragHover()
    private(set) var fileDragActive = false
    var context: (() -> NSMenu)?
    private var tracking: NSTrackingArea?
    init() {
        super.init(frame: .zero)
        clipsToBounds = false
        isBordered = false; bezelStyle = .regularSquare; focusRingType = .none
        setButtonType(.momentaryPushIn)
        target = self; action = #selector(invoke)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }
    func applyStyle(_ style: TaskbarStyle) {
        self.style = style
        isBordered = false; title = ""; image = nil
        if controlSurface == nil {
            let surface = ControlSurface(frame: bounds)
            surface.setAccessibilityElement(false); addSubview(surface); controlSurface = surface
        }
        controlSurface?.update(button: self)
        needsDisplay = true
    }
    var hasFrostSurface: Bool { controlSurface?.usesNativeFrost == true }
    var usesNativeFrost: Bool { hasFrostSurface }
    var hasRoundedSurface: Bool { controlSurface?.superview === self }
    var iconRect: NSRect? {
        guard let icon = controlSurface?.iconView, let window else { return nil }
        return window.convertToScreen(icon.convert(icon.bounds,to: nil))
    }
    override func highlight(_ flag: Bool) {
        super.highlight(flag); controlSurface?.update(button: self)
    }
    @objc private func invoke() { clicked?() }
    override func mouseDown(with event: NSEvent) {
        guard (window as? BarPanel)?.isSettlingLayout != true else { return }
        if isLaunchpadGrid && reorderItem == nil {
            // NSButton's synchronous tracking loop stalls main-queue work and
            // display-link delivery while the next toggle is held. Let the
            // normal event loop deliver the drag/up instead, preserving release
            // activation and leaving capsule drag/reorder behavior unchanged.
            guard isEnabled else { return }
            launchpadPressActive = true
            highlight(true)
            return
        }
        guard reorderItem != nil else { super.mouseDown(with: event); return }
        // NSButton normally consumes mouseDragged in its own tracking loop.
        // Keep ordinary click-on-release semantics until a deliberate movement.
        let origin = event.locationInWindow
        highlight(true)
        defer { highlight(false) }
        while let next = NSApp.nextEvent(matching: [.leftMouseDragged,.leftMouseUp],
                                          until: .distantFuture,inMode: .eventTracking,dequeue: true) {
            let inside = bounds.contains(convert(next.locationInWindow,from: nil))
            if next.type == .leftMouseUp {
                if inside { clicked?() }
                return
            }
            highlight(inside)
            if hypot(next.locationInWindow.x-origin.x,next.locationInWindow.y-origin.y) >= 5 {
                guard let item = reorderItem else { return }
                draggedItem = item
                highlight(false); hovered = false; controlSurface?.update(button: self)
                reorderStarted?()
                let pasteboardItem = NSPasteboardItem()
                pasteboardItem.setString(item.app,forType: Self.reorderType)
                let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
                prepareReorderPreviews(app: item.app)
                let preview = singleReorderPreview!
                draggingItem.setDraggingFrame(preview.frame,contents: preview.image)
                let session = beginDraggingSession(with: [draggingItem],event: next,source: self)
                reorderSession = session
                session.draggingFormation = .none
                session.animatesToStartingPositionsOnCancelOrFail = true
                return
            }
        }
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        reorderSession = nil; singleReorderPreview = nil; groupReorderPreview = nil
        draggedItem = nil; reorderEnded?()
    }
    private func prepareReorderPreviews(app: String) {
        func snapshot(_ view: NSView, rect: NSRect) -> NSImage {
            let image = NSImage(size: rect.size)
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: rect) {
                view.cacheDisplay(in: rect,to: bitmap); image.addRepresentation(bitmap)
            }
            return image
        }
        let single = ReorderPreview(frame: bounds,image: snapshot(self,rect: bounds))
        singleReorderPreview = single; groupReorderPreview = single
        showingGroupReorderPreview = false
        guard groupsReorderPreview, let parent = superview else { return }
        let peers = parent.subviews.compactMap { $0 as? TaskButton }.filter {
            !$0.isHidden && $0.reorderItem?.app == app
        }
        guard peers.count > 1 else { return }
        let groupFrame = peers.reduce(NSRect.null) { $0.union($1.frame) }
        // Same-app controls are contiguous. Capture their complete strip, with
        // the original widths and gaps, instead of only the grabbed capsule.
        let canvas = convert(groupFrame,from: parent)
        groupReorderPreview = ReorderPreview(frame: canvas,
                                            image: snapshot(parent,rect: groupFrame))
        // Both previews share one fixed canvas. Resizing the drag frame from a
        // full strip to one capsule makes AppKit squeeze all app items together.
        // Swap only the contents, leaving the grabbed item at its original offset.
        let slot = single.frame.offsetBy(dx: -canvas.minX,dy: -canvas.minY)
        let padded = NSImage(size: canvas.size,flipped: false) { _ in
            single.image.draw(in: slot,from: .zero,operation: .sourceOver,fraction: 1)
            return true
        }
        singleReorderPreview = ReorderPreview(frame: canvas,image: padded)
    }
    func showGroupReorderPreview(_ requested: Bool) {
        let showGroup = requested && groupsReorderPreview
        guard showGroup != showingGroupReorderPreview, let session = reorderSession,
              let single = singleReorderPreview, let group = groupReorderPreview else { return }
        let next = showGroup ? group : single
        showingGroupReorderPreview = showGroup
        session.enumerateDraggingItems(options: [],for: self,classes: [NSPasteboardItem.self],searchOptions: [:]) { item,_,_ in
            item.setDraggingFrame(item.draggingFrame,contents: next.image)
        }
    }
    func reorderPreviewOffset() -> NSPoint? {
        guard let session = reorderSession, let parent = superview,
              let preview = showingGroupReorderPreview ? groupReorderPreview : singleReorderPreview else { return nil }
        let original = convert(preview.frame,to: parent)
        var offset: NSPoint?
        session.enumerateDraggingItems(options: [],for: parent,classes: [NSPasteboardItem.self],searchOptions: [:]) { item,_,_ in
            offset = NSPoint(x: item.draggingFrame.minX-original.minX,y: item.draggingFrame.minY-original.minY)
        }
        return offset
    }
    override func mouseDragged(with event: NSEvent) {
        guard launchpadPressActive else { super.mouseDragged(with:event); return }
        highlight(isEnabled && bounds.contains(convert(event.locationInWindow,from:nil)))
    }
    override func mouseUp(with event: NSEvent) {
        guard launchpadPressActive else {
            if !isLaunchpadGrid { super.mouseUp(with:event) }
            return
        }
        launchpadPressActive = false
        let activate = isEnabled && window != nil && !isHidden &&
            bounds.contains(convert(event.locationInWindow,from:nil))
        highlight(false)
        if activate { clicked?() }
    }
    private func cancelLaunchpadPress() {
        guard launchpadPressActive else { return }
        launchpadPressActive = false
        highlight(false)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited,.activeAlways,.inVisibleRect], owner: self)
        addTrackingArea(tracking!)
    }
    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); hovered = true; controlSurface?.update(button: self); enter?() }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); hovered = false; controlSurface?.update(button: self); leave?() }
    override func rightMouseDown(with event: NSEvent) { if let menu = context?() { NSMenu.popUpContextMenu(menu, with: event, for: self) } }
    static func containsFiles(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard fileDragActivate != nil, Self.containsFiles(sender.draggingPasteboard) else { return [] }
        fileDragActive = true
        fileDragHover.enter(at: ProcessInfo.processInfo.systemUptime)
        hovered = true; controlSurface?.update(button: self)
        fileDragEntered?()
        // This is a spring-loaded activation target, not a file drop destination.
        return []
    }
    override func wantsPeriodicDraggingUpdates() -> Bool { true }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard fileDragActive, window?.isVisible == true, !isHidden,
              bounds.contains(convert(sender.draggingLocation, from: nil)),
              Self.containsFiles(sender.draggingPasteboard) else { endFileDrag(); return [] }
        if fileDragHover.update(at: ProcessInfo.processInfo.systemUptime) { fileDragActivate?() }
        return []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { endFileDrag() }
    override func draggingEnded(_ sender: NSDraggingInfo) { endFileDrag() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { endFileDrag(); return false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { endFileDrag(); return false }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { endFileDrag(); cancelLaunchpadPress() }
        super.viewWillMove(toWindow: newWindow)
    }
    func endFileDrag() {
        fileDragHover.cancel()
        guard fileDragActive else { return }
        fileDragActive = false; hovered = false; controlSurface?.update(button: self)
    }
    override func draw(_ dirtyRect: NSRect) {}

}

final class TaskbarBackground: NSView {
    var reorderDestination: ((TaskButton,CGFloat,Bool) -> CGFloat?)?
    private let insertionMarker = ReorderMarker()
    func clearReorderMarker() { insertionMarker.isHidden = true }
    private func updateReorder(_ sender: NSDraggingInfo, commit: Bool) -> NSDragOperation {
        guard let source = sender.draggingSource as? TaskButton, source.window === window,
              source.draggedItem != nil,
              sender.draggingPasteboard.availableType(from: [TaskButton.reorderType]) != nil,
              sender.draggingSourceOperationMask.contains(.move),
              let x = reorderDestination?(source,convert(sender.draggingLocation,from: nil).x,commit) else {
            clearReorderMarker(); return []
        }
        insertionMarker.frame = NSRect(x: max(0,min(bounds.width-3,x-1.5)),y: 6,width: 3,height: max(0,bounds.height-12))
        insertionMarker.isHidden = commit
        return .move
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { updateReorder(sender,commit: false) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { updateReorder(sender,commit: false) }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        (sender?.draggingSource as? TaskButton)?.showGroupReorderPreview(true)
        clearReorderMarker()
    }
    override func draggingEnded(_ sender: NSDraggingInfo) { clearReorderMarker() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { updateReorder(sender,commit: false) == .move }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { updateReorder(sender,commit: true) == .move }
    var contextMenuProvider: (() -> NSMenu?)?
    override func rightMouseDown(with event: NSEvent) {
        guard let menu = contextMenuProvider?() else { super.rightMouseDown(with: event); return }
        NSMenu.popUpContextMenu(menu,with: event,for: self)
    }
    let controls = NSView()
    private let backdrop = MaterialSurface()
    private var style = TaskbarStyle()
    private var solid = false
    var materialOpacity: CGFloat? { style.tintOpacity }
    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = false; controls.clipsToBounds = false
        backdrop.autoresizingMask = [.width,.height]
        controls.autoresizingMask = [.width,.height]
        addSubview(backdrop); addSubview(controls)
        insertionMarker.isHidden = true; insertionMarker.setAccessibilityElement(false)
        addSubview(insertionMarker)
        registerForDraggedTypes([TaskButton.reorderType])
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(_ style: TaskbarStyle) {
        self.style = style
        solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        controls.frame = bounds; backdrop.frame = bounds
        if let material = style.barMaterial { backdrop.material = material }
        backdrop.appearance = style.appearance; backdrop.tintColor = style.tintColor
        // Density belongs to the native material and optional tint. Fading the
        // effect view would blend the unfiltered desktop back into the blur.
        backdrop.alphaValue = 1
        backdrop.isHidden = solid || style.barMaterial == nil
        needsDisplay = true
    }
    var effectAlpha: CGFloat { backdrop.alphaValue }
    var usesNativeFrost: Bool {
        effectAlpha == 1 && controls.subviews.compactMap { $0 as? TaskButton }.allSatisfy(\.usesNativeFrost)
    }
    var hasFrostControls: Bool { controls.superview === self }
    override func draw(_ dirtyRect: NSRect) {
        if solid && !style.layout.isFloating { (style.dark ? NSColor.black : .white).setFill(); bounds.fill() }
    }
}

private final class ReorderMarker: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bounds,xRadius: 1.5,yRadius: 1.5).fill()
    }
}

final class BarPanel: NSPanel {
    private let readPresentationSpace: () -> ActiveSpace?
    private let attachDesktopSpace: (Int, UInt64?) -> Void
    private let readDesktopMembership: (Int) -> [UInt64]?
    var desktopPresentationSpace: UInt64?
    var keepsDesktopSurfaceReady = false
    var keepsDesktopSurfaceVisible = false
    private let readOrdinaryDesktopSpaces: () -> Set<UInt64>?
    private(set) var desktopArrivalPending = false
    private var desktopArrivalGeneration = 0
    private var desktopArrivalScheduled = false
    private let attachFullscreenSpace: (Int, UInt64) -> Void
    private(set) var allowsFullscreenPresentation = false
    let background = TaskbarBackground()
    private let viewport = NSView()
    private var motionActive = false
    private var motionGeneration = 0
    private var restingProgress = 0.0
    private var motionStart = 0.0
    private var motionOpacityStart: Float = 1
    private(set) var isFadingFullscreen = false
    var fullscreenActive = false
    var presentationSettled: (() -> Void)?
    private var hasPresented = false
    private(set) var targetPresented = true
    private(set) var spaceAttachmentRepairs = 0
    var hiddenProgress: Double {
        guard motionActive else { return restingProgress }
        if isFadingFullscreen { return motionStart }
        guard let translation = background.layer?.presentation()?.value(forKeyPath: "transform.translation.y") as? NSNumber else { return motionStart }
        return min(1,max(0,-translation.doubleValue/Double(frame.height+6)))
    }
    var isSliding: Bool { motionActive }
    private(set) var isSettlingLayout = false
    var renderedSpace: UInt64?
    private var reorderMotionGeneration = 0

    struct LayoutPosition {
        let target: NSRect
        let visible: NSRect
    }

    struct ContentAppearance: Equatable {
        let id: String
        let frame: NSRect
        let icon: ObjectIdentifier?
        let text: String
        let count: Int
        let merged: Bool
        let compact: Bool
        let parked: Bool
        let hidden: Bool
    }

    func contentAppearance() -> [ContentAppearance] {
        ([shelfButton]+buttons+[rescue]).map {
            ContentAppearance(id: $0 === rescue ? "utility-rescue" : $0.accessibilityIdentifier(),frame: $0.frame,
                icon: $0.icon.map(ObjectIdentifier.init),text: $0.text,count: $0.count,
                merged: $0.isMergedApp,compact: $0.compactContent,parked: $0.parked,hidden: $0.isHidden)
        }
    }

    func hasArtworkReplacement(since previous: [ContentAppearance]) -> Bool {
        let old = Dictionary(uniqueKeysWithValues: previous.map { ($0.id,$0) })
        return contentAppearance().contains { item in
            old[item.id].map { $0.icon != item.icon } ?? false
        }
    }

    func animateContentUpdate(from previous: [ContentAppearance]) {
        guard previous != contentAppearance(),
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        cancelLayoutMotion()
        let fade = CATransition()
        fade.type = .fade; fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // Fade only this desktop's old/new controls. The persistent window and
        // continuous background stay fully visible throughout discovery.
        background.controls.layer?.add(fade,forKey: kCATransition)
        DesktopTimingTrace.record("content.crossfade",panel: self)
    }

    func layoutPositions() -> [String:LayoutPosition] {
        Dictionary(uniqueKeysWithValues: ([shelfButton]+buttons).map { button in
            let transform = button.layer?.presentation()?.transform ?? CATransform3DIdentity
            return (button.accessibilityIdentifier(),LayoutPosition(target: button.frame,
                visible: button.frame.offsetBy(dx: transform.m41,dy: transform.m42)))
        })
    }

    func animateCenteredLayout(from positions: [String:LayoutPosition]) {
        // An unchanged inventory refresh must not restart an in-flight animation.
        // Retarget changed slots from their on-screen positions, not the old destinations.
        let anchor = positions[shelfButton.accessibilityIdentifier()]
        let origins = Dictionary(uniqueKeysWithValues: ([shelfButton]+buttons).compactMap { button -> (String,NSRect)? in
            let key = button.accessibilityIdentifier()
            if let old = positions[key] {
                guard old.target.origin != button.frame.origin else { return nil }
                return (key,old.visible)
            }
            // Newly inserted controls inherit the persistent Launchpad anchor's
            // visible displacement, including an interrupted inventory change.
            guard let anchor else { return nil }
            return (key,button.frame.offsetBy(dx: anchor.visible.minX-shelfButton.frame.minX,
                                              dy: anchor.visible.minY-shelfButton.frame.minY))
        })
        // Fluent's fast-out, slow-in curve: responsive departure and a soft stop,
        // without the oscillation of an underdamped spring.
        animateLayout(from: origins,duration: 0.25,
                      timing: CAMediaTimingFunction(controlPoints: 0,0,0,1))
    }

    func animateReorder(from frames: [String:NSRect]) {
        animateLayout(from: frames,duration: 0.18,
                      timing: CAMediaTimingFunction(controlPoints: 0.16,1,0.3,1))
    }

    func prepareDesktopChange() {
        DesktopTimingTrace.record("prepare.begin",panel: self)
        // Protect the outgoing image before AppKit can change visibility or
        // Space tags. orderOut itself may wait on WindowServer transactions.
        desktopArrivalGeneration += 1
        desktopArrivalPending = true; desktopArrivalScheduled = false
        ignoresMouseEvents = true
        alphaValue = 0
        DesktopTimingTrace.record("prepare.before-zero-flush",panel: self)
        CATransaction.flush()
        DesktopTimingTrace.record("prepare.zero-committed",panel: self)
        stopMotion()
        hide(nil,preservingDesktopArrival: true)
        DesktopTimingTrace.record("prepare.after-order-out",panel: self)
    }

    private var hasPreparedMembership: Bool {
        guard let space = desktopPresentationSpace, let membership = readDesktopMembership(windowNumber) else { return false }
        return Set(membership) == [space]
    }

    private var hasOrdinaryPreparedMembership: Bool {
        guard let space = desktopPresentationSpace,
              readOrdinaryDesktopSpaces()?.contains(space) == true else { return false }
        return hasPreparedMembership
    }

    var hasPersistentDesktopSurface: Bool {
        keepsDesktopSurfaceVisible && isVisible && alphaValue == 1 && !desktopArrivalPending &&
            targetPresented && !fullscreenActive && !allowsFullscreenPresentation && hasOrdinaryPreparedMembership
    }

    func parkDesktopSurface() {
        if hasPersistentDesktopSurface {
            ignoresMouseEvents = true
            stopMotion()
            DesktopTimingTrace.record("cache.surface-retained",panel: self)
            return
        }
        guard keepsDesktopSurfaceReady, isVisible, hasPreparedMembership,
              !allowsFullscreenPresentation, !fullscreenActive else { prepareDesktopChange(); return }
        desktopArrivalGeneration += 1
        desktopArrivalPending = true; desktopArrivalScheduled = false
        ignoresMouseEvents = true
        alphaValue = 0
        CATransaction.flush()
        stopMotion()
        DesktopTimingTrace.record("cache.surface-parked",panel: self)
    }

    /// Order only this transparent panel onto its verified ordinary desktop.
    /// This never uses moveToActiveSpace and never activates another desktop.
    func warmDesktopSurface() {
        if keepsDesktopSurfaceVisible, desktopArrivalPending, alphaValue == 0,
           !targetPresented, !fullscreenActive, !allowsFullscreenPresentation {
            // An inactive desktop may have been hidden by auto-hide before
            // persistence was enabled again. Reset its offscreen position too.
            targetPresented = true; restingProgress = 0; applySlide()
        }
        guard keepsDesktopSurfaceReady, desktopArrivalPending, alphaValue == 0,
              targetPresented, !fullscreenActive, !allowsFullscreenPresentation,
              let space = desktopPresentationSpace else { return }
        attachDesktopSpace(windowNumber,space)
        guard hasPreparedMembership else { return }
        if !isVisible { super.orderFrontRegardless() }
        attachDesktopSpace(windowNumber,space)
        guard hasPreparedMembership else { hide(nil,preservingDesktopArrival: true); return }
        scheduleSwipeBackdropUpdate()
        DesktopTimingTrace.record("cache.surface-ready",panel: self)
        if keepsDesktopSurfaceVisible { commitDesktopArrival(allowInactive: true) }
    }

    private func presentReadyDesktopSurface() -> Bool {
        guard keepsDesktopSurfaceReady, isVisible, desktopArrivalPending,
              !allowsFullscreenPresentation, let space = desktopPresentationSpace,
              readPresentationSpace() == ActiveSpace(id: space,kind: .desktop),
              hasPreparedMembership else { return false }
        DesktopTimingTrace.record("cache.surface-arrival",panel: self)
        commitDesktopArrival()
        return true
    }

    // Ordering a window and committing its layer tree are separate operations.
    // Keep WindowServer opacity at zero through an ordered drawing transaction,
    // rather than trusting an offscreen displayIfNeeded/flush to replace its image.
    private func commitDesktopArrival(allowInactive: Bool = false) {
        guard desktopArrivalPending, !desktopArrivalScheduled else { return }
        desktopArrivalScheduled = true
        let generation = desktopArrivalGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.desktopArrivalGeneration == generation else { return }
            guard self.desktopArrivalPending, self.isVisible, self.targetPresented else {
                self.desktopArrivalScheduled = false
                return
            }
            DesktopTimingTrace.record("arrival.draw.begin",panel: self)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.desktopArrivalGeneration == generation else { return }
                    guard self.desktopArrivalPending, self.isVisible, self.targetPresented else {
                        self.desktopArrivalScheduled = false
                        return
                    }
                    guard let prepared = self.desktopPresentationSpace,
                          (allowInactive ? self.keepsDesktopSurfaceVisible && !self.fullscreenActive && self.hasOrdinaryPreparedMembership :
                            self.readPresentationSpace() == ActiveSpace(id: prepared,kind: .desktop)),
                          !self.allowsFullscreenPresentation,
                          !self.keepsDesktopSurfaceReady || self.hasPreparedMembership else {
                        self.orderOut(nil)
                        if allowInactive { self.presentationSettled?() }
                        return
                    }
                    DesktopTimingTrace.record("arrival.draw.completed",panel: self)
                    self.desktopArrivalPending = false; self.desktopArrivalScheduled = false
                    CATransaction.begin(); CATransaction.setDisableActions(true)
                    self.background.layer?.opacity = 1
                    CATransaction.commit(); CATransaction.flush()
                    self.alphaValue = 1
                    if allowInactive {
                        self.hasPresented = true
                        CATransaction.flush()
                        DesktopTimingTrace.record("cache.surface-published",panel: self)
                    }
                    DesktopTimingTrace.record("arrival.opacity-released",panel: self)
                    self.presentationSettled?()
                }
            }
            self.background.layer?.opacity = 0
            self.contentView?.layoutSubtreeIfNeeded()
            self.display()
            CATransaction.commit(); CATransaction.flush()
        }
    }

    private func animateLayout(from frames: [String:NSRect], duration: CFTimeInterval,
                               timing: CAMediaTimingFunction) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let moving = ([shelfButton]+buttons).compactMap { button -> (TaskButton,NSRect)? in
            guard let old = frames[button.accessibilityIdentifier()] else { return nil }
            guard abs(old.minX-button.frame.minX) > 0.5 || abs(old.minY-button.frame.minY) > 0.5 else {
                // A rapid change can put the destination exactly under the moving
                // button. Discard the old translation instead of letting it jump away.
                button.layer?.removeAnimation(forKey: "reorder-settle")
                return nil
            }
            return (button,old)
        }
        guard !moving.isEmpty else { return }
        background.controls.layer?.removeAnimation(forKey: kCATransition)
        reorderMotionGeneration += 1
        let generation = reorderMotionGeneration
        isSettlingLayout = true; ignoresMouseEvents = false
        CATransaction.begin(); CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.reorderMotionGeneration == generation else { return }
            self.isSettlingLayout = false; self.presentationSettled?()
        }
        for (button,old) in moving {
            button.wantsLayer = true
            let motion = CABasicAnimation(keyPath: "transform")
            motion.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(old.minX-button.frame.minX,old.minY-button.frame.minY,0))
            motion.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            motion.duration = duration
            motion.timingFunction = timing
            button.layer?.add(motion,forKey: "reorder-settle")
        }
        CATransaction.commit()
    }

    let shelfButton = TaskButton()
    let rescue = TaskButton()
    var buttons: [TaskButton] = []
    var groups = Set<String>()
    var displayID: UInt32
    let displayUUID: String
    init(display: DisplayState, readPresentationSpace: (() -> ActiveSpace?)? = nil,
         attachFullscreenSpace: ((Int, UInt64) -> Void)? = nil,
         attachDesktopSpace: ((Int, UInt64?) -> Void)? = nil,
         readDesktopMembership: ((Int) -> [UInt64]?)? = nil,
         readOrdinaryDesktopSpaces: (() -> Set<UInt64>?)? = nil) {
        displayID = display.geometry.id
        displayUUID = display.uuid
        let spaceAPI = PrivateWindowAPI()
        self.readPresentationSpace = readPresentationSpace ?? {
            let states = spaceAPI.activeSpaceStates()
            return states[display.uuid] ?? (display.geometry.id == CGMainDisplayID() ? states["Main"] : nil)
        }
        self.attachDesktopSpace = attachDesktopSpace ?? { windowNumber, space in
            spaceAPI.attachToDesktopSpace(windowNumber: windowNumber,space: space,display: display.uuid,
                                           main: display.geometry.id == CGMainDisplayID())
        }
        self.readDesktopMembership = readDesktopMembership ?? { spaceAPI.spaces(UInt32($0)) }
        self.readOrdinaryDesktopSpaces = readOrdinaryDesktopSpaces ?? {
            let catalog = spaceAPI.desktopSpaceIDs()
            return catalog?[display.uuid] ?? (display.geometry.id == CGMainDisplayID() ? catalog?["Main"] : nil)
        }
        self.attachFullscreenSpace = attachFullscreenSpace ?? { windowNumber, space in
            spaceAPI.attachToFullscreenSpace(windowNumber: windowNumber,space: space)
        }
        super.init(contentRect: NSRect(x: display.screen.frame.minX,y: display.screen.frame.minY,width: display.screen.frame.width,height: 32),
                   styleMask: [.borderless,.nonactivatingPanel], backing: .buffered, defer: false)
        title = "Mac Taskbar"; identifier = NSUserInterfaceItemIdentifier("taskbar-\(displayID)")
        level = .statusBar; isOpaque = false; backgroundColor = .clear; hasShadow = false
        hidesOnDeactivate = false; isFloatingPanel = true; becomesKeyOnlyIfNeeded = true
        // Explicitly opt out of joining other apps' fullscreen Spaces. Merely
        // omitting fullScreenAuxiliary is insufficient for some floating panels.
        collectionBehavior = [.stationary,.ignoresCycle,.fullScreenPrimary]
        isMovable = false; animationBehavior = .none
        viewport.frame = NSRect(origin: .zero,size: frame.size)
        viewport.wantsLayer = true; viewport.layer?.masksToBounds = true; viewport.clipsToBounds = true
        background.frame = viewport.bounds; background.wantsLayer = true
        viewport.addSubview(background); contentView = viewport
        background.controls.wantsLayer = true
        shelfButton.icon = NSImage(systemSymbolName: "square.grid.3x3.fill",accessibilityDescription: "App Shelf")
        shelfButton.isLaunchpadGrid = true
        shelfButton.setAccessibilityLabel("App Shelf"); shelfButton.setAccessibilityIdentifier("taskbar-app-shelf")
        shelfButton.toolTip = "App Shelf"
        shelfButton.roundedSquare = true
        background.controls.addSubview(shelfButton)
        rescue.icon = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: "Restore all parked windows")
        rescue.setAccessibilityLabel("Restore all parked windows")
        background.controls.addSubview(rescue)
    }
    var experimentalLiveBlur = false {
        didSet { if oldValue != experimentalLiveBlur { scheduleSwipeBackdropUpdate() } }
    }
    private var swipeBackdropApplied = false
    private var backdropUpdatePending = false
    private func scheduleSwipeBackdropUpdate() {
        guard (experimentalLiveBlur || swipeBackdropApplied), !backdropUpdatePending else { return }
        backdropUpdatePending = true
        // Apply after AppKit's window setup/resize has completed, without polling.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.backdropUpdatePending = false
            if PrivateWindowAPI.shared.setSwipeBackdrop(windowNumber: self.windowNumber, enabled: self.experimentalLiveBlur) {
                self.swipeBackdropApplied = self.experimentalLiveBlur
            }
        }
    }
    override func orderFrontRegardless() {
        DesktopTimingTrace.record("order-front.begin",panel: self)
        // Desktop attachment recovery must not pull a still-desktop-classified
        // bar into a fullscreen Space before the controller receives its event.
        let destination = readPresentationSpace()
        if !allowsFullscreenPresentation {
            if destination?.kind == .fullscreen { return }
            if let prepared = desktopPresentationSpace {
                guard destination == ActiveSpace(id: prepared,kind: .desktop) else { return }
            } else if destination?.kind == .desktop {
                desktopPresentationSpace = destination?.id
            }
        }
        // AppKit can retain isVisible after an order-out/fullscreen cycle while
        // WindowServer leaves this panel on an inactive desktop.
        // Re-register only when detached; ordinary renders do not reorder it.
        let detached = !isOnActiveSpace
        let behavior = collectionBehavior
        if detached {
            collectionBehavior = behavior.subtracting(.canJoinAllSpaces).union(.moveToActiveSpace)
            spaceAttachmentRepairs += 1
        }
        DesktopTimingTrace.record("order-front.before-super",panel: self)
        super.orderFrontRegardless()
        DesktopTimingTrace.record("order-front.after-super",panel: self)
        if detached { collectionBehavior = behavior }
        if allowsFullscreenPresentation, let space = readPresentationSpace(), space.kind == .fullscreen {
            attachFullscreenSpace(windowNumber,space.id)
        } else if !allowsFullscreenPresentation { attachDesktopSpace(windowNumber,desktopPresentationSpace) }
        scheduleSwipeBackdropUpdate()
        commitDesktopArrival()
        DesktopTimingTrace.record("order-front.end",panel: self)
    }
    func configureFullscreenAccess(_ allowed: Bool) {
        guard allowed != allowsFullscreenPresentation else { return }
        allowsFullscreenPresentation = allowed
        let base = collectionBehavior.subtracting([.canJoinAllSpaces,.fullScreenPrimary,.fullScreenAuxiliary,.fullScreenNone,.canJoinAllApplications])
        collectionBehavior = base.union(allowed ? [.canJoinAllSpaces,.fullScreenAuxiliary,.canJoinAllApplications] : .fullScreenPrimary)
        if !allowed { attachDesktopSpace(windowNumber,desktopPresentationSpace) }
    }
    override func orderOut(_ sender: Any?) {
        hide(sender,preservingDesktopArrival: false)
    }
    private func hide(_ sender: Any?, preservingDesktopArrival: Bool) {
        DesktopTimingTrace.record("order-out.begin",panel: self)
        super.orderOut(sender)
        DesktopTimingTrace.record("order-out.after-super",panel: self)
        if !preservingDesktopArrival {
            desktopArrivalGeneration += 1
            desktopArrivalPending = false; desktopArrivalScheduled = false
            if alphaValue != 1 {
                // A cancelled arrival is still transparent. Commit ordering out
                // before restoring opacity for a later fullscreen/auto-hide reveal.
                CATransaction.flush()
                alphaValue = 1
            }
        }
        configureFullscreenAccess(false)
    }
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(frameRect, display: flag)
        scheduleSwipeBackdropUpdate()
    }
    func configureFrame(display: DisplayState, height: CGFloat) {
        let target = NSRect(x: display.screen.frame.minX,y: display.screen.frame.minY,width: display.screen.frame.width,
                            height: height)
        if frame != target {
            if motionActive { cancelSlide(); restingProgress = targetPresented ? 0 : 1 }
            setFrame(target,display: true); viewport.frame = NSRect(origin: .zero,size: target.size)
            background.setFrameSize(target.size); applySlide()
        }
        // Per-control shadows keep the floating edge quiet; the default panel
        // shadow adds a second, much darker contour around the silhouettes.
        hasShadow = false
    }
    private func applySlide() {
        // The compositor translates content inside a clipped, stationary window,
        // so it cannot leak onto an adjacent display below this one.
        CATransaction.begin(); CATransaction.setDisableActions(true)
        background.layer?.transform = CATransform3DMakeTranslation(0,-(frame.height+6)*restingProgress,0)
        background.layer?.opacity = 1
        CATransaction.commit()
    }
    private func cancelSlide() {
        motionGeneration += 1; motionActive = false; isFadingFullscreen = false
        background.layer?.removeAnimation(forKey: "fullscreen-swipe")
        background.layer?.removeAnimation(forKey: "fullscreen-fade")
    }
    func setPresented(_ visible: Bool, animated: Bool = true, fadeOut: Bool = false) {
        // A hidden/preparing surface has no visible image to animate out. Finish
        // cancellation even when its target was already hidden; otherwise a
        // pending arrival can block publication on this and other displays.
        if !visible && desktopArrivalPending {
            hasPresented = true; targetPresented = false
            stopMotion(); restingProgress = 1
            orderOut(nil); applySlide()
            return
        }
        guard visible != targetPresented || !hasPresented || (fadeOut && !visible && motionActive && !isFadingFullscreen) else {
            if visible && presentReadyDesktopSurface() { return }
            if visible && (!isVisible || !isOnActiveSpace) { orderFrontRegardless() }
            return
        }
        let first = !hasPresented, start = hiddenProgress
        let opacity = background.layer?.presentation()?.opacity ?? (motionActive ? motionOpacityStart : (background.layer?.opacity ?? 1))
        hasPresented = true; targetPresented = visible
        cancelSlide()
        let target = visible ? 0.0 : 1.0
        restingProgress = target
        guard animated, !first, let layer = background.layer,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            applySlide()
            if visible {
                if !presentReadyDesktopSurface() { orderFrontRegardless() }
            } else { orderOut(nil) }
            return
        }
        if !visible && fadeOut {
            ignoresMouseEvents = true
            motionStart = start; motionOpacityStart = opacity; motionActive = true; isFadingFullscreen = true
            let generation = motionGeneration
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = opacity; fade.toValue = 0; fade.duration = 0.12
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, self.motionGeneration == generation else { return }
                self.motionActive = false; self.isFadingFullscreen = false
                self.orderOut(nil)
                // Reset while offscreen so the existing upward reveal is ready.
                self.applySlide(); self.presentationSettled?()
            }
            layer.transform = CATransform3DMakeTranslation(0,-(frame.height+6)*start,0)
            layer.opacity = 0
            layer.add(fade,forKey: "fullscreen-fade")
            CATransaction.commit()
            return
        }
        let duration = (visible ? 0.13 : 0.15) * max(0.25, abs(target-start))
        ignoresMouseEvents = true
        if visible || !isVisible { orderFrontRegardless() }
        motionStart = start; motionOpacityStart = opacity; motionActive = true
        let generation = motionGeneration, distance = Double(frame.height+6)
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.y")
        animation.values = (0...60).map { step in
            NSNumber(value: -distance*(start+(target-start)*FullscreenSwipe.eased(Double(step)/60,revealing: visible)))
        }
        animation.duration = duration
        animation.calculationMode = .linear
        // Core Animation interpolates these values at the display's refresh rate.
        // Reversals start at the current presentation position, not the model endpoint.
        CATransaction.begin(); CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.motionGeneration == generation else { return }
            self.motionActive = false
            if !self.targetPresented { self.orderOut(nil) }
            self.presentationSettled?()
        }
        layer.transform = CATransform3DMakeTranslation(0,-distance*target,0)
        layer.opacity = 1
        if visible && opacity < 1 {
            // A reversal before fade completion resumes at the current position
            // and opacity; a completed fullscreen exit keeps the normal slide.
            let restore = CABasicAnimation(keyPath: "opacity")
            restore.fromValue = opacity; restore.toValue = 1; restore.duration = duration
            layer.add(restore,forKey: "fullscreen-fade")
        }
        layer.add(animation,forKey: "fullscreen-swipe")
        CATransaction.commit()
    }
    func stopPresentation() {
        stopMotion(); orderOut(nil)
    }
    func resetDesktopInteraction() {
        background.clearReorderMarker()
        for button in buttons + [shelfButton,rescue] {
            button.endFileDrag(); button.hovered = false; button.highlight(false)
        }
    }
    private func cancelLayoutMotion() {
        reorderMotionGeneration += 1; isSettlingLayout = false
        background.controls.layer?.removeAnimation(forKey: kCATransition)
        ([shelfButton]+buttons).forEach { $0.layer?.removeAnimation(forKey: "reorder-settle") }
    }
    private func stopMotion() {
        cancelLayoutMotion()
        cancelSlide()
    }
    func containsControl(at point: NSPoint) -> Bool {
        (buttons + [shelfButton,rescue]).contains { b in
            !b.isHidden && convertToScreen(b.convert(b.bounds,to: nil)).contains(point)
        }
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor final class WindowAnimation {
    private var panels: [NSPanel] = []
    private var motions: [Int:PanelMotion] = [:]
    func cover(image: NSImage, rect: CGRect) -> NSPanel {
        let p = NSPanel(contentRect: Geometry.appKitRect(rect,primaryHeight: DisplayState.primaryHeight),
                        styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue+1)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces,.transient,.ignoresCycle]; p.animationBehavior = .none
        let view = NSImageView(frame: NSRect(origin: .zero,size: p.frame.size)); view.image = image
        view.imageScaling = .scaleAxesIndependently; view.autoresizingMask = [.width,.height]; p.contentView = view
        panels.append(p); p.orderFrontRegardless(); return p
    }
    func animate(_ panel: NSPanel, to rect: NSRect, fading: Bool, completion: @escaping () -> Void) {
        let number = panel.windowNumber
        motions.removeValue(forKey:number)?.cancel()
        motions[number] = PanelMotion(panel:panel,to:rect,alpha:fading ? 0.2 : 1,duration:0.23,
                                      timing:CAMediaTimingFunction(name:.easeInEaseOut)) { [weak self] in
            self?.motions[number] = nil; completion()
        }
    }

    func remove(_ panel: NSPanel) { motions.removeValue(forKey:panel.windowNumber)?.cancel(); panel.orderOut(nil); panels.removeAll { $0 === panel } }
    func removeAll() { motions.values.forEach { $0.cancel() }; motions.removeAll(); panels.forEach { $0.orderOut(nil) }; panels.removeAll() }
}
