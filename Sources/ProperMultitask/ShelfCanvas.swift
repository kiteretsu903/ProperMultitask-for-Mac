import AppKit
import SwiftUI
import TaskbarCore

@MainActor protocol ShelfPanelContentAppearance: AnyObject {
    var prefersActiveGlass: Bool { get }
}

extension ShelfRevealHost: ShelfPanelContentAppearance {
    var prefersActiveGlass: Bool { canvas.usesLiquidGlass }
}
extension ShelfGenieSurface: ShelfPanelContentAppearance {
    var prefersActiveGlass: Bool { revealHost?.canvas.usesLiquidGlass == true }
}

final class ShelfPanel: NSPanel {
    var prefersActiveGlass: Bool {
        (contentView as? any ShelfPanelContentAppearance)?.prefersActiveGlass == true
    }
    private weak var pointerTile: ShelfTile?
    private var productCanvas: ShelfCanvas? {
        ((contentView as? ShelfGenieSurface)?.revealHost ?? contentView as? ShelfRevealHost)?.canvas ?? contentView as? ShelfCanvas
    }
    private var restingCollectionBehavior: NSWindow.CollectionBehavior?
    private var spaceMoveToken: UInt64 = 0
    override func orderFrontRegardless() {
        let needsSpaceMove = !isVisible || !isOnActiveSpace
        if needsSpaceMove {
            if restingCollectionBehavior == nil {
                restingCollectionBehavior = collectionBehavior.subtracting(.canJoinAllSpaces)
            }
            collectionBehavior = restingCollectionBehavior!.union(.moveToActiveSpace)
            spaceMoveToken &+= 1
            let token = spaceMoveToken
            DispatchQueue.main.async { [weak self] in
                guard let self, self.spaceMoveToken == token, let resting = self.restingCollectionBehavior else { return }
                self.restingCollectionBehavior = nil
                self.collectionBehavior = resting
            }
        }
        super.orderFrontRegardless()
    }
    override func sendEvent(_ event: NSEvent) {
        // Keep one complete pointer sequence on the layout-selected native input
        // adapter while the SwiftUI page scenes and CA viewport move beneath it.
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            productCanvas?.finishCloseForPointer(at:event.locationInWindow)
        }
        if event.type == .leftMouseDown {
            if let search = productCanvas?.search, !search.bounds.contains(search.convert(event.locationInWindow,from:nil)) {
                search.cancelPendingInput()
            }
            pointerTile = nil
            if let host = (contentView as? ShelfGenieSurface)?.revealHost ?? contentView as? ShelfRevealHost {
                host.canvas.beforePointerHit?()
                if host.canvas.handlePointerDownDuringCategoryDensityMotion(at:event.locationInWindow) { return }
                if host.canvas.exitEditingOnBlankClick(at:event.locationInWindow) { return }
                if let parent = host.superview,
               let tile = host.hitTest(parent.convert(event.locationInWindow,from: nil)) as? ShelfTile {
                pointerTile = tile; tile.mouseDown(with: event); return
                }
            }
        } else if event.type == .leftMouseDragged, let tile = pointerTile, tile.window === self {
            tile.mouseDragged(with: event); return
        } else if event.type == .leftMouseUp, let tile = pointerTile {
            pointerTile = nil
            if tile.window === self { tile.mouseUp(with: event) }
            return
        }
        super.sendEvent(event)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        if let editor = firstResponder as? NSTextView, !editor.hasMarkedText() {
            return LocalKeyEquivalentMenu.performStandardEdit(with: event, on: editor)
        }
        return false
    }
}

@MainActor final class ShelfPageLayout {
    let geometry = ShelfContentLayout()
    var changed: (() -> Void)?
    var preparedPageRange: ClosedRange<Int>? { didSet { if oldValue != preparedPageRange { changed?() } } }
    func frame(at index:Int) -> CGRect? { geometry.frame(at:index) }
    private(set) var revision = 0
    func invalidate() { revision += 1; changed?() }
    func indices(in viewport:CGRect) -> [Int] {
        guard geometry.count > 0, geometry.width > 0 else { return [] }
        if geometry.verticalList { return geometry.listIndices(in:viewport) }
        let first = max(0,Int(floor(viewport.minX/geometry.width)))
        let last = Int(ceil(viewport.maxX/geometry.width))-1
        let lower = min(first,preparedPageRange?.lowerBound ?? first)
        let upper = min(geometry.pageCount-1,max(last,preparedPageRange?.upperBound ?? last))
        return (lower...max(lower,upper)).flatMap { geometry.indices(on:$0) }
    }
}

final class ShelfScrollView: NSScrollView {
    private let listEdgeMask = CAGradientLayer()
    func updateListEdges(vertical: Bool? = nil, content activeSurface: ShelfContentSurface? = nil) {
        let activeList: Bool
        let targetContent: ShelfContentSurface
        if let vertical, let activeSurface {
            activeList = vertical; targetContent = activeSurface
        } else {
            guard let canvas, canvas.scroll === self, canvas.verticalList else {
                layer?.mask = nil; return
            }
            activeList = true; targetContent = canvas.content
        }
        guard activeList else { layer?.mask = nil; return }
        let maximum = max(0,targetContent.bounds.height-contentView.bounds.height)
        let top = contentView.bounds.minY > 1
        let bottom = contentView.bounds.minY < maximum-1
        guard top || bottom else { layer?.mask = nil; return }
        let fade = min(14,max(1,bounds.height/2))/max(1,bounds.height)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        listEdgeMask.frame = CGRect(origin:.zero,size:bounds.size)
        listEdgeMask.startPoint = CGPoint(x:0.5,y:isFlipped ? 0 : 1)
        listEdgeMask.endPoint = CGPoint(x:0.5,y:isFlipped ? 1 : 0)
        listEdgeMask.locations = [0,NSNumber(value:Double(fade)),NSNumber(value:Double(1-fade)),1]
        let opaque = NSColor.black.cgColor, clear = NSColor.clear.cgColor
        listEdgeMask.colors = [top ? clear : opaque,opaque,opaque,bottom ? clear : opaque]
        layer?.mask = listEdgeMask
        CATransaction.commit()
    }
    // The letter index is the visible list navigation; native wheel scrolling
    // stays enabled without a scrollbar. Reject automatic scroller setup before it changes the
    // clip geometry. Toggling scrollers during layout resets horizontal paging.
    override var hasVerticalScroller: Bool { get { super.hasVerticalScroller } set { super.hasVerticalScroller = false } }
    override var hasHorizontalScroller: Bool { get { super.hasHorizontalScroller } set { super.hasHorizontalScroller = false } }
    weak var canvas: ShelfCanvas?
    override func scrollWheel(with event: NSEvent) {
        guard let canvas else { return }
        canvas.suspendPointerLight()
        if canvas.routeWheel(event) { return }
        if canvas.verticalList { scrollNatively(event) }
    }
    func scrollNatively(_ event:NSEvent) {
        canvas?.noteNativeScrollEvent(event)
        super.scrollWheel(with:event)
        canvas?.verticalScrolled()
    }
    override func reflectScrolledClipView(_ clipView:NSClipView) {
        super.reflectScrolledClipView(clipView)
        if let canvas, canvas.scroll === self {
            canvas.content.prepare()
            if canvas.verticalList { canvas.verticalScrolled() }
        }
        else { (documentView as? ShelfContentSurface)?.prepare() }
    }
}

// The real root scroll view stays mounted here through folder transitions.
final class ShelfRootBackdrop: NSView {
    var interactive = true
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { interactive ? super.hitTest(point) : nil }
}

/// Carries a root browse scroll view so cross-section 3D transforms live on
/// `layer.sublayerTransform`, which AppKit view-layer geometry sync never resets.
final class ShelfBrowseStage: NSView {
    var interactive = true
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard interactive else { return nil }
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// AppKit owns the canvas backing layer's sublayer order. Give drag artwork a
/// dedicated view so content reloads and scope changes cannot cover/remove it.
final class ShelfDragOverlay: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Preserve child input and drag destinations without intercepting canvas space.
private final class ShelfPassThroughView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

private struct ShelfLiftOutline: Shape {
    let path: Path
    func path(in rect: CGRect) -> Path { path }
}

@MainActor private struct ShelfGlassLiftPlateContent: View {
    let outline: Path
    let size: CGSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var body: some View {
        ShelfGlassMotionSurface.folder(
            shape:ShelfLiftOutline(path:outline),
            shapeBounds:CGRect(origin:.zero,size:size),
            containerSize:size,
            dark:scheme == .dark,
            opaque:opaque
        ).frame(width:size.width,height:size.height)
            .accessibilityHidden(true)
    }
}

@MainActor final class ShelfGlassRestingShadowState: ObservableObject {
    struct Value: Equatable {
        var pageLarge = false
        var tileLarge = false
        var visible = false
    }
    @Published private(set) var value = Value()
    func update(pageLarge: Bool, tileLarge: Bool, visible: Bool) {
        let next = Value(pageLarge:pageLarge,tileLarge:tileLarge,visible:visible)
        guard value != next else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { value = next }
    }
}

@MainActor private struct ShelfGlassLiftShadowContent: View {
    let outline: Path
    let size: CGSize
    let inset: CGFloat
    var body: some View {
        ShelfExteriorShadow(shape:ShelfLiftOutline(path:outline),opacity:0.28,radius:10,y:5)
            .frame(width:size.width,height:size.height)
            .padding(inset)
            .accessibilityHidden(true)
    }
}

@MainActor private struct ShelfGlassRestingShadowContent: View {
    let outline: Path
    let size: CGSize
    let cornerReferenceSize: CGFloat
    let inset: CGFloat
    @ObservedObject var state: ShelfGlassRestingShadowState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var body: some View {
        let value = state.value
        let dark = scheme == .dark
        ZStack {
            if value.visible {
                if !opaque {
                    ShelfExteriorShadow(
                        shape:ShelfLiftOutline(path:outline),
                        opacity:ShelfGlassMotionSurface<ShelfLiftOutline>.folderShadowOpacity(dark:dark,large:value.pageLarge),
                        radius:ShelfGlassMotionSurface<ShelfLiftOutline>.folderShadowRadius(large:value.pageLarge),
                        y:ShelfGlassMotionSurface<ShelfLiftOutline>.folderShadowY(large:value.pageLarge)
                    )
                    .frame(width:size.width,height:size.height)
                }
                if let shadow = ShelfIconGeometry.shadowImage {
                    let scale = CGFloat(ShelfIconGeometry.rendition)*ShelfIconGeometry.bodyFraction/max(1,cornerReferenceSize)
                    let cap = 63.5/scale
                    let outset = cornerReferenceSize*ShelfIconGeometry.outsetFraction
                    Image(decorative:shadow,scale:scale)
                        .resizable(capInsets:EdgeInsets(top:cap,leading:cap,bottom:cap,trailing:cap),resizingMode:.stretch)
                        .frame(width:size.width+outset*2,height:size.height+outset*2)
                        .opacity(Double(ShelfIconGeometry.shadowOpacity(liquidGlass:true,large:value.tileLarge)))
                }
            }
        }
        .frame(width:size.width+inset*2,height:size.height+inset*2)
        .accessibilityHidden(true)
    }
}

/// Live Liquid Glass drag carrier for folders on macOS 26+.
/// Tracks pointer translation via `frame.origin` and grab-anchored scaling via
/// `layer.sublayerTransform` so AppKit view-layer geometry sync never resets
/// translation to `(0, 0)` or scale back to `1.0` during display passes.
@MainActor final class ShelfGlassLiftView: NSView {
    static let shadowInset: CGFloat = 36
    let shadowHost: NSView
    let restingShadowHost: NSView
    let restingShadowState = ShelfGlassRestingShadowState()
    let glassHost: NSView
    private let artworkView = ShelfDragOverlay()
    private let grabLocal: CGPoint
    let cardSize: CGSize

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(size: CGSize, contour: ConcentricCapsule, anchorPoint: CGPoint, pointer: NSPoint, artwork: CGImage?, scale: CGFloat) {
        cardSize = size
        grabLocal = CGPoint(x:anchorPoint.x*size.width,y:anchorPoint.y*size.height)
        let initialOrigin = CGPoint(x:pointer.x-grabLocal.x,y:pointer.y-grabLocal.y)
        let outline = Path(contour.path(in:CGRect(origin:.zero,size:size)))
        let shadow = NSHostingView(rootView:ShelfGlassLiftShadowContent(outline:outline,size:size,inset:Self.shadowInset))
        let restingShadow = NSHostingView(rootView:ShelfGlassRestingShadowContent(outline:outline,size:size,cornerReferenceSize:contour.shadowReference(in:size),inset:Self.shadowInset,state:restingShadowState))
        let glass = NSHostingView(rootView:ShelfGlassLiftPlateContent(outline:outline,size:size))
        shadowHost = shadow
        restingShadowHost = restingShadow
        glassHost = glass
        super.init(frame:CGRect(origin:initialOrigin,size:size))
        wantsLayer = true; clipsToBounds = false
        setAccessibilityElement(false); setAccessibilityHidden(true)

        let shadowFrame = CGRect(x:-Self.shadowInset,y:-Self.shadowInset,
                                 width:size.width+Self.shadowInset*2,height:size.height+Self.shadowInset*2)
        shadow.sizingOptions = []; shadow.wantsLayer = true; shadow.clipsToBounds = false
        shadow.frame = shadowFrame
        shadow.alphaValue = 0
        shadow.setAccessibilityElement(false); shadow.setAccessibilityHidden(true)

        restingShadow.sizingOptions = []; restingShadow.wantsLayer = true; restingShadow.clipsToBounds = false
        restingShadow.frame = shadowFrame
        restingShadow.alphaValue = 0
        restingShadow.isHidden = true
        restingShadow.setAccessibilityElement(false); restingShadow.setAccessibilityHidden(true)

        glass.sizingOptions = []; glass.wantsLayer = true; glass.clipsToBounds = false
        glass.frame = CGRect(origin:.zero,size:size)
        glass.setAccessibilityElement(false); glass.setAccessibilityHidden(true)

        artworkView.frame = CGRect(origin:.zero,size:size)
        artworkView.wantsLayer = true; artworkView.clipsToBounds = false
        artworkView.layer?.contents = artwork
        artworkView.layer?.contentsScale = scale
        artworkView.layer?.contentsGravity = .resizeAspect
        artworkView.setAccessibilityElement(false); artworkView.setAccessibilityHidden(true)

        addSubview(shadow)
        addSubview(restingShadow)
        addSubview(glass)
        addSubview(artworkView)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func origin(for pointer: NSPoint) -> CGPoint {
        CGPoint(x:pointer.x-grabLocal.x,y:pointer.y-grabLocal.y)
    }

    private func scaleTransform(x sx: CGFloat, y sy: CGFloat) -> NSValue {
        let toOrigin = CATransform3DMakeTranslation(-grabLocal.x,-grabLocal.y,0)
        let scaled = CATransform3DMakeScale(sx,sy,1)
        let back = CATransform3DMakeTranslation(grabLocal.x,grabLocal.y,0)
        return NSValue(caTransform3D:CATransform3DConcat(CATransform3DConcat(toOrigin,scaled),back))
    }

    private func animateShadowOpacity(to target: CGFloat, duration: Double) {
        let old = shadowHost.layer?.presentation()?.opacity ?? Float(shadowHost.alphaValue)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        shadowHost.alphaValue = target
        CATransaction.commit()
        guard let shadowLayer = shadowHost.layer else { return }
        let fade = CABasicAnimation(keyPath:"opacity")
        fade.fromValue = old; fade.toValue = Float(target)
        fade.duration = ShelfInteractionMotion.reduced ? 0.10 : duration
        fade.timingFunction = CAMediaTimingFunction(controlPoints:0.2,0.8,0.2,1)
        ShelfMotionRate.configure(fade)
        shadowLayer.add(fade,forKey:"shelf-opacity")
    }

    func prepare(at pointer: NSPoint, initialScale: CGFloat) {
        let targetOrigin = origin(for:pointer)
        restingShadowState.update(pageLarge:false,tileLarge:false,visible:false)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer?.removeAllAnimations()
        shadowHost.layer?.removeAllAnimations()
        restingShadowHost.layer?.removeAllAnimations()
        frame = CGRect(origin:targetOrigin,size:cardSize)
        alphaValue = 1
        shadowHost.alphaValue = 0
        restingShadowHost.alphaValue = 0
        restingShadowHost.isHidden = true
        layer?.sublayerTransform = scaleTransform(x:initialScale,y:initialScale).caTransform3DValue
        CATransaction.commit()
        layoutSubtreeIfNeeded()
    }

    func lift(scale: CGFloat, duration: Double) {
        if let layer {
            ShelfInteractionMotion.set(layer,"sublayerTransform",scaleTransform(x:scale,y:scale),duration:duration)
        }
        animateShadowOpacity(to:1,duration:duration)
    }

    func move(to pointer: NSPoint) {
        let targetOrigin = origin(for:pointer)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer?.removeAnimation(forKey:"shelf-position")
        frame.origin = targetOrigin
        CATransaction.commit()
    }

    func settle(to pointer: NSPoint, scaleX: CGFloat, scaleY: CGFloat, duration: Double,
                restingShadow: (pageLarge: Bool, tileLarge: Bool)? = nil) {
        let effectiveDuration = ShelfInteractionMotion.reduced ? 0.10 : duration
        let timing = CAMediaTimingFunction(controlPoints:0.2,0.8,0.2,1)
        let targetOrigin = origin(for:pointer)
        let fromPosition = layer?.presentation()?.position ?? layer?.position ?? frame.origin
        let targetTransformValue = scaleTransform(x:scaleX,y:scaleY)
        let targetTransform = targetTransformValue.caTransform3DValue
        let fromTransform = layer?.presentation()?.sublayerTransform ?? layer?.sublayerTransform ?? CATransform3DIdentity
        let fromShadowOpacity = shadowHost.layer?.presentation()?.opacity ?? Float(shadowHost.alphaValue)
        let fromRestingOpacity = restingShadowHost.isHidden ? Float(0) : (restingShadowHost.layer?.presentation()?.opacity ?? Float(restingShadowHost.alphaValue))

        if let restingShadow {
            restingShadowState.update(pageLarge:restingShadow.pageLarge,tileLarge:restingShadow.tileLarge,visible:true)
        } else {
            restingShadowState.update(pageLarge:false,tileLarge:false,visible:false)
        }

        CATransaction.begin(); CATransaction.setDisableActions(true)
        frame.origin = targetOrigin
        layer?.sublayerTransform = targetTransform
        shadowHost.alphaValue = 0
        if restingShadow != nil {
            restingShadowHost.isHidden = false
            restingShadowHost.alphaValue = 1
            restingShadowHost.layoutSubtreeIfNeeded()
            restingShadowHost.displayIfNeeded()
        } else {
            restingShadowHost.alphaValue = 0
            restingShadowHost.isHidden = true
        }
        CATransaction.commit()
        let targetPosition = layer?.position ?? targetOrigin

        func pin(_ animation: CABasicAnimation, on targetLayer: CALayer, key: String) {
            animation.duration = effectiveDuration
            animation.timingFunction = timing
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = false
            ShelfMotionRate.configure(animation)
            targetLayer.add(animation,forKey:key)
        }

        if let layer {
            if fromPosition != targetPosition {
                let move = CABasicAnimation(keyPath:"position")
                move.fromValue = NSValue(point:fromPosition)
                move.toValue = NSValue(point:targetPosition)
                pin(move,on:layer,key:"shelf-position")
            }
            if !CATransform3DEqualToTransform(fromTransform,targetTransform) {
                let scale = CABasicAnimation(keyPath:"sublayerTransform")
                scale.fromValue = NSValue(caTransform3D:fromTransform)
                scale.toValue = targetTransformValue
                pin(scale,on:layer,key:"shelf-sublayerTransform")
            }
        }
        if let shadowLayer = shadowHost.layer, abs(fromShadowOpacity) > 0.001 {
            let fade = CABasicAnimation(keyPath:"opacity")
            fade.fromValue = fromShadowOpacity; fade.toValue = Float(0)
            pin(fade,on:shadowLayer,key:"shelf-opacity")
        }
        if restingShadow != nil, let restingLayer = restingShadowHost.layer, abs(1 - fromRestingOpacity) > 0.001 {
            let fade = CABasicAnimation(keyPath:"opacity")
            fade.fromValue = fromRestingOpacity; fade.toValue = Float(1)
            pin(fade,on:restingLayer,key:"shelf-opacity")
        }
    }

    func teardown() {
        layer?.removeAllAnimations()
        shadowHost.layer?.removeAllAnimations()
        restingShadowHost.layer?.removeAllAnimations()
        removeFromSuperview()
    }
}


final class ShelfTile: NSView {
    weak var canvas: ShelfCanvas?
    var content: ShelfTileContent?
    var chosen = false { didSet { if oldValue != chosen { refreshAccessibility(); visual.feedback(tile:self) } } }
    var folderTarget = false { didSet { if oldValue != folderTarget { visual.feedback(tile:self) } } }
    var pressed = false { didSet { if oldValue != pressed { visual.feedback(tile:self); canvas?.listSelection.update() } } }
    let removeButton = ShelfRemoveButton(frame: .zero)
    let semantics = ShelfTileAccessibility()
    private var pageAccessible = true
    func setPageAccessible(_ visible: Bool) {
        pageAccessible = visible; refreshAccessibility()
    }
    private func refreshAccessibility() {
        let interactive = content?.presentation != .letterHeader
        let value = ShelfTileAccessibility.Value(visible:pageAccessible && !dragConcealed,
            enabled:content?.canActivate == true,selected:interactive && chosen,
            name:content?.name ?? "",identifier:"shelf-item-"+(content?.id ?? ""),
            help:content?.detail ?? "")
        if semantics.value != value { semantics.value = value }
    }
    private var longPress: Timer?
    private var enteredEditing = false
    func cancelLongPress() { longPress?.invalidate(); longPress = nil }
    func cancelTransientPress() {
        cancelLongPress()
        origin = nil; dragStarted = false; pressedID = nil; pressed = false
    }
    @objc func removeApplication() {
        guard semantics.value.visible, window?.isVisible == true, canvas?.bodyInputBlocked != true, canvas?.editingApps == true, !removeButton.isHidden, let id = content?.id else { return }
        canvas?.removeApp?(id)
    }
    func updateRemovalControl() {
        visual.setEditing(canvas?.editingApps == true && !dragConcealed && content?.presentation != .letterHeader)
        let kind = content.flatMap { $0.folder || $0.presentation == .letterHeader ? nil : canvas?.removalKind?($0.id) }
        removeButton.isHidden = canvas?.editingApps != true || kind == nil || kind == .protected
        refreshAccessibility()
        removeButton.renderingMode = canvas?.rendersLiquidGlass == true ? .liquidGlass : .normal
        removeButton.calibratedGlass = canvas?.calibratedGlassControls == true
        removeButton.toolTip = L10n.tr("Move to Trash")
        let art = visibleArtworkFrame
        removeButton.frame = content?.presentation == .list ? NSRect(x:bounds.width-36,y:(bounds.height-24)/2,width:24,height:24) : NSRect(x: max(0,art.minX-9),y: max(0,art.minY-9),width: 24,height: 24)
        removeButton.presentation.update { $0.frame = removeButton.frame }
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { cancelLongPress() }
        // The page scene owns visible motion. Reparenting a system input
        // adapter must not reset the retained scene's editing epoch.
        super.viewWillMove(toWindow:newWindow)
    }
    private var origin: NSPoint?
    private var dragStarted = false
    private(set) var pressedID: String?
    let visual = ShelfTileVisual()
    private var visualSize = NSSize.zero
    private var dragConcealed = false
    var inFolderFlight: Bool { visual.motion.value.flyingPreviews != nil }
    func setFlyingPreviews(_ ids:Set<String>?) {
        guard visual.motion.value.flyingPreviews != ids else { return }
        // The page-wide exterior shadow must also release the departing tile.
        visual.motion.update { $0.flyingPreviews = ids }
        if content?.folder == true { visual.motion.activityChanged?() }
        visual.feedback(tile:self,animated:false)
        alphaValue = canvas?.dragOpacity(for:content?.id ?? "") ?? 1
    }
    var captionFrame: NSRect {
        NSRect(x:4,y:labelY,width:bounds.width-8,height:max(14,min(34,bounds.height-labelY)))
    }
    /// Capture the unpressed preview arrangement without its resting plate.
    func folderPreviewImage() -> CGImage? {
        guard let item = content else { return nil }
        let face = ShelfTileFace(item:item,size:bounds.size)
        let renderer = ImageRenderer(content:ShelfTileArtworkContent(face:face,includePlate:false)
            .environment(\.colorScheme,effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? .dark : .light))
        let scale = window?.backingScaleFactor ?? 2
        renderer.scale = scale
        let rect = visibleArtworkFrame
        return renderer.cgImage?.cropping(to:CGRect(x:rect.minX*scale,y:rect.minY*scale,width:rect.width*scale,height:rect.height*scale))
    }
    private var assigningInputOpacity = false
    override var alphaValue: CGFloat {
        didSet { if !assigningInputOpacity { visual.setOpacity(Double(alphaValue)) } }
    }
    override var isFlipped: Bool { true }
    override var allowsVibrancy: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override init(frame: NSRect) {
        super.init(frame: frame); wantsLayer = true
        setAccessibilityElement(false); setAccessibilityHidden(true)
        removeButton.isHidden = true; removeButton.target = self; removeButton.action = #selector(removeApplication); addSubview(removeButton)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        (superview as? ShelfContentSurface)?.accessibilityHitTest(point) ?? super.accessibilityHitTest(point)
    }
    private var geometry: ShelfTileGeometry { ShelfTileGeometry(content:content,bounds:bounds) }
    static func gridArtworkFrame(_ size: NSSize, category: Bool) -> NSRect {
        ShelfTileGeometry.gridArtworkFrame(size,category:category)
    }
    var artworkFrame: NSRect { geometry.artworkFrame }
    var visibleArtworkFrame: NSRect { geometry.visibleArtworkFrame }
    var labelY: CGFloat { geometry.labelY }
    func previewFrame(_ index: Int) -> NSRect { geometry.previewFrame(index) }
    func entrancePreviewFrame(_ index: Int) -> NSRect { geometry.entrancePreviewFrame(index) }
    func containsPointerTarget(_ point: NSPoint) -> Bool {
        guard let presentation = content?.presentation else { return false }
        switch presentation {
        case .grid: return visibleArtworkFrame.contains(point)
        case .list: return listSelectionFrame.contains(point)
        case .letterHeader: return false
        }
    }
    var listSelectionFrame: NSRect {
        let nameWidth = ((content?.name ?? "") as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:15)]).width
        let displayedWidth = min(max(0,bounds.width-100),ceil(nameWidth))
        return NSRect(x:2,y:3,width:min(bounds.width-4,62+displayedWidth+12-2),height:bounds.height-6)
    }
    func target(at point: NSPoint) -> String? {
        guard let item = content else { return nil }
        if item.folder && item.size != .small && canvas?.editingApps != true {
            if item.presentation == .grid, let badge = item.notificationBadge, !badge.isEmpty,
               NotificationBadgeStyle.shelfGridBadgePath(for: badge, tileSize: bounds.size, artworkFrame: visibleArtworkFrame).path.contains(point) {
                return item.id
            }
            for index in 0..<item.directPreviewCount where previewFrame(index).contains(point) { return item.previewIDs[index] }
        }
        return item.id
    }
    override func layout() {
        super.layout()
        if visualSize != bounds.size { rebuildVisual() }
        updateRemovalControl()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); rebuildVisual() }
    func rebuildVisual() {
        visualSize = bounds.size
        visual.configure(tile:self)
        updateRemovalControl()
    }
    func setDragConcealed(_ hidden: Bool, animated: Bool = true) {
        visual.setEditing(canvas?.editingApps == true && !hidden,animated:!hidden)
        if !animated { layer?.removeAnimation(forKey:"shelf-caption") }
        guard hidden != dragConcealed else { return }
        dragConcealed = hidden; refreshAccessibility()
        visual.setOpacity(hidden ? 0 : 1,animated:animated)
        let old = layer?.presentation()?.opacity ?? Float(alphaValue)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        assigningInputOpacity = true
        alphaValue = hidden ? 0 : 1
        assigningInputOpacity = false
        CATransaction.commit()
        if animated, let layer {
            let fade = CABasicAnimation(keyPath:"opacity"); fade.fromValue = old; fade.toValue = hidden ? Float(0) : Float(1)
            fade.duration = 0.10; fade.timingFunction = CAMediaTimingFunction(name:.easeOut)
            ShelfMotionRate.configure(fade)
            layer.add(fade,forKey:"shelf-caption")
        } else { layer?.removeAnimation(forKey:"shelf-caption") }
    }
    func snapshotArtwork(dragSurrogate: Bool = true) -> CGImage? {
        rebuildVisual()
        return visual.artworkImage(scale:window?.backingScaleFactor ?? 2,appearance:effectiveAppearance,dragSurrogate:dragSurrogate)
    }
    var folderContour: ConcentricCapsule { geometry.folderContour }
    func configure(_ value: ShelfTileContent, canvas: ShelfCanvas) {
        if content?.id != value.id {
            cancelLongPress()
            visual.setEditing(false,animated:false)
        }
        self.canvas = canvas
        isHidden = false
        setDragConcealed(canvas.dragOpacity(for:value.id) == 0,animated:false)
        folderTarget = canvas.dropFolderTarget == value.id
        if let old = content, old == value { updateRemovalControl(); return }
        let reused = content?.id != value.id
        pressed = false; content = value
        if reused { canvas.applyReflow(to:self,animated:false) }
        rebuildVisual()
    }
    func applyArtwork(_ images: [CGImage]) {
        guard let old = content else { return }
        guard old.artwork.count != images.count || !zip(old.artwork,images).allSatisfy({ $0 === $1 }) else { return }
        content?.artwork = images; rebuildVisual()
    }
    func activateItem() -> Bool {
        guard superview === canvas?.content, semantics.value.visible, semantics.value.enabled, canvas?.bodyInputBlocked != true,
              window?.isVisible == true, !isHiddenOrHasHiddenAncestor, let id = content?.id else { return false }
        canvas?.activate?(id); return true
    }
    func showContextMenu() -> Bool {
        guard superview === canvas?.content, semantics.value.visible, content?.presentation != .letterHeader, canvas?.bodyInputBlocked != true, window?.isVisible == true,
              !isHiddenOrHasHiddenAncestor, let id = content?.id else { return false }
        // AX must return before native menu tracking begins, allowing the
        // accessibility client to query and choose the newly opened menu.
        RunLoop.main.perform(inModes:[.common]) { [weak self] in
            MainActor.assumeIsolated {
            guard let self, self.superview === self.canvas?.content, self.content?.id == id, self.semantics.value.visible,
                  self.canvas?.bodyInputBlocked != true, self.window?.isVisible == true,
                  !self.isHiddenOrHasHiddenAncestor, let menu = self.canvas?.contextMenuForItem?(id) else { return }
            self.canvas?.contextMenuPresenter.popUp(menu,at:NSPoint(x:self.bounds.midX,y:self.bounds.midY),for:self)
            }
        }
        return true
    }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow,from: nil)
        guard content?.available != false, canvas?.bodyInputBlocked != true,
              containsPointerTarget(point), let id = target(at: point) else { return }
        cancelLongPress(); enteredEditing = false
        pressedID = id
        origin = event.locationInWindow; dragStarted = false; pressed = true
        canvas?.keyboardFocusVisible = false
        canvas?.arm(id); window?.makeFirstResponder(canvas?.content)
        guard canvas?.editingApps == false, content?.presentation != .letterHeader else { return }
        let timer = Timer(timeInterval: 0.6,repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.origin != nil, !self.dragStarted, self.window?.isVisible == true,
                      !self.isHidden, self.canvas?.bodyInputBlocked != true else { return }
                self.enteredEditing = true; self.pressed = false
                self.canvas?.release(id,inside: false)
                self.canvas?.setEditingApps(true)
                self.cancelLongPress()
            }
        }
        longPress = timer; RunLoop.main.add(timer,forMode: .common)
    }
    override func mouseDragged(with event: NSEvent) {
        guard canvas?.bodyInputBlocked != true, let origin, let id = content?.id, !dragStarted,
              hypot(event.locationInWindow.x-origin.x,event.locationInWindow.y-origin.y) >= 5 else { return }
        var pointerReleased: Bool {
            (NSEvent.pressedMouseButtons & 1) == 0 ||
                NSApp.nextEvent(matching:.leftMouseUp,until:.distantPast,inMode:.eventTracking,dequeue:false) != nil
        }
        cancelLongPress()
        if pointerReleased { dragStarted = true; pressed = false; canvas?.release(id,inside:false); return }
        guard let nonce = canvas?.beginDrag?(id) else { return }
        dragStarted = true; pressed = false
        canvas?.dragGrabOffset = convert(origin,from: nil)
        let item = NSPasteboardItem(); item.setString(id,forType: ShelfCanvas.dragType); item.setString(nonce.uuidString,forType: ShelfCanvas.nonceType)
        let dragging = NSDraggingItem(pasteboardWriter: item)
        // AppKit owns the drag lifecycle; one compositor layer owns its image.
        // A transparent native image avoids a second, mismatched drag snapshot.
        canvas?.startLift(tile:self,point:canvas!.convert(event.locationInWindow,from:nil))
        if pointerReleased {
            canvas?.endDrag?(); canvas?.clearDrop(); canvas?.dragGrabOffset = nil; canvas?.finishLiftImmediately()
            return
        }
        dragging.setDraggingFrame(NSRect(x:0,y:0,width:1,height:1),contents:NSImage(size:NSSize(width:1,height:1)))
        let session = beginDraggingSession(with: [dragging],event: event,source: canvas!.nativeDragSource(id:id,nonce:nonce))
        session.animatesToStartingPositionsOnCancelOrFail = false
    }
    override func mouseUp(with event: NSEvent) {
        defer { cancelTransientPress() }
        guard !enteredEditing, !dragStarted, let id = pressedID else { return }
        let point = convert(event.locationInWindow,from: nil)
        canvas?.release(id,inside: containsPointerTarget(point) && target(at: point) == id)
    }
    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow,from: nil)
        guard containsPointerTarget(point), let id = content?.id, let menu = canvas?.contextMenuForItem?(id) else { return }; canvas?.keyboardFocusVisible = false; canvas?.select(id)
        canvas?.contextMenuPresenter.popUp(menu,with:event,for:self)
    }

}

@MainActor final class ShelfCanvas: NSView {
    static let dragType = NSPasteboard.PasteboardType("app.propermultitask.shelf.identity")
    static let nonceType = NSPasteboard.PasteboardType("app.propermultitask.shelf.nonce")
    let material = MaterialSurface()
    let search = ShelfSearchControl()
    private var searchResizePulse: ShelfDisplayPulse?
    private var searchResizeTarget: NSRect?
    private var settingsResizeTarget: NSRect?
    var searchHeaderAnimating: Bool { searchResizePulse != nil }
    private(set) var editingApps = false
    var removalKind: ((String) -> ShelfRemovalKind?)?
    var removeApp: ((String) -> Void)?
    func setEditingApps(_ editing: Bool) {
        if !editing {
            for item in content.preparedTiles + (retainedRoot?.content.preparedTiles ?? []) {
                item.cancelLongPress()
            }
        }
        guard editingApps != editing else { return }
        editingApps = editing
        listSelection.update()
        letterIndex.isHidden = editing || !verticalList || letterIndex.available.isEmpty
        if letterIndex.isHidden { letterIndex.endScrubbing(animated:false) }
        for item in content.preparedTiles + (retainedRoot?.content.preparedTiles ?? []) {
            item.cancelLongPress()
            item.updateRemovalControl()
        }
        let label = editing ? L10n.tr("Done editing") : L10n.tr("Taskbar settings")
        settingsButton.configure(.symbol(editing ? "checkmark.circle.fill" : "gearshape"),label:label,help:label)
        updateRootHeaderVisibility()
        laidOutSize = .zero; needsLayout = true
        content.updateBadgeVisibility(editing:editing)
        retainedRoot?.content.updateBadgeVisibility(editing:editing)
        pointerLightCache = nil
        suspendPointerLight()
    }
    func exitEditingOnBlankClick(at windowPoint: NSPoint) -> Bool {
        guard editingApps, let parent = superview, bounds.contains(convert(windowPoint,from:nil)) else { return false }
        var hit = hitTest(parent.convert(windowPoint,from:nil))
        while let view = hit, view !== self {
            if view is ShelfTile || view is NSControl || view is NSTextView ||
                view is ShelfFolderHeading || view is ShelfSearchControl || view is ShelfHeaderAction || view is ShelfModePicker || view is ShelfPageIndicators { return false }
            hit = view.superview
        }
        setEditingApps(false)
        return true
    }
    let modePicker = ShelfModePicker(frame:.zero)
    let densityPicker = ShelfHeaderAction(.symbol("square.grid.3x3"),identifier:"shelf-category-density",label:L10n.tr("Category layout"),help:L10n.tr("Category layout"))
    let categoryManagerButton = ShelfHeaderAction(.symbol("folder.badge.gearshape"),identifier:"shelf-category-manager",label:L10n.tr("Manage apps"),help:L10n.tr("Manage apps"))
    var manageCategories: (() -> Void)?
    func configureCategoryEditing(available: Bool) {
        categoryManagerButton.enabled = available
        updateRootHeaderVisibility()
    }
    private var categorySize: ShelfFolderSize = .nine
    let letterIndex = ShelfLetterIndex(frame:.zero)
    var browseMode: ShelfBrowseMode = .custom
    var browseModeChanged: ((ShelfBrowseMode) -> Void)?
    var categorySizeChanged: ((ShelfFolderSize) -> Void)?
    var verticalScrollChanged: (() -> Void)?
    var verticalList: Bool { browseMode == .list && !searching }
    var listScrollY: CGFloat { scroll.contentView.bounds.minY }
    private var indexTargetLetter: String?
    func beginListScrolling() {
        cancelOuterBounce()
        indexTargetLetter = nil
        cancelLetterJumpMotion()
    }
    func restoreListScroll(_ y:CGFloat) {
        guard verticalList else { return }
        beginListScrolling()
        setListScroll(y)
    }
    private func setListScroll(_ y:CGFloat) {
        pointerLightCache = nil
        suspendPointerLight()
        cancelLetterJumpMotion()
        scroll.contentView.scroll(to:NSPoint(x:0,y:max(0,min(y,content.bounds.height-scroll.contentView.bounds.height))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
    func cancelLetterJumpMotion() {
        content.layer?.removeAnimation(forKey:"shelf-letter-jump")
    }
    private static func sectionKeys(in items: [ShelfTileContent]) -> Set<String> {
        Set(items.compactMap { $0.presentation == .letterHeader ? ShelfLibrary.sectionKey(forHeaderID: $0.id) : nil })
    }
    func scrollToListItem(_ id:String, animated:Bool = false) {
        guard verticalList, let i = items.firstIndex(where:{$0.id == id}), let frame = pageLayout.frame(at:i) else { return }
        cancelOuterBounce()
        let previous = listScrollY
        let displayed = content.layer?.presentation()?.transform.m42 ?? 0
        indexTargetLetter = items[i].presentation == .letterHeader ? ShelfLibrary.sectionKey(forHeaderID: items[i].id) : nil
        let firstApp = items.firstIndex { $0.presentation != .letterHeader }
        let firstRowY = firstApp.flatMap { pageLayout.frame(at: $0)?.minY }
        let atTop = i == 0 || (firstRowY.map { frame.minY <= $0 + 0.5 } ?? false)
        setListScroll(atTop ? 0 : frame.minY)
        // Materialize the target before playback. A small directional glide is
        // independent of section distance, so fast scrubbing never chases a
        // long scroll animation or snapshots hundreds of intermediate rows.
        content.layoutSubtreeIfNeeded()
        listSelection.update(animated: false)
        guard animated, !ShelfInteractionMotion.reduced, abs(listScrollY-previous) > 0.5, let layer = content.layer else { return }
        let glide = CABasicAnimation(keyPath:"transform.translation.y")
        glide.fromValue = max(-18,min(18,displayed+(listScrollY > previous ? 14 : -14)))
        glide.toValue = 0; glide.duration = 0.16
        glide.timingFunction = CAMediaTimingFunction(controlPoints:0.2,0.8,0.2,1)
        ShelfMotionRate.configure(glide)
        layer.add(glide,forKey:"shelf-letter-jump")
    }
    func verticalScrolled() {
        pointerLightCache = nil
        scroll.updateListEdges()
        guard verticalList else { return }
        let maximum = max(0,content.bounds.height-scroll.contentView.bounds.height)
        if let letter = indexTargetLetter, letterIndex.available.contains(letter) {
            // Several short tail sections share the same clamped offset. Keep
            // the user's index target until actual list navigation takes over.
            letterIndex.setCurrent(letter)
        } else if let index = maximum > 1 && listScrollY >= maximum-1 ? pageLayout.geometry.listHeaders.last : pageLayout.geometry.listHeader(at:listScrollY),
                  items.indices.contains(index),
                  let key = ShelfLibrary.sectionKey(forHeaderID: items[index].id) {
            letterIndex.setCurrent(key)
        }
        verticalScrollChanged?()
    }
    func configureBrowse(mode:ShelfBrowseMode,size:ShelfFolderSize) {
        if browseChange != .adopt && browseMode != mode { laidOutSize = .zero; indexTargetLetter = nil }
        else if browseMode != mode { indexTargetLetter = nil }
        browseMode = mode; modePicker.select(mode,animated:browseChange == .none)
        categorySize = size
        updateDensityPickerMenu()
    }
    private var densityMenu: (size:ShelfFolderSize, wide:Bool)?
    private func updateDensityPickerMenu() {
        let available = categoryEighteenAvailable
        let effective = categoryGridMetrics.effectiveSize(for:categorySize)
        // Replacing the menu invalidates its SwiftUI host, including on folder entry.
        guard densityMenu?.size != effective || densityMenu?.wide != available else { return }
        densityMenu = (effective,available)
        let symbol = effective == .eighteen ? "rectangle.grid.3x2" : effective == .nine ? "square.grid.3x3" : "square.grid.2x2"
        var menu = AppMenu()
        menu.command(L10n.tr("Four-grid"),symbol:"square.grid.2x2",checked:effective == .four) { [weak self] in self?.categorySizeChanged?(.four) }
        menu.command(L10n.tr("Nine-grid"),symbol:"square.grid.3x3",checked:effective == .nine) { [weak self] in self?.categorySizeChanged?(.nine) }
        menu.command(L10n.tr("Adaptive wide"),symbol:"rectangle.grid.3x2",enabled:available,checked:effective == .eighteen) { [weak self] in self?.categorySizeChanged?(.eighteen) }
        densityPicker.configure(.symbol(symbol),label:L10n.tr("Category layout"),help:L10n.tr("Category layout"),menu:menu)
    }
    private func manageCategoryGroups() { manageCategories?() }
    let settingsButton = ShelfHeaderAction(.symbol("gearshape"),identifier:"shelf-settings",label:L10n.tr("Taskbar settings"),help:L10n.tr("Taskbar settings"))
    let actionCenterButton = ShelfHeaderAction(.symbol("exclamationmark.circle"),identifier:"shelf-action-center",label:L10n.tr("Action Center"),help:L10n.tr("Action Center"))
    private(set) var alertCount = 0
    var onActionCenter: (() -> Void)?
    func setSetupAlertCount(_ count: Int) {
        let clamped = max(0,count)
        let visibilityChanged = (alertCount == 0) != (clamped == 0)
        alertCount = clamped
        actionCenterButton.setBadgeCount(clamped)
        let title = clamped > 0 ? L10n.fmt("Action Center (%lld)", clamped) : L10n.tr("Action Center")
        actionCenterButton.configure(.symbol("exclamationmark.circle"),label:title,help:title)
        if visibilityChanged { laidOutSize = .zero; needsLayout = true }
        updateRootHeaderVisibility()
    }
    let rootBackdrop = ShelfRootBackdrop()
    let parkedBrowseHost = ShelfDragOverlay()
    private(set) var browseStage = ShelfBrowseStage()
    private let folderPlateHost = ShelfDragOverlay()
    private let folderShadow = CALayer()
    private let folderShadowMask = CAShapeLayer()
    private let unanchoredPlate = CALayer()
    private var expandedPlate: ShelfFolderPlate?
    var folderPlate: CALayer { expandedPlate?.layer ?? unanchoredPlate }
    let folderForegroundClip: NSView = ShelfPassThroughView()
    private var categoryFolder = false
    let heading = ShelfFolderHeading()
    private(set) var scroll = ShelfScrollView()
    private var retainedRoot: (scroll: ShelfScrollView, content: ShelfContentSurface, layout: ShelfPageLayout, items: [ShelfTileContent])?
    private var readyFolder: (scroll:ShelfScrollView,content:ShelfContentSurface)?
    private var retiredDragScrolls: [ShelfScrollView] = []
    private(set) var pageLayout = ShelfPageLayout()
    private(set) lazy var content = ShelfContentSurface(layout:pageLayout)
    let empty = ShelfEmptyMessage(frame:.zero)
    let liftOverlay = ShelfDragOverlay()
    let liftLayer = CALayer()
    let liftRestingShadowLayer = CALayer()
    private(set) var glassLiftView: ShelfGlassLiftView?
    private var liftAnchorPoint = CGPoint(x:0.5,y:0.5)
    private var liftBoundsSize = CGSize.zero
    private(set) var dragLiftID: String?
    private(set) weak var nativeDragTile: ShelfTile?
    private var liftGeneration = 0
    private var liftEnding = false
    private var liftStartFrame = NSRect.zero
    private var committedFolderTarget: String?
    private var reflowOffsets: [String:NSPoint] = [:]
    private var finishingFrames: [String:NSRect]?

    let pageIndicators = ShelfPageIndicators()
    private let folderIndicators = ShelfPageIndicators()
    private(set) var items: [ShelfTileContent] = []
    var draggingProjection = false
    var configuration = ShelfConfiguration() { didSet { if oldValue != configuration { laidOutSize = .zero; needsLayout = true } } }
    var onCancelOuterBounce: (() -> Void)?
    var beforePointerHit: (() -> Void)?
    var beforePageLayoutChange: (() -> Void)?
    var stepPage: ((Int) -> Void)?
    var offset = 0.0
    var targetPage = 0
    var settledPage = 0
    var keyboardFocusVisible = false { didSet { if oldValue != keyboardFocusVisible { content.preparedTiles.forEach { $0.visual.feedback(tile:$0) }; listSelection.update() } } }
    private(set) lazy var listSelection = ShelfListSelection(canvas:self)
    var folderPresented: Bool { scope != nil && !searching }
    private(set) var folderFrame = NSRect.zero
    var selected: String?
    private struct PointerLightCacheKey: Equatable {
        let contentID: ObjectIdentifier
        let layoutRevision: Int
        let originInContent: CGPoint
        let clipSize: CGSize
        let tileCount: Int
        let verticalList: Bool
        let backingScale: CGFloat
        let darkAppearance: Bool
        let badgeSignature: Int
    }
    private struct PointerLightItem {
        let id: String
        let rect: CGRect
        let badgeRect: CGRect?
        let badgePath: CGPath?
        let outline: CGPath
        let radius: CGFloat?
    }
    private struct PointerLightCache {
        let key: PointerLightCacheKey
        let edgeRadius: CGFloat
        let items: [PointerLightItem]
        let ambientItems: [PointerLightItem]
        let edges: PointerLight.BakedEdges?
    }
    private let pointerLightOverlay = PointerLightOverlay()
    var pointerLight: PointerLightView { pointerLightOverlay.view }
    private var pointerLightCache: PointerLightCache?
    private var previewDensityRevision = 0
    private(set) var previewDensityAnimating = false
    private var menuTracking = false
    private var scrollObservers: [NSObjectProtocol] = []
    private var liveListScrolling = false
    private var nativeScrollHoldUntil: TimeInterval = 0
    var nativeListScrollActive: Bool {
        verticalList && (liveListScrolling || ProcessInfo.processInfo.systemUptime < nativeScrollHoldUntil)
    }
    var pointerLightBlocked: (() -> Bool)?
    func clearPointerLight() { pointerLightOverlay.clear(animated: true) }
    func suspendPointerLight() {
        pointerLightCache = nil
        pointerLightOverlay.detach(animated: false)
    }
    func endNativeListScroll() {
        liveListScrolling = false
        nativeScrollHoldUntil = 0
    }
    func noteNativeScrollEvent(_ event: NSEvent) {
        if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
            endNativeListScroll()
            return
        }
        // Resting fingers have not yet claimed vertical scrolling.
        if event.scrollingDeltaY != 0, event.phase.intersection([.mayBegin,.ended,.cancelled]).isEmpty {
            beginListScrolling()
        }
        if !liveListScrolling, !event.phase.contains(.ended), !event.phase.contains(.cancelled) {
            nativeScrollHoldUntil = ProcessInfo.processInfo.systemUptime + 0.15
        }
        suspendPointerLight()
    }
    private func reconcilePointerLight() {
        guard pointerLight.target != nil || pointerLight.edgesVisible else {
            suspendPointerLight()
            return
        }
        if let window, window.isVisible {
            updatePointerLight(at: window.mouseLocationOutsideOfEventStream)
        } else {
            suspendPointerLight()
        }
    }
    func updatePointerLight(at windowPoint: NSPoint) {
        guard PointerLight.enabled(shelfStyle),
              let window,
              !editingApps,
              !bodyInputBlocked,
              !categoryDensityMotionActive,
              !previewDensityAnimating,
              !menuTracking,
              !contentMotionActive,
              dragLiftID == nil,
              !draggingProjection,
              !nativeListScrollActive,
              modalDimmer == nil,
              pointerLightBlocked?() != true else {
            suspendPointerLight()
            return
        }
        var clipInCanvas = convert(scroll.bounds,from:scroll)
        if folderPresented { clipInCanvas = clipInCanvas.intersection(folderFrame) }
        let localInCanvas = convert(windowPoint,from:nil)
        guard !clipInCanvas.isNull, !clipInCanvas.isEmpty, clipInCanvas.contains(localInCanvas) else {
            pointerLightOverlay.clear(animated: true)
            return
        }
        let originInContent = content.convert(clipInCanvas.origin,from:self)
        let screenFrame = window.convertToScreen(convert(clipInCanvas,to:nil))
        pointerLightOverlay.attach(to:window,screenFrame:screenFrame,appearance:effectiveAppearance)
        let tiles = content.preparedTiles
        let backingScale = window.backingScaleFactor
        let darkAppearance = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        var badgeHasher = Hasher()
        for tile in tiles where !tile.isHidden && tile.alphaValue >= 0.99 && !tile.inFolderFlight {
            if let item = tile.content, item.presentation == .grid, let badge = item.notificationBadge, !badge.isEmpty {
                badgeHasher.combine(item.id)
                badgeHasher.combine(badge)
            }
        }
        let key = PointerLightCacheKey(
            contentID:ObjectIdentifier(content),
            layoutRevision:pageLayout.revision,
            originInContent:originInContent,
            clipSize:clipInCanvas.size,
            tileCount:tiles.count,
            verticalList:verticalList,
            backingScale:backingScale,
            darkAppearance:darkAppearance,
            badgeSignature:badgeHasher.finalize()
        )
        let cache: PointerLightCache
        if let existing = pointerLightCache, existing.key == key {
            cache = existing
        } else {
            let edgeRadius: CGFloat
            if verticalList {
                let rowHeight = tiles.first {
                    !$0.isHidden && $0.alphaValue >= 0.99 && !$0.inFolderFlight &&
                    $0.content != nil && $0.content?.presentation != .letterHeader
                }?.frame.height ?? 0
                edgeRadius = 1.5*rowHeight
            } else {
                let geometry = pageLayout.geometry
                edgeRadius = geometry.gridWidth/CGFloat(max(1,geometry.columns))
            }
            let visibleInContent = CGRect(origin:originInContent,size:clipInCanvas.size).insetBy(dx:-edgeRadius,dy:-edgeRadius)
            var outlines: [CGPath] = []
            var badgeOutlines: [CGPath] = []
            var entries: [PointerLightItem] = []
            var ambientEntries: [PointerLightItem] = []
            for tile in tiles {
                guard !tile.isHidden, tile.alphaValue >= 0.99, !tile.inFolderFlight,
                      let item = tile.content,
                      item.presentation != .letterHeader,
                      tile.frame.intersects(visibleInContent) else { continue }
                let localRect: NSRect
                let localOutline: CGPath
                if item.presentation == .list {
                    localRect = tile.listSelectionFrame
                    localOutline = ShelfListSelection.shape.path(in:localRect).cgPath
                } else if item.folder {
                    localRect = tile.visibleArtworkFrame
                    localOutline = tile.folderContour.path(in:localRect)
                } else {
                    localRect = tile.visibleArtworkFrame
                    localOutline = ContinuousCapsule.path(in:localRect)
                }
                let dx = tile.frame.minX-originInContent.x
                let dy = tile.frame.minY-originInContent.y
                var shift = CGAffineTransform(translationX:dx,y:dy)
                let overlayOutline = localOutline.copy(using:&shift)!
                outlines.append(overlayOutline)
                var surfaceOutline = overlayOutline
                var localBadgeFrame = CGRect.null
                var overlayBadgePath: CGPath? = nil
                var badgeRect: CGRect? = nil
                if item.presentation == .grid, let badge = item.notificationBadge, !badge.isEmpty {
                    let localBadge = NotificationBadgeStyle.shelfGridBadgePath(for: badge, tileSize: tile.bounds.size, artworkFrame: tile.visibleArtworkFrame)
                    localBadgeFrame = localBadge.frame
                    let shiftedBadgePath = localBadge.path.copy(using: &shift)!
                    badgeOutlines.append(shiftedBadgePath)
                    overlayBadgePath = shiftedBadgePath
                    badgeRect = localBadgeFrame.offsetBy(dx: dx, dy: dy)
                    surfaceOutline = overlayOutline.union(shiftedBadgePath)
                }
                func lightItem(outline: CGPath, radius: CGFloat?) -> PointerLightItem {
                    PointerLightItem(id:item.id,rect:localRect.offsetBy(dx:dx,dy:dy),badgeRect:badgeRect,
                                     badgePath:overlayBadgePath,outline:outline,radius:radius)
                }
                if item.presentation == .grid, item.folder, item.size != .small {
                    let directCount = item.directPreviewCount
                    let previewSide = min(tile.previewFrame(0).width, tile.previewFrame(0).height)
                    let subIconRadius = previewSide > 0 ? min(85, 0.95 * previewSide) : nil
                    let previewHoles = darkAppearance ? CGMutablePath() : nil
                    for index in 0..<directCount {
                        let localPreview = tile.previewFrame(index)
                        let rawPreviewOutline = ContinuousCapsule.path(in: localPreview).copy(using: &shift)!
                        outlines.append(rawPreviewOutline)
                        if darkAppearance {
                            previewHoles?.addPath(rawPreviewOutline)
                            var previewOutline = rawPreviewOutline
                            if let overlayBadgePath, localPreview.intersects(localBadgeFrame) {
                                previewOutline = rawPreviewOutline.subtracting(overlayBadgePath)
                            }
                            entries.append(PointerLightItem(
                                id: "\(item.id):preview:\(index)",
                                rect: localPreview.offsetBy(dx: dx, dy: dy),
                                badgeRect: nil,
                                badgePath: nil,
                                outline: previewOutline,
                                radius: subIconRadius
                            ))
                        }
                    }
                    if darkAppearance {
                        var backdropOutline = (directCount > 0 ? previewHoles.map { overlayOutline.subtracting($0) } : nil) ?? overlayOutline
                        if let overlayBadgePath {
                            backdropOutline = backdropOutline.union(overlayBadgePath)
                        }
                        ambientEntries.append(lightItem(outline:backdropOutline,radius:max(localRect.width,localRect.height)*0.90))
                    } else {
                        entries.append(lightItem(outline:surfaceOutline,radius:subIconRadius))
                    }
                } else {
                    entries.append(lightItem(outline:surfaceOutline,radius:nil))
                }
            }
            let bakedEdges = PointerLight.bakeInnerRim(
                outlines: outlines,
                overlayOutlines: badgeOutlines,
                scale: backingScale,
                style: darkAppearance ? .darkSoftBevel : .crisp(lineWidth: 1.0, alpha: 0.42)
            )
            cache = PointerLightCache(key:key,edgeRadius:edgeRadius,items:entries,ambientItems:ambientEntries,edges:bakedEdges)
            pointerLightCache = cache
            pointerLight.reconcileSlotOutlines(
                foreground: Dictionary(entries.map { ($0.id, $0.outline) }, uniquingKeysWith: { first, _ in first }),
                ambient: Dictionary(ambientEntries.map { ($0.id, $0.outline) }, uniquingKeysWith: { first, _ in first })
            )
        }
        guard cache.edgeRadius > 0 else { pointerLightOverlay.clear(animated:true); return }
        let pContent = content.convert(windowPoint,from:nil)
        let pOverlay = CGPoint(x:pContent.x-originInContent.x,y:pContent.y-originInContent.y)
        let hoveredSurface: PointerLightItem?
        let hoveredAmbient: PointerLightItem?
        if let fgBadge = cache.items.first(where: { $0.badgePath?.contains(pOverlay) == true }) {
            hoveredSurface = fgBadge
            hoveredAmbient = nil
        } else if let ambBadge = cache.ambientItems.first(where: { $0.badgePath?.contains(pOverlay) == true }) {
            hoveredSurface = nil
            hoveredAmbient = ambBadge
        } else {
            let fgRect = cache.items.first { $0.rect.contains(pOverlay) }
            let ambRect = cache.ambientItems.first { $0.rect.contains(pOverlay) }
            if fgRect != nil || ambRect != nil {
                hoveredSurface = fgRect
                hoveredAmbient = ambRect
            } else if let fgBadgeRect = cache.items.first(where: { $0.badgeRect?.contains(pOverlay) == true }) {
                hoveredSurface = fgBadgeRect
                hoveredAmbient = nil
            } else {
                hoveredSurface = nil
                hoveredAmbient = cache.ambientItems.first { $0.badgeRect?.contains(pOverlay) == true }
            }
        }
        pointerLight.present(
            pointer: pOverlay,
            surface: hoveredSurface.map { PointerLightView.SurfaceTarget(id: $0.id, outline: $0.outline, radius: $0.radius) },
            ambient: hoveredAmbient.map { PointerLightView.SurfaceTarget(id: $0.id, outline: $0.outline, radius: $0.radius) },
            edges: cache.edges.map(PointerLightView.EdgeContent.bitmap),
            edgeRadius: cache.edgeRadius
        )
    }

    private var modalDimmer: NSView?
    func setModalDimmed(_ dimmed: Bool) {
        modalDimmer?.removeFromSuperview(); modalDimmer = nil
        setAccessibilityHidden(dimmed)
        guard dimmed else { return }
        suspendPointerLight()
        let view = AppDialogScrimHost(rootView:AppDialogScrim())
        view.sizingOptions = []; view.frame = bounds; view.autoresizingMask = [.width,.height]
        view.setAccessibilityHidden(true)
        addSubview(view,positioned:.above,relativeTo:nil); modalDimmer = view
    }
    var searching = false
    var scope: String?
    var selectionChanged: ((String?) -> Void)?
    var activate: ((String) -> Void)?
    var activateFocused: (() -> Void)?
    var queryChanged: ((String) -> Void)?
    var navigate: ((Int) -> Void)?
    var escape: (() -> Void)?
    var goBack: (() -> Void)?
    var wheelInput: ((NSEvent) -> Bool)?
    var cancelBrowseGesture: (() -> Void)?
    var armInput: ((String) -> Void)?
    var releaseInput: ((String,Bool) -> Void)?
    var beginDrag: ((String) -> UUID?)?
    var endDrag: (() -> Void)?
    var dragBackAction: (() -> Void)?
    var dragValid: ((String,UUID) -> Bool)?
    var dragSourceIsFolder: ((String) -> Bool)?
    var canReorderCategoryScope: ((String) -> Bool)?
    var commitFolderDrop: ((String,String,[String:ShelfGrid.Position]?) -> Bool)?
    var commitDrop: ((String,String?,Int,String?) -> Bool)?
    var rootInsertionPlan: ((String,ShelfGrid.Position) -> [String:ShelfGrid.Position]?)?
    var commitRootInsertion: ((String,ShelfGrid.Position) -> Bool)?
    var commitSpatialDrop: ((String,[String:ShelfGrid.Position],Int,Int) -> Bool)?
    var rootPositions: [String:ShelfGrid.Position] = [:]
    var dragGrabOffset: NSPoint?
    private(set) var spatialPlan: [ShelfGrid.Position]?
    private var dragEdge = ShelfDragEdge()
    let contextMenuPresenter = AppContextMenuPresenter()
    var contextMenuForItem: ((String) -> AppMenu)?
    var renameFolder: (() -> Void)?
    var renameCommit: ((String) -> Void)?
    var renameEvent: ((String) -> Void)?
    var geometryChanged: (() -> Void)?
    var openSettings: (() -> Void)?
    private var folderHover = ShelfFolderHover()
    private var insertionKey: String?
    private var insertionDeadline = 0.0
    private var insertionRegion = NSRect.zero
    private var acceptedInsertion: ShelfDropProposal?
    private var acceptedInsertionPlan: [ShelfGrid.Position]?
    private var calculatingInsertion = false
    private var pendingInsertionOffsets: [String:NSPoint] = [:]
    private var folderPreviewPlan: [String:ShelfGrid.Position]?

    private func dragVisualCenter(source: String, pointer: NSPoint) -> NSPoint {
        guard let grab = dragGrabOffset else { return pointer }
        if dragLiftID == source {
            return NSPoint(x:pointer.x+(0.5-liftAnchorPoint.x)*liftBoundsSize.width,
                           y:pointer.y+(0.5-liftAnchorPoint.y)*liftBoundsSize.height)
        }
        guard let i = items.firstIndex(where:{$0.id == source}),
              let frame = pageLayout.frame(at:i) else { return pointer }
        let geometry = ShelfTileGeometry(content:items[i],bounds:frame)
        return NSPoint(x:pointer.x+geometry.artworkFrame.midX-grab.x,y:pointer.y+geometry.artworkFrame.midY-grab.y)
    }
    private func visibleDropFrame(_ index: Int) -> NSRect? {
        guard let frame = pageLayout.frame(at:index) else { return nil }
        let offset = reflowOffsets[items[index].id] ?? .zero
        return frame.offsetBy(dx:offset.x,dy:offset.y)
    }
    private(set) var dropFolderTarget: String?
    private var dropProposal: ShelfDropProposal?
    private var nativeSources: [UUID:ShelfNativeDragSource] = [:]
    func dragOpacity(for id: String) -> CGFloat { id == dragLiftID ? 0 : 1 }
    func nativeDragSource(id: String, nonce: UUID) -> ShelfNativeDragSource {
        let source = ShelfNativeDragSource { [weak self] in
            guard let self else { return }
            self.nativeSources[nonce] = nil
            self.dragEnteredFolder = false
            guard self.dragValid?(id,nonce) == true else { self.finishLiftImmediately(); return }
            self.finishingFrames = self.displayedFrames()
            self.endDrag?(); self.clearDrop(); self.dragGrabOffset = nil
            self.finishLift()
        }
        source.moved = { [weak self] screen in
            guard let self, let window = self.window else { return }
            self.moveLift(to:self.convert(window.convertPoint(fromScreen:screen),from:nil))
        }
        nativeSources[nonce] = source; return source
    }
    private var dropTimer: Timer?
    private var latestDrag: NSDraggingInfo?
    private var laidOutSize = NSSize.zero
    // Layout invalidation clears laidOutSize without resizing the rendered scene.
    private var renderedCanvasSize = NSSize.zero
    private var laidOutScope: String?
    private var laidOutSearching = false
    private var laidOutCount = -1
    override var isFlipped: Bool { true }
    private var categoryAnchorsGrid: (columns:Int,rows:Int)?
    private static let gridShadowVerticalBleed: CGFloat = 36
    static func rootContentFrame(for size: NSSize) -> NSRect {
        // One header row ends at 64pt; keep a 20pt gap and the footer at 48pt.
        NSRect(x:0,y:84,width:max(136,size.width),height:max(96,size.height-132))
    }
    static func rootGridVerticalBleed(for size: NSSize) -> CGFloat {
        let frame = rootContentFrame(for: size)
        return min(Self.gridShadowVerticalBleed,frame.minY,max(0,size.height-frame.maxY))
    }
    static func rootScrollFrame(for size: NSSize) -> NSRect {
        rootContentFrame(for: size).insetBy(dx:0,dy:-rootGridVerticalBleed(for: size))
    }
    static func listContentFrame(for size: NSSize) -> NSRect {
        // Keep the header fixed, but let rows reach the panel's inner edge.
        NSRect(x:0,y:72,width:max(136,size.width),height:max(96,size.height-80))
    }
    static let folderCellPitch: CGFloat = 118
    static func categoryGridMetrics(for size: NSSize) -> ShelfCategoryGridMetrics {
        let height = max(96,size.height-172)
        let rows = max(1,min(4,Int(height/170)))
        let side = min(180,max(144,height/CGFloat(rows)-32))
        let squareColumns = max(1,Int(max(1,size.width-48)/(side+24)))
        return ShelfCategoryGridMetrics(squareColumns:squareColumns,squareRows:rows)
    }
    static func rootGridDimensions(for size: NSSize, configuration: ShelfConfiguration) -> (columns:Int,rows:Int) {
        configuration.gridDimensions(for: size)
    }
    static func folderLimits(for size: NSSize) -> (columns:Int,rows:Int,wideColumns:Int) {
        let width = size.width-80-32
        let height = size.height-ShelfFolderHeading.reservedHeight-96
        let available = max(1,Int(width/72))
        return (min(8,available),min(4,max(1,Int(height/folderCellPitch))),min(9,available))
    }
    private static func fitFootprints(on geometry: ShelfContentLayout) {
        guard !geometry.verticalList else { return }
        let columns = geometry.columns, rows = geometry.rows
        guard geometry.footprints.contains(where: { !$0.fits(columns:columns,rows:rows) }) else { return }
        let fallback = ShelfFolderSize.nine.footprint.fits(columns:columns,rows:rows) ? ShelfFolderSize.nine.footprint : .unit
        geometry.footprints = geometry.footprints.map { $0.fits(columns:columns,rows:rows) ? $0 : fallback }
        geometry.anchors = []
    }
    static func makeContentGeometry(for size: NSSize, mode: ShelfBrowseMode, gridDimensions: (columns:Int,rows:Int), projection: ShelfContentProjection) -> ShelfContentLayout {
        let geometry = ShelfContentLayout()
        let scrollFrame = mode == .list ? listContentFrame(for: size) : rootScrollFrame(for: size)
        geometry.verticalList = mode == .list
        geometry.listHeaders = mode == .list ? projection.items.indices.filter { projection.items[$0].presentation == .letterHeader } : []
        geometry.horizontalInset = 24
        geometry.verticalInset = mode == .list ? 0 : rootGridVerticalBleed(for: size)
        geometry.width = scrollFrame.width
        geometry.height = scrollFrame.height
        geometry.columns = max(1,gridDimensions.columns)
        geometry.rows = max(1,gridDimensions.rows)
        geometry.anchors = projection.items.map { projection.positions[$0.id] }
        geometry.footprints = projection.items.map { $0.size.footprint }
        geometry.count = projection.items.count
        fitFootprints(on: geometry)
        return geometry
    }
    private var rootContentFrame: NSRect { Self.rootContentFrame(for: bounds.size) }
    private var rootGridVerticalBleed: CGFloat { Self.rootGridVerticalBleed(for: bounds.size) }
    private var rootScrollFrame: NSRect { Self.rootScrollFrame(for: bounds.size) }
    private var activeContentFrame: NSRect {
        folderPresented ? scroll.frame : (verticalList ? listContentFrame : rootContentFrame)
    }
    private var listContentFrame: NSRect { Self.listContentFrame(for: bounds.size) }
    var categoryGridMetrics: ShelfCategoryGridMetrics { Self.categoryGridMetrics(for: bounds.size) }
    var categoryGridDimensions: (columns:Int,rows:Int) {
        let metrics = categoryGridMetrics
        return (metrics.gridColumns,metrics.gridRows)
    }
    var categoryEighteenAvailable: Bool { categoryGridMetrics.supportsEighteen }
    private var headerContentInset: CGFloat {
        // One stable header for every projection, using the category card edges.
        let grid = categoryGridDimensions
        let size = NSSize(width:max(1,bounds.width-48)/CGFloat(grid.columns)*2,
                          height:rootContentFrame.height/CGFloat(grid.rows)*2)
        return 24+ShelfTile.gridArtworkFrame(size,category:true).minX
    }
    private var folderCellHeight: CGFloat { Self.folderCellPitch }
    var folderLimits: (columns:Int,rows:Int,wideColumns:Int) { Self.folderLimits(for: bounds.size) }
    var rootGridColumns: Int { Self.rootGridDimensions(for: bounds.size, configuration: configuration).columns }
    var rootGridRows: Int { Self.rootGridDimensions(for: bounds.size, configuration: configuration).rows }
    var capacity: Int { pageLayout.geometry.capacity }
    var pages: Int { pageLayout.geometry.pageCount }
    override init(frame: NSRect) {
        super.init(frame: frame); wantsLayer = true
        modePicker.changed = { [weak self] in self?.browseModeChanged?($0) }
        updateDensityPickerMenu()
        categoryManagerButton.action = { [weak self] in self?.manageCategoryGroups() }
        letterIndex.jump = { [weak self] letter in
            guard let self, !self.bodyInputBlocked else { return }
            self.scrollToListItem("section:"+letter,animated:true)
        }
        material.backdropSamplingOutset = ShelfReveal.shadowInset
        search.changed = { [weak self] in self?.queryChanged?($0) }
        search.didFocus = { [weak self] in self?.keyboardFocusVisible = false }
        search.submit = { [weak self] in
            guard let self, !self.bodyInputBlocked else { return }
            self.activateFocused?()
        }
        search.escape = { [weak self] in self?.escape?() }
        search.moveDown = { [weak self] in
            guard let self, !self.bodyInputBlocked else { return }
            self.keyboardFocusVisible = true; self.window?.makeFirstResponder(self.content)
            if self.verticalList {
                let visible = self.scroll.documentVisibleRect
                let isVisible: (Int) -> Bool = { index in
                    guard self.items.indices.contains(index),
                          self.items[index].presentation != .letterHeader,
                          let frame = self.pageLayout.frame(at: index) else { return false }
                    return frame.maxY > visible.minY + 1 && frame.minY < visible.maxY - 1
                }
                let currentIndex = self.selected.flatMap { id in self.items.firstIndex { $0.id == id } }
                if currentIndex.map(isVisible) != true {
                    let index = self.pageLayout.geometry.listIndices(in: visible).first(where: isVisible)
                        ?? self.items.firstIndex { $0.presentation != .letterHeader }
                    if let index, self.items.indices.contains(index) { self.select(self.items[index].id) }
                }
            } else if self.selected == nil {
                let index = self.pageLayout.geometry.indices(on: self.targetPage).first
                if let index, self.items.indices.contains(index) { self.select(self.items[index].id) }
            }
        }
        search.stepPage = { [weak self] step in
            guard let self, !self.folderPresented, !self.heading.editing, !self.keyboardFocusVisible,
                  !self.composing, !self.searching,
                  self.search.text.isEmpty, self.search.activeEditor?.string.isEmpty != false else { return }
            self.cancelCategoryDensityMotion()
            if self.closingFolder { self.finishFolderTailForInput() }
            if self.folderBlocksInput { return }
            self.stepPage?(step)
        }
        settingsButton.action = { [weak self] in self?.showSettings() }
        actionCenterButton.action = { [weak self] in self?.onActionCenter?() }
        actionCenterButton.isHidden = true
        heading.renameRequested = { [weak self] in self?.renameFolder?() }
        heading.changed = { [weak self] in self?.layoutHeading() }
        heading.submit = { [weak self] in self?.finishRename() }
        heading.cancel = { [weak self] in self?.cancelRename() }
        heading.event = { [weak self] in self?.renameEvent?($0) }
        rootBackdrop.wantsLayer = true; rootBackdrop.alphaValue = 1
        rootBackdrop.layer?.cornerRadius = 18; rootBackdrop.layer?.cornerCurve = .continuous
        rootBackdrop.layer?.masksToBounds = true
        rootBackdrop.setAccessibilityElement(false)
        registerForDraggedTypes([Self.dragType])
        content.canvas = self
        scroll.wantsLayer = true; scroll.canvas = self; scroll.documentView = content; scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false; scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .none; scroll.verticalScrollElasticity = .none
        scroll.contentView.postsBoundsChangedNotifications = false
        let center = NotificationCenter.default
        scrollObservers.append(center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: nil, queue: nil) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, note.object as AnyObject === self.scroll else { return }
                self.liveListScrolling = true
                self.suspendPointerLight()
            }
        })
        scrollObservers.append(center.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: nil, queue: nil) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, note.object as AnyObject === self.scroll else { return }
                self.liveListScrolling = false
            }
        })
        for (name, active) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            scrollObservers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.menuTracking = active
                    if active {
                        self.suspendPointerLight()
                    } else if let window = self.window, window.isVisible {
                        self.updatePointerLight(at: window.mouseLocationOutsideOfEventStream)
                    }
                }
            })
        }
        folderForegroundClip.wantsLayer = true
        folderPlateHost.wantsLayer = true
        folderPlateHost.isHidden = true
        folderShadow.shadowOpacity = 0.15
        folderShadow.shadowRadius = 22
        folderShadow.shadowOffset = CGSize(width:0,height:6)
        folderShadowMask.fillRule = .evenOdd
        folderShadow.mask = folderShadowMask
        folderPlateHost.layer!.addSublayer(folderShadow)
        unanchoredPlate.cornerCurve = .continuous
        unanchoredPlate.cornerRadius = ShelfFolderMaterial.expandedRadius
        unanchoredPlate.borderWidth = ShelfFolderPlateStyle.lineWidth
        folderPlateHost.layer!.addSublayer(unanchoredPlate)
        [material,rootBackdrop,folderPlateHost,folderForegroundClip,modePicker,search,settingsButton,actionCenterButton,densityPicker,categoryManagerButton,empty,letterIndex,pageIndicators,folderIndicators].forEach { addSubview($0) }
        pageIndicators.state.navigate = { [weak self] page in
            guard let self, !self.bodyInputBlocked else { return }
            self.keyboardFocusVisible = false; self.navigate?(page)
        }
        folderIndicators.state.navigate = pageIndicators.state.navigate
        folderIndicators.isHidden = true
        folderForegroundClip.addSubview(heading)
        parkedBrowseHost.wantsLayer = true
        parkedBrowseHost.alphaValue = 0
        parkedBrowseHost.layer?.opacity = 0
        parkedBrowseHost.setAccessibilityElement(false)
        parkedBrowseHost.setAccessibilityHidden(true)
        browseStage.wantsLayer = true
        browseStage.clipsToBounds = false
        browseStage.setAccessibilityElement(false)
        browseStage.addSubview(scroll)
        rootBackdrop.addSubview(parkedBrowseHost)
        rootBackdrop.addSubview(browseStage)
        // Keep reusable artwork and native folder hosts in the same appearance
        // hierarchy, hidden and outside accessibility, between settled switches.
        liftOverlay.wantsLayer = true; liftOverlay.layer?.zPosition = 100
        liftOverlay.setAccessibilityElement(false); liftOverlay.setAccessibilityHidden(true)
        addSubview(liftOverlay)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit {
        MainActor.assumeIsolated {
            for token in scrollObservers { NotificationCenter.default.removeObserver(token) }
        }
    }
    private func updateRootPackingDimensions() {
        let dimensions: (columns:Int,rows:Int)
        if browseMode == .categories && !searching { dimensions = categoryGridDimensions }
        else { dimensions = (rootGridColumns,rootGridRows) }
        pageLayout.geometry.columns = dimensions.columns; pageLayout.geometry.rows = dimensions.rows
    }
    var folderForegroundViews: [NSView] { [heading,scroll,folderIndicators,empty] }
    private var rootHeaderViews: [NSView] { [search,settingsButton,actionCenterButton,modePicker,densityPicker,categoryManagerButton] }
    private func updateRootHeaderVisibility(forFolderClose: Bool = false) {
        let hidden = folderPresented && !forFolderClose
        search.isHidden = hidden
        settingsButton.isHidden = hidden
        let searchTransition = searching || searchHeaderAnimating
        actionCenterButton.isHidden = hidden || searchTransition || editingApps || alertCount == 0
        modePicker.isHidden = searchTransition || hidden
        let transitionActive = browseTransition.active && !hidden && !searchTransition
        let showDensity = browseMode == .categories || (transitionActive && browseTransition.participatesInTransition(densityPicker))
        let showManager = browseMode == .categories || (transitionActive && browseTransition.participatesInTransition(categoryManagerButton))
        let showIndex = (verticalList && items.contains(where: { $0.presentation == .letterHeader })) ||
            (transitionActive && browseTransition.participatesInTransition(letterIndex))
        densityPicker.isHidden = !showDensity || searchTransition || hidden
        categoryManagerButton.isHidden = !showManager || searchTransition || hidden
        letterIndex.isHidden = !showIndex || editingApps || hidden
        if letterIndex.isHidden { letterIndex.endScrubbing(animated:false) }
    }
    override func layout() {
        super.layout()
        layoutCanvas()
    }
    private func layoutCanvas(openingFolder:Bool = false) {
        rootBackdrop.frame = bounds; parkedBrowseHost.frame = rootBackdrop.bounds; browseStage.frame = rootBackdrop.bounds; liftOverlay.frame = bounds; folderForegroundClip.frame = bounds
        guard bounds.size != laidOutSize || scope != laidOutScope || searching != laidOutSearching || items.count != laidOutCount else { return }
        pointerLightCache = nil
        if contentMotionActive { finishClosingFolder(); cancelContentMotion() }
        if renderedCanvasSize != .zero && bounds.size != renderedCanvasSize {
            cancelCategoryDensityMotion()
            cancelBrowseTransition()
        }
        beforePageLayoutChange?()
        if bounds.size != .zero { renderedCanvasSize = bounds.size }
        laidOutSize = bounds.size; laidOutScope = scope; laidOutSearching = searching; laidOutCount = items.count
        material.frame = bounds; material.setShape(radius: 18)
        let actionCenterVisible = alertCount > 0 && !editingApps
        let header = ShelfHeaderGeometry(width:bounds.width,contentInset:headerContentInset,glass:usesLiquidGlass,searching:searching,actionCenterVisible:actionCenterVisible)
        modePicker.frame = header.modes
        densityPicker.frame = header.density
        updateDensityPickerMenu()
        categoryManagerButton.frame = header.categories
        actionCenterButton.frame = header.actionCenter
        resizeSearchHeader(to:header.search,settingsFrame:header.settings,animated:!folderPresented && !ShelfInteractionMotion.reduced)
        updateRootHeaderVisibility(forFolderClose:closingFolder || openingFolder)
        let listWidth = ShelfContentLayout.listBodyWidth(bounds.width)
        let listFrame = listContentFrame
        let indexHeight = min(listFrame.height,CGFloat(letterIndex.letters.count)*19)
        letterIndex.frame = NSRect(x:(bounds.width+listWidth)/2+10,y:listFrame.minY+(listFrame.height-indexHeight)/2,width:26,height:indexHeight)
        let limits = folderLimits
        let incomingDragSlot = folderPresented && draggingProjection &&
            dragLiftID.map({ id in !items.contains(where: { $0.id == id }) }) == true ? 1 : 0
        let folderItemCount = items.count + incomingDragSlot
        let maxFolderWidth = max(120,bounds.width-80)
        let maxGridWidth = max(72,maxFolderWidth-32)
        layoutRetainedRoot()
        let folderColumns = folderMorph?.sourceTile.content?.folderColumns(count:folderItemCount,limits:limits)
            ?? min(limits.columns,max(3,folderItemCount))
        let folderWidth = min(maxGridWidth,CGFloat(folderColumns)*Self.folderCellPitch)+32
        let naturalRows = max(1,(folderItemCount+folderColumns-1)/folderColumns)
        let headingSpace = ShelfFolderHeading.reservedHeight
        let folderRows = min(naturalRows,limits.rows)
        let gridHeight = CGFloat(folderRows)*folderCellHeight
        let folderHeight = gridHeight+16+(naturalRows > folderRows ? 40 : 16)
        folderFrame = NSRect(x:(bounds.width-folderWidth)/2,y:(bounds.height+headingSpace-folderHeight)/2,width:folderWidth,height:folderHeight)
        folderPlateHost.frame = bounds
        updateFolderPlate()
        let oldGrid = (columns:pageLayout.geometry.columns,rows:pageLayout.geometry.rows)
        let gridVerticalBleed = (!folderPresented && !verticalList) ? rootGridVerticalBleed : 0
        scroll.frame = folderPresented
            ? backingAlignedRect(NSRect(x:folderFrame.minX,y:folderFrame.minY+16,width:folderFrame.width,height:gridHeight),options:.alignAllEdgesNearest)
            : (verticalList ? listContentFrame : rootScrollFrame)
        // Keep resting grid margins inside each page, not in the clipping viewport.
        pageLayout.geometry.verticalList = verticalList
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = verticalList ? .automatic : .none
        pageLayout.geometry.horizontalInset = folderPresented ? 16 : 24
        pageLayout.geometry.verticalInset = gridVerticalBleed
        pageLayout.geometry.width = scroll.bounds.width; pageLayout.geometry.height = scroll.bounds.height
        if folderPresented {
            pageLayout.geometry.columns = folderColumns
            pageLayout.geometry.rows = folderRows
        } else {
            if browseMode == .categories && !searching {
                let dimensions = categoryGridDimensions
                if categoryAnchorsGrid?.columns != dimensions.columns || categoryAnchorsGrid?.rows != dimensions.rows {
                    pageLayout.geometry.anchors = []; rootPositions = [:]
                }
            }
            updateRootPackingDimensions()
        }
        Self.fitFootprints(on: pageLayout.geometry)
        pageLayout.invalidate(); content.frame.size = pageLayout.geometry.contentSize
        if folderPresented { layoutHeading() }
        empty.frame = NSRect(x: 24,y: activeContentFrame.minY+24,width: bounds.width-48,height: 40)
        layoutIndicators(); reapplyOffset(); scroll.updateListEdges(); listSelection.update(animated:false)
        if oldGrid.columns != pageLayout.geometry.columns || oldGrid.rows != pageLayout.geometry.rows { geometryChanged?() }
    }
    var materialAppearanceChanged: (() -> Void)?
    var appearanceChanged: (() -> Void)?
    private func applySearchHeader(_ frame:NSRect, settingsFrame:NSRect) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        search.frame = frame
        settingsButton.frame = settingsFrame
        actionCenterButton.frame = CGRect(x:settingsFrame.maxX+8,y:settingsFrame.minY,width:settingsFrame.width,height:settingsFrame.height)
        CATransaction.commit()
    }
    private func resizeSearchHeader(to target:NSRect, settingsFrame:NSRect, animated:Bool) {
        if searchResizeTarget == target, settingsResizeTarget == settingsFrame, searchResizePulse != nil { return }
        searchResizePulse?.invalidate(); searchResizePulse = nil
        searchResizeTarget = target; settingsResizeTarget = settingsFrame
        let start = search.frame, buttonStart = settingsButton.frame
        guard animated, start.width > 0, start.width != target.width, let window, window.isVisible else {
            applySearchHeader(target,settingsFrame:settingsFrame); return
        }
        // AppKit's text/field-editor geometry and the live material must move
        // together. Animating only the outer layer exposes final-width content.
        let began = CACurrentMediaTime()
        searchResizePulse = ShelfDisplayPulse(window:window,owner:self) { [weak self] link in
            guard let self else { return }
            let progress = min(1,max(0,(max(CACurrentMediaTime(),link.targetTimestamp)-began)/0.18))
            let t = CGFloat(ShelfReveal.ease(progress))
            func frame(_ a:NSRect,_ b:NSRect) -> NSRect {
                NSRect(x:a.minX+(b.minX-a.minX)*t,y:a.minY+(b.minY-a.minY)*t,width:a.width+(b.width-a.width)*t,height:a.height+(b.height-a.height)*t)
            }
            self.applySearchHeader(frame(start,target),settingsFrame:frame(buttonStart,settingsFrame))
            if progress == 1 {
                self.searchResizePulse?.invalidate(); self.searchResizePulse = nil
                self.updateRootHeaderVisibility(forFolderClose:self.closingFolder)
            }
        }
    }
    func finishSearchHeaderResize() {
        guard searchResizePulse != nil else { return }
        searchResizePulse?.invalidate(); searchResizePulse = nil
        if let frame = searchResizeTarget, let button = settingsResizeTarget { applySearchHeader(frame,settingsFrame:button) }
        updateRootHeaderVisibility(forFolderClose:closingFolder)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            pointerLightOverlay.detach(animated: false)
            pointerLightCache = nil
            if contentMotionActive { finishClosingFolder(); cancelContentMotion() }
            cancelCategoryDensityMotion()
            cancelBrowseTransition()
            finishSearchHeaderResize()
        }
    }
    private var shelfStyle = TaskbarStyle()
    var usesLiquidGlass: Bool { shelfStyle.usesLiquidGlass }
    var rendersLiquidGlass: Bool { usesLiquidGlass && !motionMaterialFallback }
    var motionMaterialFallback = false { didSet { refreshAppearanceColors() } }
    private(set) var calibratedGlassControls = false
    func setGenieMotionActive(_ active: Bool) {
        if active {
            finishClosingFolder()
            cancelContentMotion()
            suspendPointerLight()
        }
        search.setMotionSuppressed(active)
        modePicker.setMotionSuppressed(active)
        for button in [settingsButton,actionCenterButton,densityPicker,categoryManagerButton] {
            button.setMotionSuppressed(active)
        }
    }
    func style(_ style: TaskbarStyle, appearance mode: ShelfAppearance = .dark, calibratedControls: Bool? = nil) {
        if shelfStyle != style { cancelBrowseTransition() }
        let geometryChanged = shelfStyle.usesLiquidGlass != style.usesLiquidGlass
        if geometryChanged { finishClosingFolder(); cancelContentMotion() }
        shelfStyle = style
        if let calibratedControls { self.calibratedGlassControls = calibratedControls }
        switch mode {
        case .dark: appearance = NSAppearance(named: .darkAqua)
        case .light: appearance = NSAppearance(named: .aqua)
        case .system: appearance = nil
        }
        // Inherit from this canvas, including changes to system appearance while open.
        material.appearance = nil
        refreshAppearanceColors()
        if geometryChanged { laidOutSize = .zero; needsLayout = true; layoutSubtreeIfNeeded() }
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearanceColors()
    }
    private func refreshAppearanceColors() {
        if contentMotionActive {
            finishClosingFolder(); cancelContentMotion()
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            var resolved = shelfStyle
            resolved.dark = effectiveAppearance.bestMatch(from: [.darkAqua,.aqua]) == .darkAqua
            let plate = ShelfFolderPlateStyle(dark:resolved.dark)
            unanchoredPlate.backgroundColor = plate.fill.cgColor
            unanchoredPlate.borderColor = plate.stroke.cgColor
            if motionMaterialFallback { resolved.renderingMode = .normal }
            // Snapshot only foreground counterparts; never recreate the live backing.
            if !motionMaterialFallback {
                material.renderingMode = resolved.renderingMode
                material.tintColor = resolved.tintColor
            }
            let headerStyle: ShelfControlStyle = if motionMaterialFallback { .glassSnapshot }
                else if !resolved.usesLiquidGlass { .normal }
                else { calibratedGlassControls ? .calibratedGlass : .glass }
            modePicker.controlStyle = headerStyle
            letterIndex.renderingMode = resolved.renderingMode
            letterIndex.calibratedGlass = calibratedGlassControls
            for button in [settingsButton,actionCenterButton,densityPicker,categoryManagerButton] {
                button.controlStyle = headerStyle
            }
            search.controlStyle = headerStyle
            material.isHidden = false
            // Live Glass can paint a zero-alpha backing pixel that WindowServer
            // passes through. Keep input coverage on the rounded body already
            // carried by the foreground CA mesh; leave shadow padding unfilled.
            let inputCoverage = usesLiquidGlass ? NSColor.white.withAlphaComponent(1.0/255) : NSColor.clear
            layer?.backgroundColor = inputCoverage.cgColor
        }
        listSelection.update(animated:false)
        pointerLightCache = nil
        if !PointerLight.enabled(shelfStyle) {
            suspendPointerLight()
        } else {
            reconcilePointerLight()
        }
        layer?.cornerRadius = 18; layer?.cornerCurve = .continuous; layer?.borderWidth = 0
        needsDisplay = true
        func refreshTiles(_ view: NSView) {
            if let tile = view as? ShelfTile { tile.rebuildVisual() }
            else { view.subviews.forEach(refreshTiles) }
        }
        refreshTiles(self)
        if folderPresented { updateFolderPlate() }
        content.refreshMotionContainerState()
        retainedRoot?.content.refreshMotionContainerState()
        appearanceChanged?()
        materialAppearanceChanged?()
    }
    private func compareTiles(_ values: [ShelfTileContent], allowDensity: Bool)
        -> (layout: Bool, densityOnly: Bool, size: Bool, light: Bool) {
        // Replacing tiles already refreshes pointer light and excludes a density-only transition.
        let replacement = (layout:true, densityOnly:false, size:false, light:false)
        guard values.count == items.count else { return replacement }
        var density = allowDensity, size = false, light = false
        for (old,new) in zip(items,values) {
            guard old.id == new.id, old.presentation == new.presentation else { return replacement }
            density = density && old.category && new.category && old.size.footprint == new.size.footprint
            size = size || old.size != new.size
            light = light || old.directPreviewCount != new.directPreviewCount || old.previewRowWidth != new.previewRowWidth
                || (old.presentation == .grid && old.notificationBadge != new.notificationBadge)
        }
        return (size && !density, density, size, light)
    }

    private func updateRootBackdrop(openingFolder:Bool = false) {
        let visible = retainedRoot == nil
        rootBackdrop.interactive = visible
        rootBackdrop.setAccessibilityHidden(!visible)
        // Keep the retained grid mounted at zero opacity. Unhiding the
        // whole subtree on close would compete with the first flight frame.
        if !openingFolder { rootBackdrop.alphaValue = visible ? 1 : 0 }
    }

    func project(_ values: [ShelfTileContent], scope: String?, title: String, searching: Bool, selection: String?, animateCategoryDensity: Bool = false) {
        pointerLightCache = nil
        if scope == nil, readyFolder == nil, values.contains(where: \.folder) {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.folderPresented, self.readyFolder == nil else { return }
                let page = self.makeFolderPage()
                page.scroll.setAccessibilityHidden(true)
                self.readyFolder = page
            }
        }
        if browseChange == .adopt, scope == nil, !searching, self.scope == nil, !self.searching {
            clearDrop()
            cancelContentMotion()
            let selectionChanged = selected != selection
            selected = selection
            updateRootBackdrop()
            heading.isHidden = true
            if heading.editing { cancelRename() }
            content.refreshTileState()
            listSelection.update(animated:selectionChanged)
            empty.isHidden = !items.isEmpty
            empty.text = L10n.tr("No applications in this view")
            letterIndex.configure(available:Self.sectionKeys(in:items))
            renderedCanvasSize = bounds.size
            laidOutSize = bounds.size; laidOutScope = nil; laidOutSearching = false; laidOutCount = items.count
            updateRootHeaderVisibility(forFolderClose:closingFolder)
            layoutIndicators()
            verticalScrolled()
            return
        }
        let retained = scope != nil && self.scope == nil && !self.searching
        let restored = scope == nil && self.scope != nil && retainedRoot != nil
        let scopeChanged = scope != self.scope
        if let scope, let item = (retainedRoot?.items ?? items).first(where: { $0.id == scope }) {
            categoryFolder = item.category
        }
        let opening = retained && folderMorph != nil && !ShelfInteractionMotion.reduced
        let actionsDisabled = CATransaction.disableActions()
        if opening { CATransaction.setDisableActions(true) }
        defer { if opening { CATransaction.setDisableActions(actionsDisabled) } }
        if retained { retainRootPage() }
        if scope == nil, self.scope != nil { restoreRootPage() }
        if scopeChanged && !retained && !restored { dragEnteredFolder = false }
        let sceneChanged = browseChange == .replace || self.searching != searching || pageLayout.geometry.verticalList != verticalList ||
            (scopeChanged && !retained && !restored)
        clearDrop()
        let anchors = scope == nil && !searching ? values.map { rootPositions[$0.id] } : []
        if browseMode == .categories && scope == nil && !searching { categoryAnchorsGrid = categoryGridDimensions }
        let changes = compareTiles(values, allowDensity:animateCategoryDensity && browseMode == .categories &&
            scope == nil && self.scope == nil && !searching && !self.searching)
        let changed = browseChange == .replace || pageLayout.geometry.verticalList != verticalList ||
            anchors != pageLayout.geometry.anchors || changes.layout
        let densityPreviewSizesChanged = changes.densityOnly && changes.size
        let beforePreviewDensity = (densityPreviewSizesChanged && !draggingProjection)
            ? captureCategoryPreviewDensitySnapshot() : nil
        // Avoid committing a half-attached page or resetting an already
        // finished close. Interrupted transitions still need their cleanup.
        let folderHandoff = opening || (restored && !draggingProjection && browseChange == .none)
        if !folderHandoff || contentMotionActive || browseTransition.active || categoryDensityMotionActive || outerBounceActive {
            cancelContentMotion()
        }
        if densityPreviewSizesChanged && !draggingProjection {
            previewDensityRevision += 1
            previewDensityAnimating = true
            suspendPointerLight()
        } else if sceneChanged || retained || restored {
            previewDensityRevision += 1
            previewDensityAnimating = false
        }
        let reuseRoot = restored && !sceneChanged && !draggingProjection && !changed && items == values &&
            laidOutSize == bounds.size && !bounds.isEmpty && scroll.frame == rootScrollFrame && !verticalList
        if changed || heading.title != title { laidOutSize = .zero }
        items = values; self.scope = scope; self.searching = searching; selected = selection
        updateRootBackdrop(openingFolder:opening)
        heading.isHidden = !folderPresented
        folderPlateHost.isHidden = !folderPresented
        heading.configure(title:title,editable:browseMode == .custom)
        if !folderPresented && heading.editing { cancelRename() }
        if !reuseRoot {
            pageLayout.geometry.verticalList = verticalList
            pageLayout.geometry.listHeaders = items.indices.filter { items[$0].presentation == .letterHeader }
            if !folderPresented { updateRootPackingDimensions() }
            pageLayout.geometry.anchors = anchors; pageLayout.geometry.footprints = items.map { $0.size.footprint }; pageLayout.geometry.count = items.count
            Self.fitFootprints(on: pageLayout.geometry)
            pageLayout.invalidate(); content.frame.size = pageLayout.geometry.contentSize
        }
        if !retained {
            if sceneChanged && !draggingProjection { replaceProjectionView() }
            else {
                if !reuseRoot { content.present(items) }
                listSelection.update()
            }
        }
        empty.isHidden = !items.isEmpty
        empty.text = searching ? L10n.tr("No matching applications") : L10n.tr("No applications in this view")
        letterIndex.configure(available:Self.sectionKeys(in:items))
        // The flight needs final page geometry, not a synchronous SwiftUI layout
        // of the retained root, header and all their descendants.
        if reuseRoot {
            // The retained grid already followed window resizes. Restore its
            // viewport before the next AppKit layout can request another page.
            laidOutSize = bounds.size; laidOutScope = nil; laidOutSearching = searching; laidOutCount = items.count
            offset = scroll.contentView.bounds.minX/pageLayout.geometry.width
            updateFolderPlate()
            updateRootHeaderVisibility()
            empty.frame = NSRect(x:24,y:activeContentFrame.minY+24,width:bounds.width-48,height:40)
        } else if opening || restored { layoutCanvas(openingFolder:opening) }
        else { needsLayout = true; layoutSubtreeIfNeeded() }
        if retained {
            content.canvas = self
            if opening { content.deferFolderPages() }
            content.present(items)
        }
        updatePages()
        verticalScrolled()
        if densityPreviewSizesChanged && !draggingProjection {
            let revision = previewDensityRevision
            if let beforePreviewDensity,
               let afterPreviewDensity = captureCategoryPreviewDensitySnapshot(),
               beforePreviewDensity.page == afterPreviewDensity.page {
                let tilesByID = Dictionary(uniqueKeysWithValues:pageLayout.geometry.indices(on:settledPage).compactMap { index -> (String, ShelfTile)? in
                    guard let tile = content.tile(at:index), let id = tile.content?.id else { return nil }
                    return (id,tile)
                })
                let morph = ShelfCategoryDensityMorph()
                categoryDensityMorph = morph
                suspendPointerLight()
                morph.startPreviewDensity(in:self,from:beforePreviewDensity,to:afterPreviewDensity,tiles:tilesByID) { [weak self] in
                    guard let self else { return }
                    if self.previewDensityRevision == revision {
                        self.previewDensityAnimating = false
                    }
                    self.cancelCategoryDensityMotion()
                    if !self.previewDensityAnimating, let window = self.window, window.isVisible {
                        self.updatePointerLight(at:window.mouseLocationOutsideOfEventStream)
                    }
                }
            }
            let duration = (ShelfInteractionMotion.reduced ? ShelfCategoryDensityMorph.reducedDuration : ShelfCategoryDensityMorph.previewDuration) + 0.02
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
                guard let self, self.previewDensityRevision == revision, self.previewDensityAnimating else { return }
                self.previewDensityAnimating = false
                if let window = self.window, window.isVisible {
                    self.updatePointerLight(at: window.mouseLocationOutsideOfEventStream)
                }
                if !self.categoryDensityMotionActive {
                    self.categoryDensityMotionEnded?()
                }
            }
        }
        if (changed || retained || restored || changes.light), !draggingProjection, !previewDensityAnimating {
            reconcilePointerLight()
        }
        if let previous = finishingFrames {
            finishingFrames = nil
            for item in content.preparedTiles {
                let tile = item
            guard let id = tile.content?.id, let old = previous[id], let layer = tile.layer else { continue }
                // The lift owns the source's flight. Its real tile must already be
                // at the destination when we hand the artwork back.
                if id == dragLiftID {
                    ShelfInteractionMotion.set(layer,"transform",ShelfInteractionMotion.transform(),animated:false)
                    tile.visual.setReflow(.zero,animated:false)
                    continue
                }
                let now = convert(tile.frame,from:content)
                let start = ShelfInteractionMotion.transform(x:old.minX-now.minX,y:old.minY-now.minY)
                tile.visual.setReflow(CGSize(width:old.minX-now.minX,height:old.minY-now.minY),animated:false)
                ShelfInteractionMotion.set(layer,"transform",start,animated:false)
                ShelfInteractionMotion.set(layer,"transform",ShelfInteractionMotion.transform(),duration:ShelfInteractionMotion.reflowDuration)
            }
            content.prepareForDisplay()
            content.preparedTiles.filter { $0.content?.id != dragLiftID }.forEach { $0.visual.setReflow(.zero,animated:!ShelfInteractionMotion.reduced) }
        }
    }
    private func replaceProjectionView() {
        cancelOuterBounce()
        previewDensityRevision += 1
        previewDensityAnimating = false
        pointerLightCache = nil
        pointerLightOverlay.detach(animated:false)
        // Scope/search changes replace the scene; page motion and artwork
        // updates retain the visible page hosts and their input adapters.
        let focused = window?.firstResponder === content
        let layout = ShelfPageLayout()
        layout.geometry.width = pageLayout.geometry.width; layout.geometry.height = pageLayout.geometry.height; layout.geometry.horizontalInset = pageLayout.geometry.horizontalInset; layout.geometry.verticalInset = pageLayout.geometry.verticalInset
        layout.geometry.columns = pageLayout.geometry.columns; layout.geometry.rows = pageLayout.geometry.rows; layout.geometry.verticalList = verticalList
        layout.geometry.listHeaders = pageLayout.geometry.listHeaders
        layout.geometry.count = items.count; layout.geometry.footprints = items.map { $0.size.footprint }; layout.geometry.anchors = pageLayout.geometry.anchors
        Self.fitFootprints(on: layout.geometry)
        let replacement = ShelfContentSurface(layout:layout)
        replacement.canvas = self
        replacement.frame = NSRect(origin:.zero,size:layout.geometry.contentSize)
        pageLayout = layout; content = replacement; scroll.documentView = replacement
        replacement.present(items)
        if focused { window?.makeFirstResponder(replacement) }
    }
    func applyArtwork(_ updates: [Int:[CGImage]]) {
        guard !updates.isEmpty else { return }
        for (index,images) in updates where items.indices.contains(index) { items[index].artwork = images }
        content.applyArtwork(updates)
        if let morph = categoryDensityMorph, morph.isPreviewMorph {
            var decoded: [String:CGImage] = [:]
            for (index,images) in updates where items.indices.contains(index) {
                for (id,image) in zip(items[index].previewIDs,images) where image !== ShelfTileContent.placeholder {
                    decoded[id] = image
                }
            }
            morph.refreshArtwork(decoded)
        }
        guard let scope, let index = retainedRoot?.items.firstIndex(where:{ $0.id == scope }),
              let folder = retainedRoot?.items[index] else { return }
        // Entrance slots and destination slots can represent different apps.
        var decoded: [String:CGImage] = [:]
        for (i,images) in updates where items.indices.contains(i) {
            if let image = images.first, image !== ShelfTileContent.placeholder { decoded[items[i].id] = image }
        }
        var artwork = folder.artwork
        for slot in artwork.indices {
            if let image = decoded[folder.previewIDs[slot]] { artwork[slot] = image }
        }
        retainedRoot?.items[index].artwork = artwork
        retainedRoot?.content.applyArtwork([index:artwork])
        folderMorph?.refreshArtwork(decoded,source:artwork)
    }
    static let outerBounceAnimationKey = "shelf-outer-bounce"
    private(set) var outerBounceActive = false
    private var outerBounceEpoch: UInt64 = 0
    private var outerBounceTimeline: ShelfPageTimeline?
    private var outerBounceStarted: TimeInterval = 0
    private var outerBounceDuration: TimeInterval = 0

    func setOuterBounceTranslation(_ x: CGFloat) {
        outerBounceEpoch &+= 1
        outerBounceTimeline = nil
        outerBounceActive = abs(x) > 0.001
        CATransaction.begin(); CATransaction.setDisableActions(true)
        scroll.wantsLayer = true
        scroll.layer?.removeAnimation(forKey:Self.outerBounceAnimationKey)
        scroll.layer?.transform = CATransform3DMakeTranslation(x,0,0)
        CATransaction.commit()
        if outerBounceActive { suspendPointerLight() }
    }
    var displayedOuterBounceTranslation: CGFloat {
        guard outerBounceActive else { return 0 }
        guard let timeline = outerBounceTimeline else { return scroll.layer?.transform.m41 ?? 0 }
        let elapsed = CACurrentMediaTime()-outerBounceStarted
        if elapsed >= 1.0/120, let presentation = scroll.layer?.presentation() {
            return presentation.transform.m41
        }
        return -CGFloat(timeline.motion(at:min(elapsed,outerBounceDuration)).position)*pageLayout.geometry.width
    }
    func takeOverOuterBounceOffset() -> Double? {
        let width = Double(pageLayout.geometry.width)
        let x = displayedOuterBounceTranslation
        guard width > 0, abs(x) > 0.001 else { return nil }
        setOuterBounceTranslation(x)
        return -Double(x)/width
    }
    func settleOuterBounce(motion: ShelfPageMotion) {
        let timeline = ShelfPageTimeline(motion:motion,maximumOffset:ShelfOuterEdgeBounce.maxOffset)
        outerBounceEpoch &+= 1
        let epoch = outerBounceEpoch
        outerBounceTimeline = timeline
        outerBounceDuration = timeline.duration
        outerBounceActive = true
        let width = Double(pageLayout.geometry.width)
        let animation = CAKeyframeAnimation(keyPath:"transform.translation.x")
        animation.values = timeline.states.map { -$0.position*width }
        animation.duration = outerBounceDuration
        animation.calculationMode = .linear
        ShelfMotionRate.configure(animation)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.outerBounceEpoch == epoch else { return }
                self.cancelOuterBounce()
            }
        }
        scroll.layer?.transform = CATransform3DIdentity
        outerBounceStarted = CACurrentMediaTime()
        scroll.layer?.add(animation,forKey:Self.outerBounceAnimationKey)
        CATransaction.commit()
    }
    func cancelOuterBounce() {
        onCancelOuterBounce?()
        guard outerBounceActive else { return }
        setOuterBounceTranslation(0)
    }

    // A coalesced scroll can deliver several frames of travel in one event.
    // Apply the full input to navigation immediately, but spread the excess
    // over a short interval on the clip layer.
    private static let inputKey = "shelf-page-input"
    var trackedOffset: Double {
        guard let layer = scroll.contentView.layer,
              let input = layer.animation(forKey:Self.inputKey) as? CABasicAnimation,
              let from = input.fromValue as? Double else { return offset }
        let elapsed = layer.convertTime(CACurrentMediaTime(),from:nil)-input.beginTime
        let progress = min(1,max(0,elapsed/input.duration))
        let origin = from/Double(pageLayout.geometry.width)
        return origin+(offset-origin)*progress
    }
    private var inputAnimating: Bool {
        scroll.contentView.layer?.animation(forKey:Self.inputKey) != nil
    }
    func trackDelta(_ change: Double, intent: ShelfIntent) {
        let visual = trackedOffset
        // Reverse from the visible position without changing gesture travel.
        let origin = (offset-visual)*change < 0 ? visual : offset
        let range = intent.gestureRange(pages:pages)
        let next = min(range.upperBound,max(range.lowerBound,origin+change))
        guard next != offset else { return }
        setOffset(next)
        let delta = offset-visual
        guard abs(delta) > 0.10, offset > 0, offset < Double(pages-1),
              let layer = scroll.contentView.layer else { return }
        let width = Double(pageLayout.geometry.width)
        // Repeated turns share a single lag budget across the gesture.
        let room = 0.18-abs(offset-intent.offset)
        guard room > 0.001 else { return }
        let lag = copysign(min(room,abs(delta)-0.06),delta)
        let animation = CABasicAnimation(keyPath:"bounds.origin.x")
        animation.fromValue = (offset-lag)*width
        animation.toValue = offset*width
        animation.duration = abs(lag)/5
        animation.beginTime = layer.convertTime(CACurrentMediaTime(),from:nil)
        animation.timingFunction = CAMediaTimingFunction(name:.linear)
        ShelfMotionRate.configure(animation)
        layer.add(animation,forKey:Self.inputKey)
    }
    func setOffset(_ value: Double) {
        scroll.contentView.layer?.removeAnimation(forKey:Self.inputKey)
        applyOffset(value)
        if let latestDrag, offset == Double(targetPage) { _ = dragUpdate(latestDrag) }
    }
    func reapplyOffset() { applyOffset(offset) }
    private func applyOffset(_ value: Double) {
        guard !verticalList else { return }
        let clamped = min(Double(max(0,pages-1)),max(0,value))
        let moved = abs(clamped-offset) > 0.0001
        if moved { pointerLightCache = nil }
        offset = clamped
        scroll.contentView.scroll(to: NSPoint(x: offset*Double(pageLayout.geometry.width),y: 0)); scroll.reflectScrolledClipView(scroll.contentView)
        if moved, pointerLight.target != nil || pointerLight.edgesVisible {
            suspendPointerLight()
        }
    }
    func updatePages() {
        content.setAccessibilityValue(L10n.fmt("Page %lld of %lld", settledPage+1, pages))
        layoutIndicators(); content.refreshTileState()
    }
    func indicatorLayout(for pageCount: Int, inFolder: Bool) -> NSRect {
        let shown = min(15,max(1,pageCount))
        let available = inFolder ? folderFrame.width-32 : max(12*CGFloat(shown),bounds.width-128)
        let width = min(18,available/CGFloat(shown))
        return NSRect(x:(bounds.width-CGFloat(shown)*width)/2,
                      y:inFolder ? folderFrame.maxY-32 : bounds.height-38,
                      width:CGFloat(shown)*width,height:24)
    }
    private func layoutIndicators() {
        let indicators = folderPresented ? folderIndicators : pageIndicators
        indicators.present(pages:pages,target:targetPage,settled:settledPage,frame:indicatorLayout(for:pages,inFolder:folderPresented))
        folderIndicators.isHidden = !folderPresented
        if !closingFolder { pageIndicators.isHidden = folderPresented || browseTransition.ownsIndicatorOverlay }
    }
    func refreshBrowseChromeVisibility() {
        updateRootHeaderVisibility(forFolderClose:closingFolder)
        layoutIndicators()
    }
    private(set) lazy var browseTransition = ShelfBrowseTransition(canvas:self)
    private enum BrowseChange { case none, replace, adopt }
    private var browseChange = BrowseChange.none
    var bodyInputBlocked: Bool {
        folderBlocksInput || browseTransition.active || browseTransition.liveStageAnimating || outerBounceActive || inputAnimating || !content.isDescendant(of:self)
    }
    func cancelBrowseTransition() { cancelOuterBounce(); cancelBrowseGesture?(); browseTransition.cancel() }
    func withPreparedBrowseChange(_ update:() -> Void) {
        browseChange = .adopt
        defer { browseChange = .none }
        update()
    }
    func makeBrowseScene(mode: ShelfBrowseMode, page: Int, listScrollY: CGFloat, categorySize: ShelfFolderSize, projection: ShelfContentProjection, revision: UInt64) -> ShelfBrowseScene {
        let layout = ShelfPageLayout()
        let scrollView = ShelfScrollView(frame:mode == .list ? listContentFrame : rootScrollFrame)
        scrollView.wantsLayer = true; scrollView.canvas = self; scrollView.drawsBackground = false
        scrollView.appearance = effectiveAppearance
        scrollView.hasHorizontalScroller = false; scrollView.hasVerticalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = mode == .list ? .automatic : .none
        scrollView.contentView.postsBoundsChangedNotifications = false
        let surface = ShelfContentSurface(layout:layout)
        surface.canvas = self; surface.sceneSelection = projection.selection
        scrollView.documentView = surface
        layout.geometry.verticalList = mode == .list
        layout.geometry.listHeaders = mode == .list ? projection.items.indices.filter { projection.items[$0].presentation == .letterHeader } : []
        layout.geometry.horizontalInset = 24
        layout.geometry.verticalInset = mode == .list ? 0 : rootGridVerticalBleed
        layout.geometry.width = scrollView.bounds.width
        layout.geometry.height = scrollView.bounds.height
        let grid = mode == .categories ? categoryGridDimensions : (columns:rootGridColumns,rows:rootGridRows)
        layout.geometry.columns = grid.columns; layout.geometry.rows = grid.rows
        layout.geometry.anchors = projection.items.map { projection.positions[$0.id] }
        layout.geometry.footprints = projection.items.map { $0.size.footprint }
        layout.geometry.count = projection.items.count
        Self.fitFootprints(on: layout.geometry)
        layout.invalidate()
        surface.frame = NSRect(origin:.zero,size:layout.geometry.contentSize)
        let pageCount = layout.geometry.pageCount
        let clampedPage = min(max(0,page),max(0,pageCount-1))
        if mode != .list { layout.preparedPageRange = clampedPage...clampedPage }
        let clampedListY = mode == .list ? max(0,min(listScrollY,surface.bounds.height-scrollView.contentView.bounds.height)) : 0
        let origin = mode == .list ? NSPoint(x:0,y:clampedListY) : NSPoint(x:Double(clampedPage)*Double(layout.geometry.width),y:0)
        scrollView.contentView.scroll(to:origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        surface.present(projection.items)
        surface.prepareForDisplay()
        scrollView.updateListEdges(vertical:mode == .list,content:surface)
        let stage = ShelfBrowseStage(frame:rootBackdrop.bounds)
        stage.wantsLayer = true; stage.clipsToBounds = false
        stage.setAccessibilityElement(false)
        stage.addSubview(scrollView)
        return ShelfBrowseScene(mode:mode,page:clampedPage,pages:pageCount,stage:stage,scroll:scrollView,content:surface,
                                pageLayout:layout,items:projection.items,rootPositions:projection.positions,
                                selected:projection.selection,listScrollY:clampedListY,categorySize:categorySize,
                                categoryAnchorsGrid:mode == .categories ? grid : nil,projection:projection,
                                availableLetters:Self.sectionKeys(in:projection.items),
                                revision:revision,canvasSize:bounds.size)
    }
    func repositionBrowseScene(_ scene: ShelfBrowseScene, page: Int, listScrollY: CGFloat, selection: String?) {
        scene.content.unfreezePresentation()
        let clampedPage = min(max(0,page),max(0,scene.pages-1))
        let clampedListY = scene.mode == .list ? max(0,min(listScrollY,scene.content.bounds.height-scene.scroll.contentView.bounds.height)) : 0
        scene.page = clampedPage
        scene.listScrollY = clampedListY
        scene.selected = selection
        scene.projection.selection = selection
        scene.content.sceneSelection = selection
        scene.pageLayout.preparedPageRange = scene.mode == .list ? nil : clampedPage...clampedPage
        let origin = scene.mode == .list ? NSPoint(x:0,y:clampedListY) : NSPoint(x:Double(clampedPage)*Double(scene.pageLayout.geometry.width),y:0)
        scene.scroll.contentView.scroll(to:origin)
        scene.scroll.reflectScrolledClipView(scene.scroll.contentView)
        scene.content.prepareForDisplay()
        scene.scroll.updateListEdges(vertical:scene.mode == .list,content:scene.content)
    }
    func parkBrowseScene(_ scene: ShelfBrowseScene) {
        guard scene.scroll !== scroll else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        scene.content.freezePresentation()
        scene.stage.layer?.removeAllAnimations()
        scene.stage.layer?.opacity = 1
        scene.stage.layer?.sublayerTransform = CATransform3DIdentity
        scene.stage.frame = parkedBrowseHost.bounds
        scene.scroll.layer?.removeAllAnimations()
        scene.scroll.layer?.opacity = 1
        scene.scroll.layer?.transform = CATransform3DIdentity
        scene.scroll.frame = scene.mode == .list ? listContentFrame : rootScrollFrame
        if scene.stage.superview !== parkedBrowseHost {
            parkedBrowseHost.addSubview(scene.stage)
        }
        CATransaction.commit()
    }
    var canAdoptBrowseScene: Bool { scope == nil && retainedRoot == nil && !searching }
    func adoptBrowseScene(_ scene: ShelfBrowseScene) {
        precondition(scope == nil && retainedRoot == nil)
        let previousPage = targetPage
        let previousScrollY = scroll.contentView.bounds.minY
        let previousPages = pages
        let previousLetters = Self.sectionKeys(in:items)
        let incomingAligned = scene.alignedWithPage
        scene.content.unfreezePresentation()
        scene.content.sceneSelection = nil
        if scene.stage.superview !== rootBackdrop {
            scene.stage.frame = rootBackdrop.bounds
            rootBackdrop.addSubview(scene.stage,positioned:.above,relativeTo:browseStage)
        }
        swap(&browseStage,&scene.stage); swap(&scroll,&scene.scroll); swap(&content,&scene.content); swap(&pageLayout,&scene.pageLayout)
        // A resize may still be pending when the outgoing layout changes hands.
        swap(&renderedCanvasSize,&scene.canvasSize)
        swap(&items,&scene.items); swap(&rootPositions,&scene.rootPositions)
        swap(&selected,&scene.selected); swap(&categoryAnchorsGrid,&scene.categoryAnchorsGrid)
        swap(&browseMode,&scene.mode); swap(&categorySize,&scene.categorySize)
        searching = false
        let clampedPage = min(max(0,scene.page),max(0,pages-1))
        targetPage = clampedPage
        if browseMode == .list || incomingAligned {
            settledPage = clampedPage; offset = Double(clampedPage)
        } else {
            let visualOffset = min(Double(max(0,pages-1)),max(0,Double(scroll.contentView.bounds.minX/max(1,pageLayout.geometry.width))))
            offset = visualOffset
            settledPage = Int(visualOffset.rounded())
        }
        scroll.canvas = self; content.canvas = self
        scroll.appearance = nil
        for tile in content.preparedTiles {
            tile.canvas = self
            tile.visual.feedback(tile:tile,animated:false)
        }
        listSelection.update()
        scroll.updateListEdges(); content.refreshTileState()
        scene.page = previousPage; scene.pages = previousPages; scene.listScrollY = previousScrollY
        scene.availableLetters = previousLetters
        scene.projection.selection = scene.selected
        scene.scroll.appearance = effectiveAppearance
        scene.content.sceneSelection = scene.selected
        scene.content.refreshTileState()
        for tile in scene.content.preparedTiles { tile.cancelTransientPress() }
        scene.scroll.updateListEdges(vertical:scene.mode == .list,content:scene.content)
    }
    func performBrowseChange(to mode: ShelfBrowseMode, targetPages: Int?, targetPage: Int?, targetLetters: Set<String>?, retiredScene: ShelfBrowseScene?,
                             finished: @escaping (ShelfBrowseScene?) -> Void,
                             commitTakeover: ((ShelfBrowseScene) -> Void)?, update: () -> Void) {
        browseChange = retiredScene != nil ? .adopt : .replace
        defer { browseChange = .none }
        // A section switch freezes the outgoing page before applying navigation.
        if folderPresented && contentMotionActive { cancelContentMotion() }
        browseTransition.perform(to:mode,targetPages:targetPages,targetPage:targetPage,targetLetters:targetLetters,
                                 retired:retiredScene,reduced:ShelfInteractionMotion.reduced,
                                 finished:finished,commitTakeover:commitTakeover,update:update)
    }
    private var folderMotion: ShelfFolderMotion?
    var contentMotionActive: Bool { folderMotion != nil }
    var folderGridAppearing: Bool {
        guard let folderMotion else { return false }
        return CACurrentMediaTime()-folderMotion.start < 0.14
    }
    private(set) var categoryDensityMorph: ShelfCategoryDensityMorph?
    var categoryDensityMotionActive: Bool { categoryDensityMorph != nil }
    private var contentMotionEnd: DispatchWorkItem?
    private(set) var closingFolder = false
    private(set) var folderMorph: ShelfFolderMorph?

    private func makeFolderMorph(index: Int, content: ShelfContentSurface, layout: ShelfPageLayout, items: [ShelfTileContent]) -> ShelfFolderMorph? {
        guard let attributes = layout.frame(at:index) else { return nil }
        if let tile = content.tile(at:index) {
            return ShelfFolderMorph(tile:tile,canvas:self)
        }
        let tile = ShelfTile(frame: attributes); tile.content = items[index]
        tile.canvas = self; tile.appearance = effectiveAppearance
        tile.visual.feedback(tile:tile,animated:false)
        let anchor = convert(tile.visibleArtworkFrame.offsetBy(dx: attributes.minX,dy: attributes.minY),from: content)
        return ShelfFolderMorph(tile:tile,anchor:anchor,canvas:self)
    }
    func folderAnchor(_ id: String) -> NSRect? {
        guard let index = items.firstIndex(where: { $0.id == id }),
              let morph = makeFolderMorph(index:index,content:content,layout:pageLayout,items:items) else { return nil }
        folderMorph?.restoreSource()
        folderMorph = morph
        return morph.anchor
    }
    func animateScopeChange() {
        animateFolderTransition(closing:false)
    }
    private func refreshClosingFolderSource() {
        if retainedRoot != nil, let scope, folderMorph?.sourceTile.content?.id != scope {
            layoutRetainedRoot()
        }
        guard let scope, let sourceTile = folderMorph?.sourceTile, var updated = sourceTile.content, updated.id == scope else { return }
        let old = updated
        updated.projectPreview(members: items.map(\.id), limits: folderLimits)
        var artByID = Dictionary(zip(old.previewIDs, old.artwork).filter { $0.1 !== ShelfTileContent.placeholder },
                                 uniquingKeysWith: { first, _ in first })
        for item in items {
            if let image = item.artwork.first, image !== ShelfTileContent.placeholder {
                artByID[item.id] = image
            }
        }
        updated.artwork = updated.previewIDs.map { artByID[$0] ?? ShelfTileContent.placeholder }
        guard updated != old else { return }
        sourceTile.content = updated
        sourceTile.rebuildVisual()
        if var saved = retainedRoot, let index = saved.items.firstIndex(where: { $0.id == updated.id }) {
            saved.items[index] = updated
            saved.content.updateRetainedItem(updated, at: index)
            retainedRoot = saved
        }
    }
    func animateFolderClose(badgeText: String?, completion: @escaping () -> Void) {
        guard folderPresented else { completion(); return }
        guard !closingFolder else { return }
        refreshClosingFolderSource()
        folderMorph?.closingBadge = badgeText
        animateFolderTransition(closing:true,completion:completion)
    }
    private func fadeInRootIndicators(at start: CFTimeInterval) {
        let layer = pageIndicators.layer!
        let fade = CABasicAnimation(keyPath:"opacity")
        fade.fromValue = 0; fade.toValue = 1
        fade.beginTime = layer.convertTime(start,from:nil)
        fade.fillMode = .backwards
        fade.duration = ShelfInteractionMotion.reduced ? 0.10 : 0.18
        fade.timingFunction = CAMediaTimingFunction(name:.easeOut)
        ShelfMotionRate.configure(fade)
        layer.add(fade,forKey:"shelf-folder-opacity")
    }
    private func animateFolderTransition(closing: Bool, completion: (() -> Void)? = nil) {
        let previous = folderMotion
        // Join AppKit's event transaction so a close doesn't force an early
        // commit of every pending layer update in the window.
        let disabled = CATransaction.disableActions()
        CATransaction.setDisableActions(true)
        defer { CATransaction.setDisableActions(disabled) }
        if closing { content.cancelDeferredFolderPages() }
        if closing || previous != nil { clearContentMotion() }
        closingFolder = closing
        suspendPointerLight()
        updateRootHeaderVisibility(forFolderClose:true)
        let reduced = ShelfInteractionMotion.reduced || folderMorph == nil
        // A drag can open a displaced, enlarged tile. Keep the original path
        // during reversals, but return to the settled slot after opening.
        if closing, previous == nil, let frame = expandedPlate?.thumbnailFrame(in:layer!) {
            folderMorph?.anchor = frame
        }
        if !reduced { folderMorph?.prepare(in:self,closing:closing) }
        let motion = ShelfFolderMotion(closing:closing,reduced:reduced,previous:previous)
        folderMotion = motion
        if let folderMorph, !reduced {
            let anchor = folderMorph.anchor
            let pad = expandedPlate?.pad ?? 0
            motion.animatePlate(folderPlate,from:anchor.insetBy(dx:-pad,dy:-pad),to:folderPlate.frame)
            if let expandedPlate {
                if let material = expandedPlate.material {
                    motion.animatePath(material,on:folderPlate,from:anchor.size,to:folderFrame.size)
                }
                let paths = motion.poses.map { pose in
                    folderShadowPath(in:pose.frame(from:anchor,to:folderFrame),progress:pose.size)
                }
                motion.animate(folderShadow,"shadowPath",values:paths)
                motion.animate(folderShadowMask,"path",values:paths.map(folderShadowExterior))
                motion.animate(folderShadow,"opacity") { $0.size }
                folderMorph.animateShadows(of:expandedPlate,to:folderFrame,motion:motion)
            }
        } else {
            expandedPlate?.keepThumbnailDuringFade()
            motion.animate(folderShadow,"opacity") { $0.position }
            motion.animate(folderPlate,"opacity") { $0.position }
        }
        if !reduced { folderMorph?.animate(in:self,motion:motion) }
        else {
            folderMorph?.restoreSource()
            for view in folderForegroundViews where !view.isHidden {
                motion.animate(view.layer!,"opacity") { $0.position }
            }
        }
        for view in rootHeaderViews where !view.isHidden {
            view.wantsLayer = true
            motion.animate(view.layer!,"opacity") { $0.background }
        }
        if closing, !reduced, let root = retainedRoot, root.layout.geometry.pageCount > 1 {
            let count = root.layout.geometry.pageCount
            let page = min(pageIndicators.state.presentation.target,count-1)
            pageIndicators.present(pages:count,target:page,settled:page,frame:indicatorLayout(for:count,inFolder:false))
            pageIndicators.isHidden = false
            fadeInRootIndicators(at:motion.start+motion.duration-ShelfSpring.landingDuration)
        }
        let backdrop = rootBackdrop.layer!
        rootBackdrop.alphaValue = closing ? 1 : 0
        motion.animate(backdrop,"opacity") { $0.background }
        if !reduced {
            motion.transform(rootBackdrop,canvas:self,origin:CGPoint(x:bounds.midX,y:bounds.midY),travel:.zero) { pose in
                let scale = 1-0.13*pose.size
                return CGSize(width:scale,height:scale)
            }
        }
        let finishItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Join AppKit's transaction, just as at launch. A standalone
            // commit here forces pending host layout into the handoff.
            let disabled = CATransaction.disableActions()
            CATransaction.setDisableActions(true)
            defer { CATransaction.setDisableActions(disabled) }
            if closing {
                self.clearContentMotion(returningToRoot:true)
                completion?()
                if self.folderPresented && !self.contentMotionActive { self.updateRootHeaderVisibility(); self.updateRootBackdrop(); self.pageIndicators.isHidden = true }
                if reduced, !self.folderPresented, self.pages > 1, !self.pageIndicators.isHidden {
                    self.fadeInRootIndicators(at:CACurrentMediaTime())
                }
            } else { self.cancelContentMotion() }
        }
        contentMotionEnd = finishItem
        DispatchQueue.main.asyncAfter(deadline:.now()+motion.duration) { [weak self] in
            guard let self, self.contentMotionEnd === finishItem else { return }
            finishItem.perform()
            if let info = self.latestDrag { _ = self.dragUpdate(info) }
            // A stationary pointer would relight the rim after it has settled.
            // Resume the root glow on the next pointer event.
            if !closing, let window = self.window, window.isVisible {
                self.updatePointerLight(at: window.mouseLocationOutsideOfEventStream)
            }
        }
    }
    // Opening already owns the destination page. Allow hits and selection
    // without truncating the spring. Closing must first restore the root.
    private var folderBlocksInput: Bool {
        guard let folderMotion else { return false }
        return closingFolder || CACurrentMediaTime() < folderMotion.interactiveAt
    }
    func finishCloseForPointer(at point:NSPoint) {
        guard closingFolder else { return }
        if let root = retainedRoot, root.scroll.bounds.contains(root.scroll.convert(point,from:nil)),
           !root.content.preparedTiles.contains(where:{ $0.containsPointerTarget($0.convert(point,from:nil)) }) { return }
        finishFolderTailForInput()
    }
    func finishFolderTailForInput() {
        guard let folderMotion, CACurrentMediaTime() >= folderMotion.interactiveAt else { return }
        contentMotionEnd?.perform()
    }
    func finishClosingFolder() {
        guard closingFolder else { return }
        // The close owns pending navigation. A geometry change completes that
        // owner before replacing its projection, rather than cancelling it.
        contentMotionEnd?.perform()
    }
    var categoryDensityMotionEnded: (() -> Void)?
    func captureCategoryPreviewDensitySnapshot() -> ShelfCategoryPreviewDensitySnapshot? {
        guard browseMode == .categories, !folderPresented, !searching,
              !editingApps, !content.hasActiveMotion,
              bounds.width > 0, bounds.height > 0 else { return nil }
        if let active = categoryDensityMorph, active.isPreviewMorph {
            return active.currentPreviewDensitySnapshot(page:settledPage)
        }
        content.prepare()
        content.layoutSubtreeIfNeeded()
        var cards: [ShelfCategoryPreviewDensitySnapshot.Card] = []
        for index in pageLayout.geometry.indices(on:settledPage) {
            guard let tile = content.tile(at:index) else { continue }
            tile.layoutSubtreeIfNeeded()
            let item = items[index]
            let artworkRect = convert(tile.visibleArtworkFrame,from:tile)
            let cornerFrame = item.folder ? tile.previewFrame(max(0,item.size.previewCapacity-1)) : tile.visibleArtworkFrame
            let cornerRect = convert(cornerFrame,from:tile)
            let cornerCenter = CGPoint(x:cornerRect.midX,y:cornerRect.midY)
            let face = ShelfTileFace(item:item,size:tile.bounds.size)
            let icons = face.previews.compactMap { preview -> ShelfCategoryPreviewDensitySnapshot.Icon? in
                guard !preview.entrance else { return nil }
                return .init(id:preview.id,image:preview.image,frame:convert(preview.frame,from:tile),opacity:Float(item.artworkOpacity))
            }
            let badgeText: String?
            let badgeRect: NSRect?
            if !editingApps, item.presentation == .grid, let badge = item.notificationBadge, !badge.isEmpty {
                badgeText = badge
                badgeRect = convert(NotificationBadgeStyle.shelfGridBadgeFrame(for:badge,tileSize:tile.bounds.size,artworkFrame:tile.visibleArtworkFrame),from:tile)
            } else {
                badgeText = nil
                badgeRect = nil
            }
            cards.append(.init(id:item.id,size:item.size,artworkRect:artworkRect,contour:tile.folderContour,
                               cornerCenter:cornerCenter,icons:icons,
                               glassSlice:tile.visual.state.folderPlate(liquidGlass:true).slice,
                               badgeText:badgeText,badgeRect:badgeRect))
        }
        return ShelfCategoryPreviewDensitySnapshot(page:settledPage,cards:cards)
    }
    func captureCategoryDensitySnapshot() -> ShelfCategoryDensitySnapshot? {
        guard browseMode == .categories, !folderPresented, !searching,
              bounds.width > 0, bounds.height > 0 else { return nil }
        var pageByID: [String:Int] = [:]
        for index in items.indices {
            let id = items[index].id
            if pageByID[id] == nil { pageByID[id] = pageLayout.geometry.page(for:index) }
        }
        if let active = categoryDensityMorph {
            if active.isFullCardMorph {
                return active.currentPresentationSnapshot(page:settledPage,pageByID:pageByID)
            }
            cancelCategoryDensityMotion(notify:false)
        }
        content.layoutSubtreeIfNeeded()
        content.prepareForDisplay()
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        let scale = window?.backingScaleFactor ?? 2
        var cards: [ShelfCategoryDensitySnapshot.Card] = []
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for index in pageLayout.geometry.indices(on:settledPage) {
                guard let frameInContent = pageLayout.frame(at:index),
                      let tile = content.tile(at:index) else { continue }
                tile.layoutSubtreeIfNeeded()
                let item = items[index]
                let tileFrame = convert(frameInContent,from:content)
                let artworkRect = convert(tile.visibleArtworkFrame,from:tile)
                let captionRect = convert(tile.captionFrame,from:tile)
                let captionRenderer = ImageRenderer(content:ShelfTileCaption(item:item,size:tile.captionFrame.size)
                    .environment(\.colorScheme,dark ? .dark : .light))
                captionRenderer.scale = scale
                let badgeText: String?
                let badgeRect: NSRect?
                let badgeImage: CGImage?
                if !editingApps, item.presentation == .grid, let badge = item.notificationBadge, !badge.isEmpty,
                   let renderedBadge = NotificationBadgeStyle.renderShelfBadgeImage(text:badge,dark:dark,scale:scale) {
                    badgeText = badge
                    badgeRect = convert(NotificationBadgeStyle.shelfGridBadgeFrame(for:badge,tileSize:tile.bounds.size,artworkFrame:tile.visibleArtworkFrame),from:tile)
                    badgeImage = renderedBadge
                } else {
                    badgeText = nil
                    badgeRect = nil
                    badgeImage = nil
                }
                cards.append(.init(id:item.id,size:item.size,tileFrame:tileFrame,artworkRect:artworkRect,captionRect:captionRect,
                                   contour:tile.folderContour,previewImage:tile.folderPreviewImage(),
                                   captionImage:captionRenderer.cgImage,
                                   previewCrossfading:false,captionCrossfading:false,
                                   badgeText:badgeText,badgeRect:badgeRect,badgeImage:badgeImage,badgeCrossfading:false,
                                   initialOpacity:1,initialScale:1))
            }
        }
        return ShelfCategoryDensitySnapshot(page:settledPage,cards:cards,pageByID:pageByID,fromInterruptedMorph:false)
    }
    func animateCategoryDensityTransition(from before: ShelfCategoryDensitySnapshot) {
        cancelCategoryDensityMotion()
        guard let after = captureCategoryDensitySnapshot() else { return }
        let sameLayout = !before.fromInterruptedMorph && before.cards.count == after.cards.count && zip(before.cards,after.cards).allSatisfy { a,b in
            a.id == b.id && a.size == b.size &&
            abs(a.artworkRect.minX-b.artworkRect.minX) < 0.5 &&
            abs(a.artworkRect.minY-b.artworkRect.minY) < 0.5 &&
            abs(a.artworkRect.width-b.artworkRect.width) < 0.5 &&
            abs(a.artworkRect.height-b.artworkRect.height) < 0.5
        }
        guard !sameLayout else { return }
        let morph = ShelfCategoryDensityMorph()
        categoryDensityMorph = morph
        suspendPointerLight()
        morph.start(in:self,from:before,to:after) { [weak self] in
            self?.cancelCategoryDensityMotion()
        }
    }
    func handlePointerDownDuringCategoryDensityMotion(at windowPoint: NSPoint) -> Bool {
        guard categoryDensityMotionActive else { return false }
        let local = convert(windowPoint,from:nil)
        if activeContentFrame.contains(local) {
            cancelCategoryDensityMotion()
            return true
        }
        if densityPicker.isHidden || !densityPicker.bounds.contains(densityPicker.convert(windowPoint,from:nil)) {
            cancelCategoryDensityMotion()
        }
        return false
    }
    func cancelCategoryDensityMotion(notify: Bool = true) {
        guard let morph = categoryDensityMorph else { return }
        categoryDensityMorph = nil
        morph.teardown(restoring:scroll)
        if notify { categoryDensityMotionEnded?() }
    }
    func cancelContentMotion() {
        if contentMotionActive { content.mountFolderPages() }
        clearContentMotion()
    }
    private func clearContentMotion(returningToRoot:Bool = false) {
        cancelOuterBounce()
        cancelCategoryDensityMotion()
        if browseChange == .none {
            cancelBrowseGesture?()
            if browseTransition.active || browseTransition.previewing || browseTransition.hasHandoff {
                browseTransition.cancel()
            }
        }
        expandedPlate?.endFade()
        folderPlate.removeAllAnimations()
        folderShadow.removeAllAnimations()
        folderShadowMask.removeAllAnimations()
        folderMorph?.endMotion()
        pointerLightCache = nil
        contentMotionEnd?.cancel(); contentMotionEnd = nil; folderMotion = nil; closingFolder = false
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if !returningToRoot && folderPresented {
            pageIndicators.layer?.removeAnimation(forKey:"shelf-folder-opacity")
            pageIndicators.isHidden = true
        }
        for view in folderForegroundViews+[rootBackdrop] {
            view.layer?.removeAnimation(forKey:"shelf-folder-opacity")
            view.layer?.removeAnimation(forKey:"shelf-folder-transform")
        }
        for view in rootHeaderViews {
            view.layer?.removeAnimation(forKey:"shelf-folder-opacity")
            if !browseTransition.participatesInTransition(view) {
                view.layer?.opacity = Float(view.alphaValue)
            }
        }
        rootBackdrop.layer?.transform = CATransform3DIdentity
        // The completed close already shows the header and root at full opacity.
        // Leave them in place while the completion restores the retained grid.
        if returningToRoot { CATransaction.commit(); return }
        updateRootHeaderVisibility()
        let backdropAlpha: CGFloat = retainedRoot == nil ? 1 : 0
        rootBackdrop.alphaValue = backdropAlpha; rootBackdrop.layer?.opacity = Float(backdropAlpha)
        CATransaction.commit()
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point,from: superview)
        if let modalDimmer { return bounds.contains(local) ? modalDimmer : nil }
        if folderBlocksInput { return bounds.contains(local) ? self : nil }
        if categoryDensityMotionActive && activeContentFrame.contains(local) { return bounds.contains(local) ? self : nil }
        if (browseTransition.active || browseTransition.liveStageAnimating || outerBounceActive || inputAnimating) && local.y >= min(rootContentFrame.minY,listContentFrame.minY) { return bounds.contains(local) ? self : nil }
        // AppKit's private content section can intercept hits on horizontal pages.
        // Resolve our tile geometry before traversing that section's backing views.
        if !letterIndex.isHidden && letterIndex.frame.contains(local) { return letterIndex.hitTest(local) ?? letterIndex }
        if activeContentFrame.contains(local), !scroll.isHidden {
            let gridPoint = content.convert(local,from: self)
            let candidates: [Int]
            if pageLayout.geometry.verticalList {
                candidates = pageLayout.indices(in:scroll.documentVisibleRect)
            } else {
                let page = Int(floor(gridPoint.x/max(1,pageLayout.geometry.width)))
                candidates = pageLayout.geometry.indices(on:page)
            }
            for index in candidates {
                if pageLayout.frame(at:index)?.contains(gridPoint) == true,
                   let tile = content.tile(at:index) {
                    let tilePoint = tile.convert(local,from: self)
                    if !tile.removeButton.isHidden && tile.removeButton.frame.contains(tilePoint) { return tile.removeButton }
                    guard tile.containsPointerTarget(tilePoint) else { return content }
                    return tile
                }
            }
        }
        let hit = super.hitTest(point)
        if browseTransition.active, let hit,
           hit.isDescendant(of:densityPicker) || hit.isDescendant(of:categoryManagerButton) {
            return bounds.contains(local) ? self : nil
        }
        // The material has no input of its own; outside clicks belong to the
        // canvas so folder dismissal does not depend on responder forwarding.
        if folderPresented && !folderFrame.contains(local) && hit === material { return self }
        if editingApps, hit == nil || hit === scroll || hit === scroll.contentView || hit === content || hit === rootBackdrop { return bounds.contains(local) ? self : nil }
        return hit
    }
    func select(_ id: String?) {
        if let id, contentMotionActive && !folderBlocksInput { folderMorph?.handOff(id,in:content) }
        selected = id; selectionChanged?(id); content.refreshTileState(); listSelection.update()
    }
    func arm(_ id: String) {
        armInput?(id)
        // Direct-launch previews still select their containing tile for keyboard and drag restoration.
        select(items.first(where: { $0.folder && $0.previewIDs.contains(id) })?.id ?? id)
    }
    func release(_ id: String, inside: Bool) { releaseInput?(id,inside) }
    override func scrollWheel(with event: NSEvent) { wheel(event) }
    @discardableResult func routeWheel(_ event:NSEvent) -> Bool {
        if event.momentumPhase.isEmpty && (event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0) {
            finishFolderTailForInput()
        }
        guard modalDimmer == nil, !contentMotionActive else { return true }
        return wheelInput?(event) ?? !verticalList
    }
    func wheel(_ event:NSEvent) { suspendPointerLight(); if !routeWheel(event), verticalList { scroll.scrollNatively(event) } }
    func emptySearchPageStep(for event: NSEvent) -> Int? {
        guard !folderPresented, !heading.editing, !keyboardFocusVisible, !composing,
              !searching, search.text.isEmpty, search.activeEditor?.string.isEmpty != false else { return nil }
        if let editor = window?.firstResponder as? NSTextView, editor !== search.activeEditor { return nil }
        let modifiers = event.modifierFlags.intersection([.command,.control,.option,.shift])
        switch event.keyCode {
        case 123 where modifiers.isEmpty || modifiers == .command: return -1
        case 124 where modifiers.isEmpty || modifiers == .command: return 1
        case 116 where modifiers.isEmpty: return -1
        case 121 where modifiers.isEmpty: return 1
        default: return nil
        }
    }
    func handleEmptySearchPageKey(_ event: NSEvent) -> Bool {
        guard let step = emptySearchPageStep(for: event) else { return false }
        cancelCategoryDensityMotion()
        if closingFolder { finishFolderTailForInput() }
        if folderBlocksInput { return true }
        if verticalList && (event.keyCode == 116 || event.keyCode == 121) {
            if browseTransition.active {
                guard !browseTransition.previewing else { return true }
                cancelBrowseTransition()
            }
            restoreListScroll(listScrollY + CGFloat(step)*scroll.bounds.height)
            return true
        }
        stepPage?(step)
        return true
    }
    func moveByTab(backwards: Bool) -> Bool {
        let geometry = pageLayout.geometry
        let step = backwards ? -1 : 1
        let focus = keyboardFocusVisible ? selected : nil
        var next: Int?
        if verticalList {
            let visible = scroll.documentVisibleRect
            let rows = geometry.listIndices(in:visible).filter { geometry.frame(at:$0)?.intersects(visible) == true }
            if let current = rows.first(where: { items[$0].id == focus }) {
                next = stride(from:current + step,to:backwards ? -1 : items.count,by:step).first { items[$0].canActivate }
            } else {
                next = backwards ? rows.last { items[$0].canActivate } : rows.first { items[$0].canActivate }
            }
        } else {
            for page in stride(from:targetPage,to:backwards ? -1 : pages,by:step) {
                let indices = geometry.indices(on:page)
                let order = backwards ? Array(indices.reversed()) : indices
                let start = order.firstIndex { items[$0].id == focus }.map { $0 + 1 } ?? 0
                next = order.dropFirst(start).first { items[$0].canActivate }
                if next != nil { break }
            }
        }
        guard let next else { return false }
        window?.makeFirstResponder(content)
        keyboardFocusVisible = true
        select(items[next].id)
        if verticalList, let frame = geometry.frame(at:next) {
            content.scrollToVisible(frame)
        } else if geometry.page(for:next) != targetPage {
            navigate?(geometry.page(for:next))
        }
        return true
    }
    func key(_ event: NSEvent) -> Bool {
        cancelCategoryDensityMotion()
        if closingFolder { finishFolderTailForInput() }
        if folderBlocksInput && event.keyCode != 53 { return true }
        let modifiers = event.modifierFlags.intersection([.command,.control,.option,.shift])
        let pagingKey = (!verticalList && modifiers.isEmpty && (event.keyCode == 121 || event.keyCode == 116)) ||
            (modifiers == .command && [123,124].contains(event.keyCode))
        let activateWithSpace = event.keyCode == 49 && (keyboardFocusVisible || folderPresented)
        if !folderPresented, !activateWithSpace, modifiers.intersection([.command,.control]).isEmpty,
           let characters = event.characters, !characters.isEmpty,
           characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) }) {
            if browseTransition.active { cancelBrowseTransition() }
            keyboardFocusVisible = false
            search.focus(initialEvent:event)
            return true
        }
        if browseTransition.active && event.keyCode != 53 {
            if event.modifierFlags.contains(.command), event.keyCode == 49 { return false }
            if !browseTransition.previewing && (pagingKey || browseTransition.nearRest) { cancelBrowseTransition() }
            else if event.keyCode == 48 || LocalKeyEquivalentMenu.command(for: event) == "f" { cancelBrowseTransition() }
            else { return true }
        }
        if LocalKeyEquivalentMenu.command(for: event) == "f" { focusSearch(); return true }
        if event.keyCode == 53 { escape?(); return true }
        if event.modifierFlags.contains(.command), event.keyCode == 49 { return false }
        if verticalList && modifiers.isEmpty && (event.keyCode == 121 || event.keyCode == 116) {
            restoreListScroll(listScrollY + (event.keyCode == 121 ? 1 : -1)*scroll.bounds.height); return true
        }
        if pagingKey {
            let step = (event.keyCode == 121 || event.keyCode == 124) ? 1 : -1
            stepPage?(step)
            return true
        }
        if event.keyCode == 48, modifiers.isSubset(of:.shift) {
            if moveByTab(backwards:modifiers.contains(.shift)) { return true }
            keyboardFocusVisible = false
            if !searching { select(nil) }
            // Replacing the search grid can leave the new document outside the window's key loop.
            if content.nextKeyView == nil { window?.recalculateKeyViewLoop() }
            if event.modifierFlags.contains(.shift) { window?.selectPreviousKeyView(nil) } else { window?.selectNextKeyView(nil) }; return true
        }
        if event.keyCode == 36 || event.keyCode == 76 || activateWithSpace {
            guard selected != nil || !search.text.isEmpty else { return true }
            keyboardFocusVisible = true; activateFocused?(); return true
        }
        if event.keyCode == 110 || (event.keyCode == 109 && event.modifierFlags.contains(.shift)), let selected, let menu = contextMenuForItem?(selected) {
            keyboardFocusVisible = true; contextMenuPresenter.popUp(menu,at: NSPoint(x: 24,y: 90),for: self); return true
        }
        guard [123,124,125,126,115,119].contains(event.keyCode), !items.isEmpty else { return false }
        keyboardFocusVisible = true
        let fallback = verticalList
            ? (items.indices.first { items[$0].presentation != .letterHeader } ?? 0)
            : min(items.count-1,(pageLayout.geometry.indices(on: targetPage).first ?? 0))
        let current = items.firstIndex { $0.id == selected && (!verticalList || $0.presentation != .letterHeader) } ?? fallback
        let index: Int
        if event.keyCode == 115 {
            index = verticalList ? (items.indices.first { items[$0].presentation != .letterHeader } ?? 0) : 0
        } else if event.keyCode == 119 {
            index = verticalList ? (items.indices.last { items[$0].presentation != .letterHeader } ?? items.count-1) : items.count-1
        } else {
            index = pageLayout.geometry.neighbor(of: current, key: event.keyCode)
        }
        if verticalList {
            scrollToListItem(items[index].id)
            select(items[index].id)
        } else {
            select(items[index].id)
            navigate?(pageLayout.geometry.page(for: index))
        }
        return true
    }
    private func showSettings() { if editingApps { setEditingApps(false) } else { openSettings?() } }
    func focusSearch() {
        guard !folderPresented else { return }
        cancelBrowseTransition()
        layoutSubtreeIfNeeded()
        keyboardFocusVisible = false; search.focus()
    }
    var composing: Bool { (window?.firstResponder as? NSTextView)?.hasMarkedText() == true }
    func beginRename(_ name:String) {
        cancelContentMotion(); renameEvent?("begin")
        heading.beginEditing(name); layoutHeading()
    }
    private func layoutHeading() {
        let text = heading.editing ? heading.draft : heading.title
        let measured = (text as NSString).size(withAttributes:[.font:ShelfFolderHeading.font]).width
        let grid = pageLayout.geometry
        let cell = CGSize(width:grid.gridWidth/CGFloat(grid.columns),height:grid.gridHeight/CGFloat(grid.rows))
        let leading = grid.horizontalInset+ShelfIconGeometry.body(in:ShelfTileGeometry.gridArtworkFrame(cell,category:false)).minX
        let x = folderFrame.minX+leading-14
        let maxWidth = max(40,folderFrame.maxX-x-16)
        let width = heading.editing
            ? min(maxWidth,min(480,max(180,ceil(measured)+28)))
            : min(maxWidth,ceil(measured)+28)
        heading.frame = NSRect(x:x,y:folderFrame.minY-ShelfFolderHeading.reservedHeight,width:width,height:ShelfFolderHeading.height)
    }
    func cancelRename() {
        if heading.editing { renameEvent?("cancel") }
        heading.endEditing(); heading.isHidden = !folderPresented; layoutHeading()
        window?.makeFirstResponder(content)
    }
    private func finishRename() {
        guard heading.editing else { return }
        let name = heading.draft
        guard !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { NSSound.beep(); return }
        renameEvent?("commit"); heading.endEditing(); heading.isHidden = !folderPresented
        layoutHeading(); renameCommit?(name)
    }
    override func mouseDown(with event: NSEvent) {
        if editingApps { setEditingApps(false); return }
        if !closingFolder && folderPresented && !folderFrame.contains(convert(event.locationInWindow,from: nil)) { goBack?() }
    }
    override func rightMouseDown(with event: NSEvent) {
        guard folderPresented, browseMode == .custom, !folderBlocksInput,
              !composing, !draggingProjection, let scope,
              let menu = contextMenuForItem?(scope) else { return }
        contextMenuPresenter.popUp(menu,with:event,for:self)
    }
    private var dragEnteredFolder = false
    override func wantsPeriodicDraggingUpdates() -> Bool { false }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard validDrag(sender) else { return [] }
        let point = convert(sender.draggingLocation,from: nil)
        if folderPresented {
            if folderFrame.contains(point) { dragEnteredFolder = true }
            else if dragEnteredFolder { dragBack() }
        }
        guard !folderPresented, activeContentFrame.contains(point) else { return [] }
        return dragUpdate(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        dragExited(sender)
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        validDrag(sender) && !folderPresented && activeContentFrame.contains(convert(sender.draggingLocation,from: nil))
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard prepareForDragOperation(sender) else { return false }
        // A release can arrive before AppKit retargets the newly exposed content.
        return drop(sender)
    }
    private func folderShadowPath(in rect:CGRect,progress:CGFloat) -> CGPath {
        if let material = expandedPlate?.material { return material.path(in:rect,progress:progress) }
        if let tile = folderMorph?.sourceTile { return tile.folderContour.path(in:rect) }
        return RoundedRectangle(cornerRadius:ShelfFolderMaterial.expandedRadius).path(in:rect).cgPath
    }
    private func folderShadowExterior(_ contour:CGPath) -> CGPath {
        let path = CGMutablePath()
        path.addRect(folderShadow.bounds)
        path.addPath(contour)
        return path
    }
    private func updateFolderPlate() {
        let tile = folderPresented ? folderMorph?.sourceTile : nil
        let plate = tile?.visual.state.folderPlate(liquidGlass:rendersLiquidGlass)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if expandedPlate !== plate {
            expandedPlate?.layer.removeAllAnimations()
            expandedPlate?.restore()
            expandedPlate = plate
        }
        unanchoredPlate.isHidden = plate != nil
        unanchoredPlate.frame = folderFrame
        if let tile, let plate {
            plate.configure(contour:tile.folderContour,size:tile.visibleArtworkFrame.size,
                            largeShadow:retainedRoot?.content.usesLargeGlassShadow(for:tile) ?? (tile.content?.size != .small),
                            dark:effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua,
                            opaque:NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
                            scale:window?.backingScaleFactor ?? 2,appearance:effectiveAppearance)
            plate.expand(in:folderPlateHost.layer!,frame:folderFrame)
        }
        if folderPresented {
            folderShadow.frame = folderPlateHost.bounds
            folderShadowMask.frame = folderShadow.bounds
            folderShadowMask.contentsScale = window?.backingScaleFactor ?? 2
            let path = folderShadowPath(in:folderFrame,progress:1)
            folderShadow.shadowPath = path
            folderShadowMask.path = folderShadowExterior(path)
        }
        CATransaction.commit()
    }
    // Keep one empty document attached at zero size. It has no canvas or
    // tiles until selected, so clip reflection cannot project the root into it.
    private func makeFolderPage() -> (scroll:ShelfScrollView,content:ShelfContentSurface) {
        let scroll = ShelfScrollView(frame:.zero)
        scroll.wantsLayer = true; scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false; scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .none; scroll.verticalScrollElasticity = .none
        let content = ShelfContentSurface(layout:ShelfPageLayout())
        content.prepareFolderHost()
        scroll.documentView = content
        folderForegroundClip.addSubview(scroll)
        return (scroll,content)
    }
    private func retainRootPage() {
        guard retainedRoot == nil else { return }
        dragEnteredFolder = false
        content.setPresentationActive(false)
        retainedRoot = (scroll,content,pageLayout,items)
        (scroll,content) = readyFolder ?? makeFolderPage()
        readyFolder = nil
        scroll.setAccessibilityHidden(false)
        scroll.canvas = self
        pageLayout = content.pageLayout
        offset = 0
    }
    // A drop into the open folder compacts Home before it becomes visible again.
    func removeRetainedRootItem(_ id: String) {
        guard var saved = retainedRoot, let index = saved.items.firstIndex(where: { $0.id == id }) else { return }
        saved.items.remove(at:index)
        retainedRoot = saved
        let geometry = saved.layout.geometry
        geometry.anchors = saved.items.map { rootPositions[$0.id] }
        geometry.footprints.remove(at:index)
        geometry.count = saved.items.count
        saved.layout.invalidate()
        saved.content.frame.size = geometry.contentSize
        saved.content.present(saved.items)
    }
    /// Keep the concealed source in the same root geometry a later close uses.
    private func layoutRetainedRoot() {
        guard let saved = retainedRoot else { return }
        let grid = categoryFolder ? categoryGridDimensions : (columns:rootGridColumns,rows:rootGridRows)
        let bleed = rootGridVerticalBleed
        let targetFrame = rootScrollFrame
        let changed = saved.scroll.frame != targetFrame || saved.layout.geometry.verticalInset != bleed || saved.layout.geometry.columns != grid.columns || saved.layout.geometry.rows != grid.rows
        let staleMorph = scope != nil && folderMorph?.sourceTile.content?.id != scope
        guard changed || staleMorph else { return }
        if changed {
            let rootPage = saved.scroll.contentView.bounds.minX/max(1,saved.layout.geometry.width)
            saved.scroll.frame = targetFrame
            saved.layout.geometry.verticalInset = bleed
            saved.layout.geometry.width = targetFrame.width
            saved.layout.geometry.height = targetFrame.height
            saved.layout.geometry.columns = grid.columns; saved.layout.geometry.rows = grid.rows
            Self.fitFootprints(on: saved.layout.geometry)
            saved.layout.invalidate(); saved.content.frame.size = saved.layout.geometry.contentSize
            saved.scroll.contentView.scroll(to:NSPoint(x:rootPage*saved.layout.geometry.width,y:0))
            saved.scroll.reflectScrolledClipView(saved.scroll.contentView)
            saved.content.prepare()
        }
        if let index = saved.items.firstIndex(where: { $0.id == scope }) {
            folderMorph?.restoreSource()
            folderMorph = makeFolderMorph(index:index,content:saved.content,layout:saved.layout,items:saved.items)
        } else if staleMorph {
            folderMorph?.restoreSource()
            folderMorph = nil
        }
    }
    private func restoreRootPage() {
        guard let saved = retainedRoot else { return }
        endNativeListScroll()
        dragEnteredFolder = false
        folderMorph?.restoreSource(); folderMorph = nil
        let outgoingScroll = scroll
        let outgoingContent = content
        outgoingContent.cancelDeferredFolderPages()
        outgoingScroll.isHidden = true
        if draggingProjection {
            outgoingContent.setPresentationActive(false)
            retiredDragScrolls.append(outgoingScroll)
        } else if browseChange == .none && outgoingScroll.superview === folderForegroundClip {
            // Keep destruction of the outgoing hosting views out of the
            // transaction that hands the last frame back to the grid.
            DispatchQueue.main.async {
                outgoingContent.setPresentationActive(false)
                outgoingScroll.removeFromSuperview()
            }
        } else {
            outgoingContent.setPresentationActive(false)
            outgoingScroll.removeFromSuperview()
        }
        scroll = saved.scroll; content = saved.content; pageLayout = saved.layout; items = saved.items
        retainedRoot = nil
        content.setPresentationActive(true)
        scroll.isHidden = false
    }
    func reclaimIdleMemory(entryPage: Int, retainedArtworkIDs: Set<String>?) {
        endNativeListScroll()
        retiredDragScrolls.forEach { $0.removeFromSuperview() }
        retiredDragScrolls.removeAll()
        parkedBrowseHost.subviews.forEach { $0.removeFromSuperview() }
        if scope == nil { retainedRoot = nil }
        else if let retainedArtworkIDs, var root = retainedRoot {
            var trimmed: [Int: [CGImage]] = [:]
            for index in root.items.indices {
                let item = root.items[index]
                let itemIDs = item.folder ? item.previewIDs : [item.id]
                guard itemIDs.contains(where: { !retainedArtworkIDs.contains($0) }) else { continue }
                let updated = zip(itemIDs, item.artwork).map { id, image in
                    retainedArtworkIDs.contains(id) ? image : ShelfTileContent.placeholder
                }
                root.items[index].artwork = updated
                trimmed[index] = updated
            }
            if !trimmed.isEmpty { root.content.applyArtwork(trimmed) }
            retainedRoot = root
        }
        content.collapseIdlePages(keeping: scope == nil ? entryPage : 0, canvas: self)
        retainedRoot?.content.collapseIdlePages(keeping: entryPage, canvas: self)
    }
    func validDrag(_ info: NSDraggingInfo) -> Bool {
        guard !searching, let id = info.draggingPasteboard.string(forType: Self.dragType), let raw = info.draggingPasteboard.string(forType: Self.nonceType), let nonce = UUID(uuidString: raw) else { return false }
        return dragValid?(id,nonce) == true
    }
    // A CA page settle moves the destination content under a stationary drag.
    // AppKit can issue an exit while the pointer is still inside our viewport.
    func dragExited(_ info: NSDraggingInfo?) {
        guard let info else { clearDrop(); return }
        if activeContentFrame.contains(convert(info.draggingLocation,from:nil)) {
            _ = dragUpdate(info)
            return
        }
        if !dismissFolderIfDragLeftCanvas(info) { clearDrop() }
    }
    @discardableResult private func dismissFolderIfDragLeftCanvas(_ info: NSDraggingInfo?) -> Bool {
        guard folderPresented, dragEnteredFolder, let info, validDrag(info),
              !bounds.contains(convert(info.draggingLocation,from:nil)) else { return false }
        dragBack()
        return true
    }
    func dragBack() { dragEnteredFolder = false; clearDrop(); dragBackAction?() }
    func dragUpdate(_ info: NSDraggingInfo) -> NSDragOperation {
        guard validDrag(info), let source = info.draggingPasteboard.string(forType:Self.dragType) else { clearDrop(); return [] }
        latestDrag = info
        return updateDrop(source:source,point:content.convert(info.draggingLocation,from:nil),time:ProcessInfo.processInfo.systemUptime)
    }
    private func scheduleDropCheck(at deadline: Double?) {
        dropTimer?.invalidate(); dropTimer = nil
        guard let deadline, latestDrag != nil else { return }
        let timer = Timer(timeInterval:max(0, deadline - ProcessInfo.processInfo.systemUptime),repeats:false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let info = self.latestDrag else { return }
                _ = self.dragUpdate(info)
            }
        }
        dropTimer = timer; RunLoop.main.add(timer,forMode:.common)
    }
    /// Same resolver for native motion, dwell deadlines and the final mouse release.
    @discardableResult func updateDrop(source: String, point: NSPoint, time: Double, allowEdgeScroll: Bool = true) -> NSDragOperation {
        dropProposal = nil
        let local = scroll.convert(point,from:content)
        let inside = activeContentFrame.contains(convert(point,from:content))
        if folderPresented && inside {
            dragEnteredFolder = true
            if !closingFolder { finishFolderTailForInput() }
        }
        if allowEdgeScroll {
            let direction = inside ? (local.x < 24 ? -1 : local.x > scroll.bounds.width-24 ? 1 : 0) : 0
            if let step = dragEdge.update(direction:direction,time:time), (0..<pages).contains(targetPage+step) {
                resetDropFeedback()
                // setOffset resolves the new page, synchronously with Reduce Motion.
                // Never resume with the old page's point or replace its new deadline.
                navigate?(targetPage+step)
                return .move
            }
        }
        var deadline = dragEdge.deadline
        defer { if allowEdgeScroll { scheduleDropCheck(at:deadline) } }
        guard inside, abs(offset-Double(targetPage)) <= 0.01, !contentMotionActive else { resetDropFeedback(); return [] }
        let point = dragVisualCenter(source:source,pointer:point)
        let sourceIsFolder = dragSourceIsFolder?(source) == true
        let pageItems = pageLayout.geometry.indices(on:targetPage)
        if acceptedInsertion == nil, let original = pageItems.first(where: { items[$0].id == source }),
           visibleDropFrame(original)?.contains(point) == true {
            resetDropFeedback(); return []
        }
        var hit = pageItems.first {
            items[$0].id != source && visibleDropFrame($0)?.contains(point) == true
        }
        // Gaps resolve to a neighboring insertion boundary, never implicitly to end.
        if hit == nil {
            hit = pageItems.filter { items[$0].id != source }.min {
                guard let a = visibleDropFrame($0), let b = visibleDropFrame($1) else { return false }
                return hypot(point.x-a.midX,point.y-a.midY) < hypot(point.x-b.midX,point.y-b.midY)
            }
        }
        let target = hit.map { items[$0] }
        let attr = hit.flatMap { visibleDropFrame($0) }
        var candidate: String?
        if let target, let frame = attr, !sourceIsFolder, scope == nil {
            let geometry = ShelfTileGeometry(content:target,bounds:frame)
            let art = geometry.visibleArtworkFrame.offsetBy(dx:frame.minX,dy:frame.minY)
            if folderHover.contains(point,in:art,target:target.id) { candidate = target.id }
        }
        folderHover.update(candidate,time:time)
        dropFolderTarget = candidate
        for tile in content.preparedTiles {
            tile.folderTarget = tile.content?.id == candidate
        }
        if let folder = candidate {
            insertionKey = nil; acceptedInsertion = nil
            // Keep the visible preview in place while accepting the folder. The
            // same positions are committed atomically with the folder operation.
            if let plan = spatialPlan { folderPreviewPlan = Dictionary(uniqueKeysWithValues:zip(items.map(\.id),plan)) }
            if target?.folder == true {
                let open = folderHover.openDeadline
                if time >= open {
                    let drag = latestDrag
                    clearDrop()
                    activate?(folder)
                    // Projection clears the root proposal. Folder settlement still needs the drag.
                    if scope == folder { latestDrag = drag }
                    deadline = nil
                    return []
                }
                deadline = min(deadline ?? open, open)
            }
            dropProposal = ShelfDropProposal(source:source,identities:items.map(\.id),scope:scope,page:targetPage,action:.folder(folder))
            return .move
        }
        if browseMode == .categories, !sourceIsFolder {
            // Category members never become Home icons or new folders. Name
            // ordered destinations accept membership without an insertion gap.
            guard let scope else { resetDropFeedback(); return [] }
            if canReorderCategoryScope?(scope) != true {
                resetDropFeedback()
                dropProposal = ShelfDropProposal(source:source,identities:items.map(\.id),scope:scope,page:targetPage,action:.folder(scope))
                return .move
            }
        }
        folderPreviewPlan = nil
        // Holding the opened gap must not repeatedly retarget its displaced
        // neighbor. Crossing into another visible icon center still wins above.
        if let acceptedInsertion, acceptedInsertion.page == targetPage,
           insertionRegion.contains(point) {
            dropProposal = acceptedInsertion
            return .move
        }
        let after = attr.map { point.y >= $0.maxY || (point.y >= $0.minY && point.x >= $0.midX) } ?? true
        let key = "\(scope ?? "root"):\(targetPage):\(target?.id ?? "end"):\(after)"
        let action: ShelfDropAction
        let previousOffsets = reflowOffsets
        calculatingInsertion = true
        defer { calculatingInsertion = false }
        if scope == nil, let sourceIndex = items.firstIndex(where:{$0.id == source}) {
            guard let plan = pageLayout.geometry.grid.inserting(sourceIndex,relativeTo:hit,after:after,onPage:targetPage) else { resetDropFeedback(); return [] }
            spatialPlan = plan
            previewRootPositions(Dictionary(uniqueKeysWithValues:zip(items.map(\.id),plan)),source:source)
            action = .place(plan)
        } else if scope == nil {
            guard !sourceIsFolder else { resetDropFeedback(); return [] }
            let destination: ShelfGrid.Position
            if let hit {
                let q = pageLayout.geometry.grid.placements[hit]
                let slot = q.row*pageLayout.geometry.columns+q.column+(after ? 1 : 0)
                destination = .init(page:targetPage,column:slot%pageLayout.geometry.columns,row:slot/pageLayout.geometry.columns)
            } else { destination = .init(page:targetPage,column:0,row:pageLayout.geometry.rows) }
            guard let positions = rootInsertionPlan?(source,destination) else { resetDropFeedback(); return [] }
            previewRootPositions(positions,source:source)
            action = .extract(destination)
        } else {
            guard !sourceIsFolder else { resetDropFeedback(); return [] }
            let index = hit.map { $0+(after ? 1 : 0) } ?? items.count
            previewInsertion(source:source,index:index)
            action = .insert(index)
        }
        pendingInsertionOffsets = reflowOffsets
        reflowOffsets = previousOffsets
        calculatingInsertion = false
        if insertionKey != key { insertionKey = key; insertionDeadline = time + 0.2 }
        let proposed = ShelfDropProposal(source:source,identities:items.map(\.id),scope:scope,page:targetPage,action:action)
        if time >= insertionDeadline {
            applyReflow(pendingInsertionOffsets)
            acceptedInsertion = proposed
            acceptedInsertionPlan = spatialPlan
            insertionRegion = attr ?? NSRect(x:CGFloat(targetPage)*pageLayout.geometry.width,y:0,width:pageLayout.geometry.width,height:pageLayout.geometry.height)
            var gap: NSRect?
            if case .place(let plan) = action, let i = items.firstIndex(where:{$0.id == source}),
               let frame = pageLayout.frame(at:i) {
                let old = pageLayout.geometry.grid.placements[i], q = plan[i]
                gap = frame.offsetBy(dx:CGFloat(q.page-old.page)*pageLayout.geometry.width+CGFloat(q.column-old.column)*pageLayout.geometry.gridWidth/CGFloat(pageLayout.geometry.columns),dy:CGFloat(q.row-old.row)*pageLayout.geometry.gridHeight/CGFloat(pageLayout.geometry.rows))
            } else if case .insert(let index) = action {
                let old = items.firstIndex(where:{$0.id == source}) ?? items.count
                let slot = max(0,min(items.count-1,index-(old < index ? 1 : 0)))
                gap = pageLayout.frame(at:slot)
            }
            if let gap { insertionRegion = insertionRegion.union(gap) }
            dropProposal = proposed
        } else {
            deadline = min(deadline ?? insertionDeadline, insertionDeadline)
            // An early release keeps the last displayed insertion, never an
            // unseen collision result. With no preview yet it is a no-op.
            spatialPlan = acceptedInsertionPlan
            dropProposal = acceptedInsertion
        }
        return .move
    }
    private func previewRootPositions(_ positions: [String:ShelfGrid.Position], source: String) {
        let cell = NSSize(width:pageLayout.geometry.gridWidth/CGFloat(pageLayout.geometry.columns),height:pageLayout.geometry.gridHeight/CGFloat(pageLayout.geometry.rows))
        var offsets: [String:NSPoint] = [:]
        for (i,item) in items.enumerated() where item.id != source {
            guard let p = positions[item.id], let attr = pageLayout.frame(at:i) else { continue }
            offsets[item.id] = NSPoint(x:CGFloat(p.page)*pageLayout.geometry.width+pageLayout.geometry.horizontalInset+CGFloat(p.column)*cell.width-attr.minX,y:pageLayout.geometry.verticalInset+CGFloat(p.row)*cell.height-attr.minY)
        }
        applyReflow(offsets)
    }
    private func previewInsertion(source: String, index: Int) {
        var order = items.map(\.id)
        let old = order.firstIndex(of:source)
        if let old { order.remove(at:old) }
        let destination = max(0,min(order.count,index-((old ?? Int.max) < index ? 1 : 0)))
        order.insert(source,at:destination)
        let cell = NSSize(width:pageLayout.geometry.gridWidth/CGFloat(pageLayout.geometry.columns),height:pageLayout.geometry.gridHeight/CGFloat(pageLayout.geometry.rows))
        var offsets: [String:NSPoint] = [:]
        for (i,id) in items.map(\.id).enumerated() where id != source {
            guard let new = order.firstIndex(of:id), let attr = pageLayout.frame(at:i) else { continue }
            let x = CGFloat(new/capacity)*pageLayout.geometry.width+pageLayout.geometry.horizontalInset+CGFloat(new%pageLayout.geometry.columns)*cell.width
            let y = pageLayout.geometry.verticalInset+CGFloat(new%capacity/pageLayout.geometry.columns)*cell.height
            offsets[id] = NSPoint(x:x-attr.minX,y:y-attr.minY)
        }
        applyReflow(offsets)
    }
    private func applyReflow(_ offsets: [String:NSPoint]) {
        reflowOffsets = offsets
        guard !calculatingInsertion else { return }
        for item in content.preparedTiles {
            let tile = item
            applyReflow(to:tile)
        }
    }
    func applyReflow(to tile: ShelfTile, animated: Bool = true) {
        guard let id = tile.content?.id, let layer = tile.layer else { return }
        let p = reflowOffsets[id] ?? .zero
        ShelfInteractionMotion.set(layer,"transform",ShelfInteractionMotion.transform(x:p.x,y:p.y),duration:ShelfInteractionMotion.reflowDuration,animated:animated && !ShelfInteractionMotion.reduced)
        tile.visual.setReflow(CGSize(width:p.x,height:p.y),animated:animated && !ShelfInteractionMotion.reduced)
        tile.setDragConcealed(dragOpacity(for:id) == 0)
    }
    private func clearSpatialPreview() {
        spatialPlan = nil
        applyReflow([:])
    }
    private func displayedFrames() -> [String:NSRect] {
        let time = CACurrentMediaTime()
        var result: [String:NSRect] = [:]
        for item in content.preparedTiles {
            let tile = item
            guard let id = tile.content?.id else { continue }
            var frame = convert(tile.frame,from:content)
            let offset = tile.visual.motion.offset(at:time)
            frame.origin.x += offset.width; frame.origin.y += offset.height
            result[id] = frame
        }
        return result
    }
    func startLift(tile: ShelfTile, point: NSPoint) {
        finishLiftImmediately()
        let useGlassLift: Bool
        if #available(macOS 26.0, *), tile.content?.folder == true, rendersLiquidGlass {
            useGlassLift = true
        } else {
            useGlassLift = false
        }
        guard let id = tile.content?.id, let image = tile.snapshotArtwork(dragSurrogate:!useGlassLift) else { return }
        if folderPresented { dragEnteredFolder = true }
        dragLiftID = id; nativeDragTile = tile; liftEnding = false; liftGeneration += 1
        suspendPointerLight()
        liftStartFrame = convert(tile.artworkFrame,from:tile)
        liftBoundsSize = liftStartFrame.size
        let grab = dragGrabOffset ?? CGPoint(x:tile.artworkFrame.midX,y:tile.artworkFrame.midY)
        liftAnchorPoint = CGPoint(x:(grab.x-tile.artworkFrame.minX)/tile.artworkFrame.width,y:(grab.y-tile.artworkFrame.minY)/tile.artworkFrame.height)
        let initialScale: CGFloat = ShelfInteractionMotion.reduced ? 1 : 0.96
        let liftScale: CGFloat = ShelfInteractionMotion.reduced ? 1 : 1.05
        if useGlassLift {
            let carrier = ShelfGlassLiftView(size:liftStartFrame.size,contour:tile.folderContour,
                                             anchorPoint:liftAnchorPoint,pointer:point,artwork:image,scale:window?.backingScaleFactor ?? 2)
            liftOverlay.addSubview(carrier)
            carrier.prepare(at:point,initialScale:initialScale)
            glassLiftView = carrier
            tile.setDragConcealed(true)
            carrier.lift(scale:liftScale,duration:0.16)
        } else {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            liftLayer.removeAllAnimations(); liftLayer.contents = image; liftLayer.contentsGravity = .resizeAspect
            liftRestingShadowLayer.removeAllAnimations(); liftRestingShadowLayer.removeFromSuperlayer()
            liftLayer.bounds = CGRect(origin:.zero,size:liftStartFrame.size)
            liftLayer.anchorPoint = liftAnchorPoint
            liftLayer.position = point; liftLayer.opacity = 1
            liftLayer.transform = CATransform3DMakeScale(initialScale,initialScale,1)
            liftLayer.shadowColor = NSColor.black.cgColor; liftLayer.shadowRadius = 10; liftLayer.shadowOffset = CGSize(width:0,height:5); liftLayer.shadowOpacity = 0
            liftOverlay.layer?.addSublayer(liftLayer); CATransaction.commit()
            tile.setDragConcealed(true)
            ShelfInteractionMotion.set(liftLayer,"transform",ShelfInteractionMotion.transform(scale:liftScale),duration:0.16)
            ShelfInteractionMotion.set(liftLayer,"shadowOpacity",Float(0.28),duration:0.16)
        }
    }
    func moveLift(to point: NSPoint) {
        guard dragLiftID != nil, !liftEnding else { return }
        if let glassLiftView {
            glassLiftView.move(to:point)
        } else {
            ShelfInteractionMotion.set(liftLayer,"position",NSValue(point:point),animated:false)
        }
    }
    private func finishLift() {
        guard let id = dragLiftID else { return }
        liftEnding = true
        content.layoutSubtreeIfNeeded()
        var destination: NSRect?
        var fadesIntoFolder = false
        var targetItem: ShelfTileContent?
        var targetTile: ShelfTile?
        var targetCornerReference: CGFloat?
        for (i,item) in items.enumerated() {
            guard item.id == id || item.previewIDs.contains(id) || item.id == committedFolderTarget, let attr = pageLayout.frame(at:i) else { continue }
            let geometry = ShelfTileGeometry(content:item,bounds:attr)
            var art = geometry.artworkFrame
            if item.id != id, let slot = item.previewIDs.firstIndex(of:id) {
                let last = item.directPreviewCount
                let body = item.size == .small || slot < item.directPreviewCount ? geometry.previewFrame(min(slot,item.size.previewCapacity-1)) : geometry.entrancePreviewFrame(min(slot-last,3))
                art = body.insetBy(dx:-body.width*ShelfIconGeometry.outsetFraction,dy:-body.height*ShelfIconGeometry.outsetFraction)
            }
            if item.id == committedFolderTarget && !item.previewIDs.contains(id) {
                art = art.insetBy(dx:art.width*0.4,dy:art.height*0.4)
                fadesIntoFolder = true
            }
            targetItem = item
            targetTile = content.tile(at:i)
            targetCornerReference = (targetTile?.folderContour ?? geometry.folderContour).shadowReference(in:art.size)
            destination = convert(art.offsetBy(dx:attr.minX,dy:attr.minY),from:content); break
        }
        let end = destination ?? liftStartFrame
        let position = CGPoint(x:end.minX+end.width*liftAnchorPoint.x,y:end.minY+end.height*liftAnchorPoint.y)
        let scaleX = liftBoundsSize.width > 0 ? end.width/liftBoundsSize.width : 1
        let scaleY = liftBoundsSize.height > 0 ? end.height/liftBoundsSize.height : 1
        let generation = liftGeneration
        let returningFolder = !fadesIntoFolder ? (targetItem.flatMap { $0.id == id && $0.folder ? $0 : nil }) : nil
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.liftGeneration == generation else { return }
                self.finishLiftImmediately()
            }
        }
        if let glassLiftView {
            let restingShadow = returningFolder.map { folder in
                (pageLarge:content.usesLargeGlassShadow(for:targetTile),tileLarge:folder.size != .small)
            }
            glassLiftView.settle(to:position,scaleX:scaleX,scaleY:scaleY,duration:0.24,restingShadow:restingShadow)
        } else {
            let duration = ShelfInteractionMotion.reduced ? 0.10 : 0.24
            let timing = CAMediaTimingFunction(controlPoints:0.2,0.8,0.2,1)
            func pin(_ animation: CABasicAnimation, on layer: CALayer, key: String) {
                animation.duration = duration; animation.timingFunction = timing
                animation.fillMode = .forwards; animation.isRemovedOnCompletion = false
                ShelfMotionRate.configure(animation)
                layer.add(animation,forKey:key)
            }
            let oldPosition = liftLayer.presentation()?.position ?? liftLayer.position
            let oldTransform = liftLayer.presentation()?.transform ?? liftLayer.transform
            let targetTransform = CATransform3DMakeScale(scaleX,scaleY,1)
            let oldShadowOpacity = liftLayer.presentation()?.shadowOpacity ?? liftLayer.shadowOpacity
            let oldOpacity = liftLayer.presentation()?.opacity ?? liftLayer.opacity
            let restingOpacity = returningFolder.map { ShelfIconGeometry.shadowOpacity(liquidGlass:false,large:$0.size != .small) }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            liftLayer.position = position
            liftLayer.transform = targetTransform
            liftLayer.shadowOpacity = 0
            if fadesIntoFolder { liftLayer.opacity = 0 }
            if let restingOpacity, let cornerRef = targetCornerReference, ShelfIconGeometry.shadowImage != nil {
                liftRestingShadowLayer.removeAllAnimations()
                ShelfIconGeometry.configureShadow(liftRestingShadowLayer,body:CGRect(origin:.zero,size:liftBoundsSize),cornerReference:cornerRef)
                liftRestingShadowLayer.opacity = restingOpacity
                if liftRestingShadowLayer.superlayer !== liftLayer { liftLayer.addSublayer(liftRestingShadowLayer) }
            } else {
                liftRestingShadowLayer.removeAllAnimations()
                liftRestingShadowLayer.removeFromSuperlayer()
            }
            CATransaction.commit()
            if oldPosition != position {
                let move = CABasicAnimation(keyPath:"position")
                move.fromValue = NSValue(point:oldPosition); move.toValue = NSValue(point:position)
                pin(move,on:liftLayer,key:"shelf-position")
            }
            if !CATransform3DEqualToTransform(oldTransform,targetTransform) {
                let scale = CABasicAnimation(keyPath:"transform")
                scale.fromValue = NSValue(caTransform3D:oldTransform); scale.toValue = NSValue(caTransform3D:targetTransform)
                pin(scale,on:liftLayer,key:"shelf-transform")
            }
            if abs(oldShadowOpacity) > 0.001 {
                let fade = CABasicAnimation(keyPath:"shadowOpacity")
                fade.fromValue = oldShadowOpacity; fade.toValue = Float(0)
                pin(fade,on:liftLayer,key:"shelf-shadowOpacity")
            }
            if fadesIntoFolder, abs(oldOpacity) > 0.001 {
                let fade = CABasicAnimation(keyPath:"opacity")
                fade.fromValue = oldOpacity; fade.toValue = Float(0)
                pin(fade,on:liftLayer,key:"shelf-opacity")
            }
            if let restingOpacity, targetCornerReference != nil, ShelfIconGeometry.shadowImage != nil {
                let fade = CABasicAnimation(keyPath:"opacity")
                fade.fromValue = Float(0); fade.toValue = restingOpacity
                pin(fade,on:liftRestingShadowLayer,key:"shelf-opacity")
            }
        }
        CATransaction.commit()
    }

    func finishLiftImmediately() {
        liftGeneration += 1; dragLiftID = nil; nativeDragTile = nil; liftEnding = false; committedFolderTarget = nil; dragEnteredFolder = false
        content.releaseRetiredInputs()
        // Reveal the real artwork and remove the lift in one render transaction.
        // Fading the tile here leaves a blank frame after the lift disappears.
        CATransaction.begin(); CATransaction.setDisableActions(true)
        content.preparedTiles.forEach { tile in
            tile.setDragConcealed(false,animated:false); tile.visual.feedback(tile:tile,animated:false)
        }
        content.flushOpticalPages()
        content.prepareForDisplay()
        content.displayIfNeeded()
        glassLiftView?.teardown(); glassLiftView = nil
        liftRestingShadowLayer.removeAllAnimations(); liftRestingShadowLayer.removeFromSuperlayer()
        liftLayer.removeAllAnimations(); liftLayer.removeFromSuperlayer()
        retiredDragScrolls.forEach { $0.removeFromSuperview() }; retiredDragScrolls.removeAll()
        CATransaction.commit()
    }
    func drop(_ info: NSDraggingInfo) -> Bool {
        guard validDrag(info), let id = info.draggingPasteboard.string(forType:Self.dragType) else { clearDrop(); return false }
        updateDrop(source:id,point:content.convert(info.draggingLocation,from:nil),time:ProcessInfo.processInfo.systemUptime,allowEdgeScroll:false)
        return commitPreparedDrop(source:id)
    }
    func commitPreparedDrop(source: String) -> Bool {
        guard let proposal = dropProposal, proposal.source == source,
              proposal.identities == items.map(\.id), proposal.scope == scope, proposal.page == targetPage,
              abs(offset-Double(targetPage)) <= 0.01 else { clearDrop(); return false }
        // Consume before invoking the owner; reentrant callbacks cannot apply twice.
        dropProposal = nil
        let result: Bool
        switch proposal.action {
        case .place(let plan):
            guard plan.count == items.count else { clearDrop(); return false }
            result = commitSpatialDrop?(source,Dictionary(uniqueKeysWithValues:zip(proposal.identities,plan)),pageLayout.geometry.columns,pageLayout.geometry.rows) == true
        case .folder(let target):
            result = commitFolderDrop?(source,target,folderPreviewPlan) == true
        case .extract(let position): result = commitRootInsertion?(source,position) == true
        case .insert(let index): result = commitDrop?(source,scope,index,nil) == true
        }
        if !result { clearDrop() }
        else {
            if case .folder(let target) = proposal.action { committedFolderTarget = target }
            dropTimer?.invalidate(); dropTimer = nil; latestDrag = nil
        }
        return result
    }
    private func resetDropFeedback() {
        insertionKey = nil; acceptedInsertion = nil; acceptedInsertionPlan = nil; folderPreviewPlan = nil
        dropProposal = nil; folderHover = ShelfFolderHover(); dropFolderTarget = nil
        calculatingInsertion = false
        clearSpatialPreview()
        content.preparedTiles.forEach {
            $0.folderTarget = false
        }
    }
    func clearDrop() {
        dropTimer?.invalidate(); dropTimer = nil; latestDrag = nil; dragEdge = ShelfDragEdge()
        resetDropFeedback()
    }
}

@MainActor final class ShelfBrowseScene {
    var mode: ShelfBrowseMode
    var page: Int
    var pages: Int
    var stage: ShelfBrowseStage
    var scroll: ShelfScrollView
    var content: ShelfContentSurface
    var pageLayout: ShelfPageLayout
    var items: [ShelfTileContent]
    var rootPositions: [String:ShelfGrid.Position]
    var selected: String?
    var listScrollY: CGFloat
    var categorySize: ShelfFolderSize
    var categoryAnchorsGrid: (columns:Int,rows:Int)?
    var projection: ShelfContentProjection
    var availableLetters: Set<String>
    var revision: UInt64
    var canvasSize: CGSize
    var alignedWithPage: Bool {
        mode == .list || abs(scroll.contentView.bounds.minX-CGFloat(page)*pageLayout.geometry.width) <= 0.5
    }
    init(mode:ShelfBrowseMode,page:Int,pages:Int,stage:ShelfBrowseStage,scroll:ShelfScrollView,content:ShelfContentSurface,
         pageLayout:ShelfPageLayout,items:[ShelfTileContent],rootPositions:[String:ShelfGrid.Position],
         selected:String?,listScrollY:CGFloat,categorySize:ShelfFolderSize,
         categoryAnchorsGrid:(columns:Int,rows:Int)?,projection:ShelfContentProjection,
         availableLetters:Set<String>,revision:UInt64,canvasSize:CGSize) {
        self.mode = mode; self.page = page; self.pages = pages; self.stage = stage; self.scroll = scroll; self.content = content
        self.pageLayout = pageLayout; self.items = items; self.rootPositions = rootPositions
        self.selected = selected; self.listScrollY = listScrollY; self.categorySize = categorySize
        self.categoryAnchorsGrid = categoryAnchorsGrid; self.projection = projection
        self.availableLetters = availableLetters; self.revision = revision; self.canvasSize = canvasSize
    }
}
