import AppKit
import TaskbarCore

final class TaskButton: NSView, NSDraggingSource {
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var isEnabled = true { didSet { if !isEnabled { cancelPointerPress() }; controlSurface?.update(button:self) } }
    private(set) var isHighlighted = false
    static let reorderType = NSPasteboard.PasteboardType("app.propermultitask.window-order")
    var fallbackBundleID: String?
    var hasShortcutSlot: Bool { reorderItem != nil || fallbackBundleID != nil }
    var reorderItem: LayoutItem? {
        didSet { if oldValue != reorderItem { cancelPointerPress() } }
    }
    var targetTokens: [String] = [] {
        didSet { if oldValue != targetTokens { cancelPointerPress() } }
    }
    private(set) var draggedItem: LayoutItem?
    var validDraggedItem: LayoutItem? {
        guard let draggedItem, !isHiddenOrHasHiddenAncestor,
              reorderItem == draggedItem || (pinnedBundleID != nil && draggedItem.windows.isEmpty && reorderItem?.app == draggedItem.app)
        else { return nil }
        return draggedItem
    }
    var reorderStarted: (() -> Void)?
    var reorderEnded: (() -> Void)?
    private var grabFraction: CGFloat = 0
    private var probeX: CGFloat = 0

    // Only the insertion decision has hysteresis. The button follows every point.
    func reorderProbe(at x: CGFloat) -> CGFloat {
        probeX = min(x+3,max(x-3,probeX))
        return probeX
    }
    var icon: NSImage?
    var text = ""
    var count = 1
    var showsSingleCount = false
    var notificationBadge: String? = nil
    var isMergedApp = false
    var compactContent = false
    var isLaunchpadGrid = false
    var pinnedBundleID: String? = nil
    var showsRunningIndicator = false
    private struct PointerPress {
        let origin: NSPoint
        let reorderItem: LayoutItem?
    }
    private var pointerPress: PointerPress?
    private var middlePressActive = false
    private static let titleWidths: NSCache<NSString,NSNumber> = {
        let cache = NSCache<NSString,NSNumber>(); cache.countLimit = 1024; return cache
    }()
    static func titleWidth(_ text: String, fontScale: CGFloat = 1) -> CGFloat {
        // Keep a generous cached title width so focus and count changes do not resize the capsule.
        let key = "\(fontScale):\(text)" as NSString
        if let width = titleWidths.object(forKey: key) { return CGFloat(width.doubleValue) }
        let width = TaskbarControlGeometry.titleWidth(text,fontScale:fontScale,weight:.semibold)+42
        titleWidths.setObject(NSNumber(value: Double(width)),forKey: key)
        return width
    }
    /// Logical width for an icon-only capsule (including optional count and notification badges).
    static func compactCapsuleWidth(count: Int = 1, notificationBadge: String? = nil, style: TaskbarStyle) -> CGFloat {
        let height = style.metrics.controlHeight / style.size.scale
        let metrics = TaskbarBadgeMetrics(size:style.size)
        let countWidth = count > 1 ? metrics.countWidth(count) / metrics.scale : 0
        let notifWidth = (notificationBadge?.isEmpty == false) ? metrics.width(notificationBadge!) / metrics.scale : 0
        if countWidth == 0 && notifWidth == 0 { return height }
        let icon = style.edgeToEdgeAppIcons ? height : height * 0.9
        let trailingWidth: CGFloat
        if countWidth > 0 && notifWidth > 0 { trailingWidth = TaskbarControlGeometry.countGap + countWidth + 10 + 4 + notifWidth }
        else if countWidth > 0 { trailingWidth = TaskbarControlGeometry.countGap + countWidth + 10 }
        else { trailingWidth = 18 + notifWidth }
        return max(height, icon + trailingWidth)
    }
    /// Scaled width for a utility capsule (matching `style.metrics.controlHeight` when no count is shown).
    static func utilityCapsuleWidth(count: Int, showsCount: Bool, style: TaskbarStyle) -> CGFloat {
        TaskbarControlGeometry.utilityCapsuleWidth(count: count, showsCount: showsCount, style: style)
    }
    var selected = false
    func setWindowStateFeedback(selected: Bool) {
        guard self.selected != selected else { return }
        self.selected = selected
        controlSurface?.update(button: self)
    }
    var hovered = false
    private(set) var shortcutBadgeNumber: Int?
    private(set) var style = TaskbarStyle()
    private var controlSurface: ControlSurface?
    var reorderCutoutPath: CGPath {
        if let controlSurface { return controlSurface.reorderCutoutPath() }
        let rect = bounds.insetBy(dx: 0.75, dy: 0.75)
        guard rect.width > 0, rect.height > 0 else { return CGPath(rect: .zero, transform: nil) }
        let radius = min(rect.width, rect.height) / 2
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
    var clicked: (() -> Void)?
    var middleClicked: (() -> Void)?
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
    var context: (() -> AppMenu)?
    private let contextPresenter = AppContextMenuPresenter()
    private var tracking: NSTrackingArea?
    init() {
        super.init(frame: .zero)
        clipsToBounds = false
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    func applyStyle(_ style: TaskbarStyle, animatedWidth: Bool = false) {
        self.style = style
        if controlSurface == nil {
            let surface = ControlSurface(frame: bounds) { [weak self] in self?.activate() }
            surface.setAccessibilityElement(false); addSubview(surface); controlSurface = surface
        }
        controlSurface?.update(button:self,animatedWidth:animatedWidth)
    }
    func presentPointerLight(at local: NSPoint, edgeRadius: CGFloat) {
        guard let surface = controlSurface else { return }
        let over = bounds.contains(local)
        if let glow = surface.vistaLight {
            glow.reflect(at:over ? local : nil)
            return
        }
        let dx = max(0, max(bounds.minX - local.x, local.x - bounds.maxX))
        let dy = max(0, max(bounds.minY - local.y, local.y - bounds.maxY))
        let edges = hypot(dx, dy) <= edgeRadius ? surface.outline : nil
        if !over && edges == nil && surface.light.target == nil && !surface.light.edgesVisible { return }
        surface.light.present(pointer: local, surface: over ? .init(id: accessibilityIdentifier(), outline: surface.outline) : nil, edges: edges.map(PointerLightView.EdgeContent.stroke), edgeRadius: edgeRadius)
    }
    func clearPointerLight(animated: Bool = true) {
        controlSurface?.vistaLight?.reflect(at:nil,animated:animated)
        controlSurface?.light.clear(animated:animated)
    }
    func setShortcutBadge(_ number: Int?, animated: Bool) {
        guard shortcutBadgeNumber != number else { return }
        shortcutBadgeNumber = number
        controlSurface?.setShortcutBadge(number, animated: animated)
    }
    func highlight(_ flag: Bool) { isHighlighted = flag; controlSurface?.update(button:self) }
    func activate() {
        guard isEnabled, window != nil, !isHiddenOrHasHiddenAncestor else { return }
        if let bar = window as? BarPanel {
            guard bar.isVisible, bar.targetPresented, !bar.isSliding, !bar.isSettlingLayout else { return }
        }
        clicked?()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point,from:superview)) ? self : nil }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled, (window as? BarPanel)?.isSettlingLayout != true else { return }
        // A held press must return to the normal event loop so inventory work,
        // display links and animation completions can continue. The same path
        // handles capsules and utility buttons, with activation still on release.
        pointerPress = PointerPress(origin: event.locationInWindow,reorderItem: reorderItem)
        highlight(true)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        guard let panel = window as? BarPanel, validDraggedItem != nil else { return }
        let point = panel.background.convert(panel.mouseLocationOutsideOfEventStream,from:nil)
        if !panel.background.containsReorderDrop(point) {
            _ = panel.background.reorderDestination?(self,point.x,false)
        }
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        draggedItem = nil; reorderEnded?()
    }
    func previewReorder(at x: CGFloat, boundary: CGFloat, group: Bool) {
        guard let panel = window as? BarPanel else { return }
        panel.background.previewReorder(source:self, buttons:panel.buttons, x:x-grabFraction*frame.width,
            boundary:boundary, group:group)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let press = pointerPress else { return }
        guard !isHiddenOrHasHiddenAncestor else { cancelPointerPress(); return }
        highlight(bounds.contains(convert(event.locationInWindow,from:nil)))
        guard let item = press.reorderItem,
              hypot(event.locationInWindow.x-press.origin.x,event.locationInWindow.y-press.origin.y) >= 5 else { return }
        // Consume the press before handing over to AppKit. The drag's eventual
        // mouse-up cannot also activate the window, including a cancelled drag.
        pointerPress = nil; draggedItem = item
        hovered = false; highlight(false)
        (superview?.superview as? TaskbarBackground)?.suspendPointerLight()
        reorderStarted?()
        guard window != nil, !isHiddenOrHasHiddenAncestor, reorderItem == item else {
            draggedItem = nil; reorderEnded?(); return
        }
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(item.app,forType: Self.reorderType)
        let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
        let grabX = convert(press.origin,from:nil).x
        grabFraction = grabX / bounds.width
        probeX = frame.minX + grabX
        // AppKit delivers the drop and cancellation. The live buttons stay in the bar.
        draggingItem.setDraggingFrame(bounds,contents:NSImage(size:bounds.size))
        let session = beginDraggingSession(with: [draggingItem],event: event,source: self)
        session.draggingFormation = .none
        session.animatesToStartingPositionsOnCancelOrFail = false
    }
    override func mouseUp(with event: NSEvent) {
        guard pointerPress != nil else { return }
        pointerPress = nil
        let inside = bounds.contains(convert(event.locationInWindow,from:nil))
        highlight(false)
        if inside { activate() }
    }
    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2, isEnabled, (window as? BarPanel)?.isSettlingLayout != true else {
            super.otherMouseDown(with: event); return
        }
        middlePressActive = true
    }
    override func otherMouseUp(with event: NSEvent) {
        guard middlePressActive, event.buttonNumber == 2 else {
            super.otherMouseUp(with: event); return
        }
        middlePressActive = false
        let inside = bounds.contains(convert(event.locationInWindow,from:nil))
        if inside { middleClicked?() }
    }
    private func cancelPointerPress() {
        middlePressActive = false
        guard pointerPress != nil else { return }
        pointerPress = nil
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
    override func rightMouseDown(with event: NSEvent) {
        guard isEnabled, (window as? BarPanel)?.isSettlingLayout != true else { return }
        if let menu = context?() { contextPresenter.popUp(menu,with:event,for:self) }
    }
    static func containsFiles(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard fileDragActivate != nil, Self.containsFiles(sender.draggingPasteboard) else { return [] }
        fileDragActive = true
        (superview?.superview as? TaskbarBackground)?.suspendPointerLight()
        fileDragHover.enter(at: ProcessInfo.processInfo.systemUptime)
        hovered = true; controlSurface?.update(button: self)
        fileDragEntered?()
        // This is a spring-loaded activation target, not a file drop destination.
        return []
    }
    override func wantsPeriodicDraggingUpdates() -> Bool { true }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard fileDragActive, window?.isVisible == true, !isHidden,
              bounds.contains(convert(sender.draggingLocation, from: nil)) else { endFileDrag(); return [] }
        if fileDragHover.update(at: ProcessInfo.processInfo.systemUptime) { fileDragActivate?() }
        return []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { endFileDrag() }
    override func draggingEnded(_ sender: NSDraggingInfo) { endFileDrag() }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { endFileDrag(); clearPointerLight(animated: false) }
        if newWindow !== window { cancelPointerPress() }
        super.viewWillMove(toWindow: newWindow)
    }
    func endFileDrag() {
        fileDragHover.cancel()
        guard fileDragActive else { return }
        fileDragActive = false; hovered = false; controlSurface?.update(button: self)
    }
}

final class TaskbarBackground: NSView {
    var reorderDestination: ((TaskButton,CGFloat,Bool) -> Bool)?
    private let backdrop = TaskbarBackdrop()
    private var previewButtons: [TaskButton] = []

    func previewReorder(source: TaskButton, buttons: [TaskButton], x: CGFloat, boundary: CGFloat,
                        group: Bool) {
        let row = buttons.filter { $0.reorderItem != nil && ($0.pinnedBundleID != nil) == (source.pinnedBundleID != nil) }
        guard let first = row.first, let last = row.last else { return }
        let movingButtons = row.filter { $0 === source || (group && $0.reorderItem?.app == source.reorderItem?.app) }
        var block = source.frame
        for button in movingButtons {
            block = block.union(button.frame)
        }
        let dragOffset = max(first.frame.minX-block.minX,min(last.frame.maxX-block.maxX,x-source.frame.minX))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for button in previewButtons where button.superview !== controls {
            button.layer?.removeAnimation(forKey:"reorder-preview")
            button.layer?.transform = CATransform3DIdentity
            button.layer?.zPosition = 0
            button.layer?.mask = nil
        }
        previewButtons = row
        // Keep neighboring labels from showing through the moving material without
        // clipping corners or group gaps outside the moving capsule contours.
        let cutout = CGMutablePath()
        cutout.addRect(bounds.insetBy(dx:-bounds.width,dy:-bounds.height))
        for movingButton in movingButtons {
            let transform = CGAffineTransform(translationX: movingButton.frame.minX - block.minX,
                                              y: block.maxY - movingButton.frame.maxY)
            cutout.addPath(movingButton.reorderCutoutPath, transform: transform)
        }
        let stride = block.width + style.metrics.spacing
        for button in row {
            guard let layer = button.layer else { continue }
            let moving = button === source || (group && button.reorderItem?.app == source.reorderItem?.app)
            layer.zPosition = moving ? 2 : 0
            if moving {
                layer.mask = nil
                layer.removeAnimation(forKey:"reorder-preview")
                layer.transform = CATransform3DMakeTranslation(dragOffset,0,0)
                continue
            }
            let center = button.frame.midX
            let shift: CGFloat = center < block.minX && center > boundary ? stride :
                center > block.maxX && center < boundary ? -stride : 0
            let mask = (layer.mask as? CAShapeLayer) ?? CAShapeLayer()
            mask.fillRule = .evenOdd
            mask.path = cutout
            mask.position = CGPoint(x:block.minX+dragOffset-button.frame.minX,y:button.frame.maxY-block.maxY)
            mask.transform = CATransform3DMakeTranslation(-shift,0,0)
            layer.mask = mask
            guard layer.transform.m41 != shift else { continue }
            let start = layer.presentation()?.transform.m41 ?? layer.transform.m41
            layer.transform = CATransform3DMakeTranslation(shift,0,0)
            layer.removeAnimation(forKey:"reorder-preview")
            mask.removeAnimation(forKey:"reorder-preview")
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let motion = CABasicAnimation(keyPath:"transform.translation.x")
                motion.fromValue = start; motion.toValue = shift
                motion.duration = 0.15
                motion.timingFunction = CAMediaTimingFunction(name:.easeOut)
                ShelfMotionRate.configure(motion)
                layer.add(motion,forKey:"reorder-preview")
                // Counter the neighbor's slide to keep the cutout under the pointer.
                motion.fromValue = -start; motion.toValue = -shift
                mask.add(motion,forKey:"reorder-preview")
            }
        }
    }

    func endReorderPreview() -> [String:NSRect] {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var origins: [String:NSRect] = [:]
        for button in previewButtons {
            guard let layer = button.layer else { continue }
            let dx = layer.animation(forKey:"reorder-preview") == nil ? layer.transform.m41 : (layer.presentation() ?? layer).transform.m41
            origins[button.accessibilityIdentifier()] = button.frame.offsetBy(dx:dx,dy:0)
            layer.removeAnimation(forKey:"reorder-preview")
            layer.transform = CATransform3DIdentity; layer.zPosition = 0; layer.mask = nil
        }
        previewButtons.removeAll()
        return origins
    }
    func containsReorderDrop(_ point: NSPoint) -> Bool {
        bounds.contains(point) && (!style.isVista || (0..<style.metrics.barHeight).contains(point.y))
    }
    private func updateReorder(_ sender: NSDraggingInfo, commit: Bool) -> NSDragOperation {
        let location = convert(sender.draggingLocation,from:nil)
        guard containsReorderDrop(location),
              let source = sender.draggingSource as? TaskButton, source.window === window,
              source.validDraggedItem != nil,
              sender.draggingSourceOperationMask.contains(.move),
              reorderDestination?(source,location.x,commit) == true else { return [] }
        return .move
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { updateReorder(sender,commit: false) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { updateReorder(sender,commit: false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { updateReorder(sender,commit: false) == .move }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { updateReorder(sender,commit: true) == .move }
    var contextMenuProvider: (() -> AppMenu?)?
    private let contextPresenter = AppContextMenuPresenter()
    private var pointerLightActive = false
    func suspendPointerLight(animated: Bool = true) {
        guard pointerLightActive else { return }
        pointerLightActive = false
        for case let button as TaskButton in controls.subviews {
            button.clearPointerLight(animated: animated)
        }
    }
    func reconcilePointerLight() {
        guard pointerLightActive else { return }
        if let window, window.isVisible {
            updatePointerLight(at: window.mouseLocationOutsideOfEventStream)
        } else {
            suspendPointerLight(animated: false)
        }
    }
    func updatePointerLight(at windowPoint: NSPoint) {
        let buttons = controls.subviews.compactMap { $0 as? TaskButton }.filter { !$0.isHidden }
        let local = convert(windowPoint, from: nil)
        guard PointerLight.enabled(style),
              let bar = window as? BarPanel,
              bar.targetPresented, !bar.isSliding, !bar.isSettlingLayout,
              !buttons.contains(where: { $0.draggedItem != nil || $0.fileDragActive }),
              bounds.contains(local) else {
            suspendPointerLight()
            return
        }
        pointerLightActive = true
        for button in buttons {
            button.presentPointerLight(at: button.convert(windowPoint, from: nil), edgeRadius: 2.0 * button.bounds.height)
        }
    }
    override func rightMouseDown(with event: NSEvent) {
        guard let menu = contextMenuProvider?() else { super.rightMouseDown(with: event); return }
        contextPresenter.popUp(menu,with:event,for:self)
    }
    let controls = NSView()
    private var style = TaskbarStyle()
    var prefersActiveGlass: Bool { style.usesLiquidGlass }
    override init(frame: NSRect) {
        super.init(frame:frame); clipsToBounds = false; controls.clipsToBounds = false
        backdrop.autoresizingMask = [.width,.height]; controls.autoresizingMask = [.width,.height]
        addSubview(backdrop); addSubview(controls); registerForDraggedTypes([TaskButton.reorderType])
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(_ style: TaskbarStyle) {
        self.style = style; controls.frame = bounds; backdrop.configure(style,size:bounds.size)
        if !PointerLight.enabled(style) { suspendPointerLight(animated: false) }
    }
}

final class BarPanel: NSPanel {
    private let readPresentationSpace: () -> ActiveSpace?
    private let attachDesktopSpace: (Int, UInt64?) -> Void
    private let readDesktopMembership: (Int) -> [UInt64]?
    var desktopPresentationSpace: UInt64?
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
    var pointerCrossed: (() -> Void)?
    private var hasPresented = false
    private(set) var targetPresented = true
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
    private var elevatedLayoutLayers = Set<CALayer>()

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
        let showsSingleCount: Bool
        let merged: Bool
        let compact: Bool
        let hidden: Bool
    }

    func contentAppearance() -> [ContentAppearance] {
        ([shelfButton, runningAppsButton, stickiesButton, clipboardButton] + buttons).map {
            ContentAppearance(id: $0.accessibilityIdentifier(),frame: $0.frame,
                icon: $0.icon.map(ObjectIdentifier.init),text: $0.text,count: $0.count,
                showsSingleCount: $0.showsSingleCount,
                merged: $0.isMergedApp,compact: $0.compactContent,hidden: $0.isHidden)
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
    }

    private var layoutTrackedViews: [(id: String, view: NSView)] {
        var tracked: [(id: String, view: NSView)] = ((shelfButton.isHidden ? [] : [shelfButton])
            + (runningAppsButton.isHidden ? [] : [runningAppsButton])
            + (stickiesButton.isHidden ? [] : [stickiesButton])
            + (clipboardButton.isHidden ? [] : [clipboardButton])
            + buttons).map {
            ($0.accessibilityIdentifier(), $0)
        }
        if !pinnedDivider.isHidden { tracked.append(("__pinned-divider",pinnedDivider)) }
        return tracked
    }

    func reorderOrigins() -> [String:NSRect] {
        Dictionary(uniqueKeysWithValues: layoutTrackedViews.map { ($0.id,$0.view.frame) })
    }

    func layoutPositions() -> [String:LayoutPosition] {
        Dictionary(uniqueKeysWithValues: layoutTrackedViews.map { entry in
            let transform = entry.view.layer?.presentation()?.transform ?? CATransform3DIdentity
            return (entry.id,LayoutPosition(target: entry.view.frame,
                visible: entry.view.frame.offsetBy(dx: transform.m41,dy: transform.m42)))
        })
    }

    func animateLayoutTransition(from positions: [String:LayoutPosition]) {
        // An unchanged inventory refresh must not restart an in-flight animation.
        // Retarget changed slots from their on-screen positions, not the old destinations.
        let tracked = layoutTrackedViews
        let anchor = shelfButton.isHidden ? nil : positions[shelfButton.accessibilityIdentifier()]
        var origins: [String:NSRect] = [:]
        var inserted: [(view: NSView, start: NSRect)] = []
        for entry in tracked {
            let key = entry.id, view = entry.view
            if let old = positions[key] {
                guard old.target.origin != view.frame.origin else { continue }
                origins[key] = old.visible
                continue
            }
            // Newly inserted controls inherit the nearest preceding persistent control's
            // right-edge displacement so they glide in lockstep in both left and center alignment.
            let start: NSRect
            if let preceding = tracked
                .filter({ $0.view !== view && $0.view.frame.minX <= view.frame.minX && positions[$0.id] != nil })
                .max(by: { $0.view.frame.minX < $1.view.frame.minX }),
               let prevOld = positions[preceding.id] {
                start = view.frame.offsetBy(
                    dx: prevOld.visible.maxX - preceding.view.frame.maxX,
                    dy: prevOld.visible.minY - preceding.view.frame.minY
                )
                origins[key] = start
            } else if let anchor {
                start = view.frame.offsetBy(
                    dx: anchor.visible.minX - shelfButton.frame.minX,
                    dy: anchor.visible.minY - shelfButton.frame.minY
                )
                origins[key] = start
            } else {
                start = view.frame
            }
            inserted.append((view, start))
        }
        // Fade newly inserted controls that overlap sliding persistent neighbors
        // underneath them so mid-bar insertions reveal immediately without visual clash.
        let persistent = tracked.compactMap { entry -> (end: NSRect, start: NSRect)? in
            guard let old = positions[entry.id] else { return nil }
            return (entry.view.frame, old.visible)
        }
        let revealing = inserted.compactMap { item -> NSView? in
            let end = item.view.frame, start = item.start
            let overlapsNeighbor = persistent.contains { other in
                if other.end.minX >= end.maxX - 0.5 {
                    return other.start.minX < start.maxX - 0.5
                }
                if other.end.maxX <= end.minX + 0.5 {
                    return other.start.maxX > start.minX + 0.5
                }
                return other.start.intersects(start)
            }
            return overlapsNeighbor ? item.view : nil
        }
        // Match TaskbarControlState's opticalWidth curve (0.18s, 0.16/1/0.3/1) so
        // horizontal slides and capsule width transitions stay locked together.
        animateLayout(from: origins, revealing: revealing, duration: 0.18,
                      timing: CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1))
    }

    func animateReorder(from frames: [String:NSRect]) {
        animateLayout(from: frames, revealing: [], duration: 0.18,
                      timing: CAMediaTimingFunction(controlPoints: 0.16,1,0.3,1))
    }

    func prepareDesktopChange() {
        // Protect the outgoing image before AppKit can change visibility or
        // Space tags. orderOut itself may wait on WindowServer transactions.
        desktopArrivalGeneration += 1
        desktopArrivalPending = true; desktopArrivalScheduled = false
        ignoresMouseEvents = true
        alphaValue = 0
        CATransaction.flush()
        stopMotion()
        hide(nil,preservingDesktopArrival: true)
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
        background.suspendPointerLight(animated: false)
        if hasPersistentDesktopSurface {
            ignoresMouseEvents = true
            stopMotion()
            return
        }
        guard keepsDesktopSurfaceVisible, isVisible, hasPreparedMembership,
              !allowsFullscreenPresentation, !fullscreenActive else { prepareDesktopChange(); return }
        desktopArrivalGeneration += 1
        desktopArrivalPending = true; desktopArrivalScheduled = false
        ignoresMouseEvents = true
        alphaValue = 0
        CATransaction.flush()
        stopMotion()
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
        guard keepsDesktopSurfaceVisible, desktopArrivalPending, alphaValue == 0,
              targetPresented, !fullscreenActive, !allowsFullscreenPresentation,
              let space = desktopPresentationSpace else { return }
        attachDesktopSpace(windowNumber,space)
        guard hasPreparedMembership else { return }
        if !isVisible { super.orderFrontRegardless() }
        attachDesktopSpace(windowNumber,space)
        guard hasPreparedMembership else { hide(nil,preservingDesktopArrival: true); return }
        commitDesktopArrival(allowInactive: true)
    }

    private func presentReadyDesktopSurface() -> Bool {
        guard keepsDesktopSurfaceVisible, isVisible, desktopArrivalPending,
              !allowsFullscreenPresentation, let space = desktopPresentationSpace,
              readPresentationSpace() == ActiveSpace(id: space,kind: .desktop),
              hasPreparedMembership else { return false }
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
            CATransaction.begin(); CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.desktopArrivalGeneration == generation else { return }
                    guard self.isVisible else {
                        self.desktopArrivalScheduled = false
                        return
                    }
                    guard let prepared = self.desktopPresentationSpace,
                          (allowInactive ? self.keepsDesktopSurfaceVisible && !self.fullscreenActive && self.hasOrdinaryPreparedMembership :
                            self.readPresentationSpace() == ActiveSpace(id: prepared,kind: .desktop)),
                          !self.allowsFullscreenPresentation,
                          !self.keepsDesktopSurfaceVisible || self.hasPreparedMembership else {
                        self.orderOut(nil)
                        if allowInactive { self.presentationSettled?() }
                        return
                    }
                    self.desktopArrivalPending = false; self.desktopArrivalScheduled = false
                    CATransaction.begin(); CATransaction.setDisableActions(true)
                    self.background.layer?.opacity = 1
                    CATransaction.commit(); CATransaction.flush()
                    self.alphaValue = 1
                    if allowInactive {
                        self.hasPresented = true
                        CATransaction.flush()
                    }
                    self.presentationSettled?()
                }
            }
            self.background.layer?.opacity = 0
            self.contentView?.layoutSubtreeIfNeeded()
            self.display()
            CATransaction.commit(); CATransaction.flush()
        }
    }

    private func animateLayout(from frames: [String:NSRect], revealing: [NSView], duration: CFTimeInterval,
                               timing: CAMediaTimingFunction) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let moving = layoutTrackedViews.compactMap { entry -> (NSView,NSRect)? in
            guard let old = frames[entry.id] else { return nil }
            guard abs(old.minX-entry.view.frame.minX) > 0.5 || abs(old.minY-entry.view.frame.minY) > 0.5 else {
                // A rapid change can put the destination exactly under the moving
                // view. Discard the old translation instead of letting it jump away.
                entry.view.layer?.removeAnimation(forKey: "reorder-settle")
                return nil
            }
            return (entry.view,old)
        }
        guard !moving.isEmpty || !revealing.isEmpty else { return }
        background.controls.layer?.removeAnimation(forKey: kCATransition)
        reorderMotionGeneration += 1
        let generation = reorderMotionGeneration
        isSettlingLayout = true; ignoresMouseEvents = false
        background.suspendPointerLight()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.reorderMotionGeneration == generation else { return }
            self.resetLayoutZPositions()
            self.isSettlingLayout = false; self.presentationSettled?()
        }
        let revealingViews = Set(revealing.map(ObjectIdentifier.init))
        let revealingLayers = Set(revealing.compactMap(\.layer))
        for layer in elevatedLayoutLayers where layer.superlayer == nil || revealingLayers.contains(layer) || layer.animation(forKey: "reorder-settle") == nil {
            layer.zPosition = 0
            elevatedLayoutLayers.remove(layer)
        }
        for (view,old) in moving {
            if !revealingViews.contains(ObjectIdentifier(view)), let layer = view.layer {
                layer.zPosition = 1
                elevatedLayoutLayers.insert(layer)
            }
            let motion = CABasicAnimation(keyPath: "transform")
            motion.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(old.minX-view.frame.minX,old.minY-view.frame.minY,0))
            motion.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            motion.duration = duration
            motion.timingFunction = timing
            ShelfMotionRate.configure(motion)
            view.layer?.add(motion,forKey: "reorder-settle")
        }
        for view in revealing {
            if let layer = view.layer {
                layer.zPosition = 0
                elevatedLayoutLayers.remove(layer)
            }
            let reveal = CABasicAnimation(keyPath: "opacity")
            reveal.fromValue = Float(0)
            reveal.toValue = Float(1)
            reveal.duration = min(duration, 0.14)
            reveal.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ShelfMotionRate.configure(reveal)
            view.layer?.add(reveal, forKey: "layout-reveal")
        }
        CATransaction.commit()
    }

    let shelfButton = TaskButton()
    let runningAppsButton = TaskButton()
    static let clipboardIcon = NSImage(systemSymbolName:"doc.on.clipboard",accessibilityDescription:L10n.tr("Clipboard"))
    static let pausedIcon = NSImage(systemSymbolName:"pause.circle",accessibilityDescription:L10n.tr("Pause Recording"))
    let clipboardButton = TaskButton()
    let stickiesButton = TaskButton()
    let pinnedDivider = TaskbarPinnedDivider()
    var buttons: [TaskButton] = []
    var groups = Set<String>()
    var displayID: UInt32
    let displayUUID: String
    init(display: DisplayState,
         separateSpaces: Bool = NSScreen.screensHaveSeparateSpaces) {
        _ = TaskbarGlassAppearance.isInstalled
        displayID = display.geometry.id
        displayUUID = display.uuid
        let spaceAPI = PrivateWindowAPI.shared
        self.readPresentationSpace = {
            let states = spaceAPI.activeSpaceStates()
            return display.spaceValue(in: states,separateSpaces: separateSpaces)
        }
        self.attachDesktopSpace = { windowNumber, space in
            spaceAPI.attachToDesktopSpace(windowNumber: windowNumber,space: space,display: display.uuid,
                                           main: display.geometry.id == CGMainDisplayID(),separateSpaces: separateSpaces)
        }
        self.readDesktopMembership = { spaceAPI.spaces(UInt32($0)) }
        self.readOrdinaryDesktopSpaces = {
            guard let catalog = spaceAPI.desktopSpaceIDs() else { return nil }
            return display.spaceValue(in: catalog,separateSpaces: separateSpaces)
        }
        self.attachFullscreenSpace = { windowNumber, space in
            spaceAPI.attachToFullscreenSpace(windowNumber: windowNumber,space: space)
        }
        super.init(contentRect: NSRect(x: display.screen.frame.minX,y: display.screen.frame.minY,width: display.screen.frame.width,height: 32),
                   styleMask: [.borderless,.nonactivatingPanel], backing: .buffered, defer: false)
        title = "ProperMultitask"; identifier = NSUserInterfaceItemIdentifier("taskbar-\(displayID)")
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
        viewport.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        background.controls.wantsLayer = true
        shelfButton.icon = NSImage(systemSymbolName: "square.grid.3x3.fill",accessibilityDescription: L10n.tr("App Panel"))
        shelfButton.isLaunchpadGrid = true
        shelfButton.setAccessibilityLabel(L10n.tr("App Panel")); shelfButton.setAccessibilityIdentifier("taskbar-app-shelf")
        shelfButton.toolTip = L10n.tr("App Panel")
        background.controls.addSubview(shelfButton)
        runningAppsButton.icon = NSImage(systemSymbolName: "square.stack", accessibilityDescription: L10n.tr("Running Apps"))
        runningAppsButton.isLaunchpadGrid = true
        runningAppsButton.setAccessibilityLabel(L10n.tr("Running Apps"))
        runningAppsButton.setAccessibilityIdentifier("taskbar-running-apps")
        runningAppsButton.toolTip = L10n.tr("Running Apps")
        runningAppsButton.isHidden = true
        background.controls.addSubview(runningAppsButton)
        stickiesButton.icon = NSImage(systemSymbolName: "note.text", accessibilityDescription: L10n.tr("Stickies"))
        stickiesButton.isLaunchpadGrid = true
        stickiesButton.setAccessibilityLabel(L10n.tr("Stickies"))
        stickiesButton.setAccessibilityIdentifier("taskbar-stickies")
        stickiesButton.toolTip = L10n.tr("Stickies")
        stickiesButton.isHidden = true
        background.controls.addSubview(stickiesButton)
        clipboardButton.icon = Self.clipboardIcon
        clipboardButton.isLaunchpadGrid = true
        clipboardButton.setAccessibilityLabel(L10n.tr("Clipboard"))
        clipboardButton.setAccessibilityIdentifier("taskbar-clipboard")
        clipboardButton.toolTip = L10n.tr("Clipboard")
        clipboardButton.isHidden = true
        background.controls.addSubview(clipboardButton)
        pinnedDivider.isHidden = true
        background.controls.addSubview(pinnedDivider)
    }
    override func orderFrontRegardless() {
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
        }
        super.orderFrontRegardless()
        if detached { collectionBehavior = behavior }
        if allowsFullscreenPresentation, let space = readPresentationSpace(), space.kind == .fullscreen {
            attachFullscreenSpace(windowNumber,space.id)
        } else if !allowsFullscreenPresentation { attachDesktopSpace(windowNumber,desktopPresentationSpace) }
        commitDesktopArrival()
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
        background.suspendPointerLight(animated: false)
        super.orderOut(sender)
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
    func configureFrame(display: DisplayState, height: CGFloat) {
        let target = NSRect(x: display.screen.frame.minX,y: display.screen.frame.minY,width: display.screen.frame.width,
                            height: height)
        if frame != target {
            if motionActive { cancelSlide(); restingProgress = targetPresented ? 0 : 1 }
            setFrame(target,display: true); viewport.frame = NSRect(origin: .zero,size: target.size)
            background.setFrameSize(target.size); applySlide()
        }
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
        let opacity = background.layer!.presentation()?.opacity ?? (motionActive ? motionOpacityStart : background.layer!.opacity)
        hasPresented = true; targetPresented = visible
        cancelSlide()
        let target = visible ? 0.0 : 1.0
        restingProgress = target
        guard animated, !first, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            applySlide()
            if visible {
                if !presentReadyDesktopSurface() { orderFrontRegardless() }
            } else { orderOut(nil) }
            return
        }
        let layer = background.layer!
        if !visible && fadeOut {
            ignoresMouseEvents = true
            motionStart = start; motionOpacityStart = opacity; motionActive = true; isFadingFullscreen = true
            background.suspendPointerLight()
            let generation = motionGeneration
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = opacity; fade.toValue = 0; fade.duration = 0.12
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ShelfMotionRate.configure(fade)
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
        background.suspendPointerLight()
        let generation = motionGeneration, distance = Double(frame.height+6)
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.y")
        animation.values = (0...60).map { step in
            NSNumber(value: -distance*(start+(target-start)*FullscreenSwipe.eased(Double(step)/60,revealing: visible)))
        }
        animation.duration = duration
        animation.calculationMode = .linear
        ShelfMotionRate.configure(animation)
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
            ShelfMotionRate.configure(restore)
            layer.add(restore,forKey: "fullscreen-fade")
        }
        layer.add(animation,forKey: "fullscreen-swipe")
        CATransaction.commit()
    }
    func stopPresentation() {
        stopMotion(); orderOut(nil)
    }
    func resetDesktopInteraction() {
        background.suspendPointerLight(animated: false)
        _ = background.endReorderPreview()
        for button in buttons + [shelfButton, runningAppsButton, stickiesButton, clipboardButton] {
            button.endFileDrag(); button.hovered = false; button.highlight(false); button.setShortcutBadge(nil, animated: false)
        }
    }
    private func resetLayoutZPositions() {
        guard !elevatedLayoutLayers.isEmpty else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for layer in elevatedLayoutLayers { layer.zPosition = 0 }
        CATransaction.commit()
        elevatedLayoutLayers.removeAll()
    }
    private func cancelLayoutMotion() {
        reorderMotionGeneration += 1; isSettlingLayout = false
        background.controls.layer?.removeAnimation(forKey: kCATransition)
        resetLayoutZPositions()
        ([shelfButton, runningAppsButton, stickiesButton, clipboardButton, pinnedDivider]+buttons).forEach {
            $0.layer?.removeAnimation(forKey: "reorder-settle")
            $0.layer?.removeAnimation(forKey: "layout-reveal")
        }
    }
    private func stopMotion() {
        cancelLayoutMotion()
        cancelSlide()
    }
    override func mouseEntered(with event: NSEvent) { pointerCrossed?() }
    override func mouseExited(with event: NSEvent) { pointerCrossed?() }
    func containsLauncher(at point: NSPoint) -> Bool {
        guard !shelfButton.isHidden else { return false }
        let rect = convertToScreen(shelfButton.convert(shelfButton.bounds,to:nil))
        guard rect.contains(point) else { return false }
        let style = shelfButton.style
        guard style.isVista, point.y >= frame.minY + style.metrics.barHeight else { return true }
        let radius = style.orbDiameter/2
        return hypot(point.x-rect.midX,point.y-(rect.maxY-radius)) <= radius
    }
    func containsBar(at point: NSPoint) -> Bool {
        let style = shelfButton.style
        return frame.contains(point) && (!style.isVista || point.y < frame.minY + style.metrics.barHeight || containsLauncher(at:point))
    }
    func passesThrough(at point: NSPoint) -> Bool {
        let style = shelfButton.style
        if style.isVista { return !containsBar(at:point) }
        guard !isSettlingLayout, style.layout.isFloating else { return false }
        guard frame.insetBy(dx: -4, dy: -4).contains(point) else { return true }
        return !containsControl(at:point)
    }
    func containsControl(at point: NSPoint) -> Bool {
        (buttons + [shelfButton, runningAppsButton, stickiesButton, clipboardButton]).contains { b in
            !b.isHidden && convertToScreen(b.convert(b.bounds,to: nil)).contains(point)
        }
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
