import AppKit
import TaskbarCore

struct ShelfTileContent {
    let id: String
    let name: String
    let detail: String
    let folder: Bool
    let available: Bool
    var artwork: [CGImage] = []
    var size: ShelfFolderSize = .small
    var previewIDs: [String] = []
    var presentation: ShelfTilePresentation = .grid
    var category = false
    // Categories use the last full-size slot too, until there are more apps
    // than fit. Custom folders keep their dedicated entrance unchanged.
    var directPreviewCount: Int {
        let capacity = size.rawValue*size.rawValue
        return category && previewIDs.count <= capacity ? previewIDs.count : capacity-1
    }
    // Preserve artwork positions even before decoding or when an app is unavailable.
    static let placeholder: CGImage = CGContext(data: nil,width: 1,height: 1,bitsPerComponent: 8,bytesPerRow: 4,space: CGColorSpaceCreateDeviceRGB(),bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
}

final class ShelfSearchEditor: NSTextView {
    var revealsCaret = false { didSet { needsDisplay = true } }
    override func keyDown(with event: NSEvent) {
        revealsCaret = true
        super.keyDown(with: event)
    }
    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        revealsCaret = true
        super.insertText(insertString,replacementRange: replacementRange)
    }
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        revealsCaret = true
        super.setMarkedText(string,selectedRange: selectedRange,replacementRange: replacementRange)
    }
    override func mouseDown(with event: NSEvent) {
        revealsCaret = true
        super.mouseDown(with: event)
    }
    override var shouldDrawInsertionPoint: Bool { revealsCaret && super.shouldDrawInsertionPoint }
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        if revealsCaret { super.drawInsertionPoint(in: rect,color: color,turnedOn: flag) }
    }
}

/// A borderless search field's editor otherwise occupies the whole control on
/// macOS 27. Keep editing in its public search-text bounds; rendering stays native.
final class ShelfNativeSearchCell: NSSearchFieldCell {
    private func editingFrame(_ rect: NSRect, in view: NSView) -> NSRect {
        guard !isBezeled, let search = view as? NSSearchField else { return rect }
        return search.searchTextBounds
    }
    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame:editingFrame(rect,in:controlView),in:controlView,editor:textObj,delegate:delegate,start:selStart,length:selLength)
    }
    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame:editingFrame(rect,in:controlView),in:controlView,editor:textObj,delegate:delegate,event:event)
    }
}

final class ShelfSearchField: NSSearchField {
    override class var cellClass: AnyClass? {
        get { ShelfNativeSearchCell.self }
        set {}
    }
    let editor = ShelfSearchEditor()
    override var searchTextBounds: NSRect {
        guard !isBezeled else { return super.searchTextBounds }
        let native = super.searchTextBounds
        let left = max(native.minX,searchButtonBounds.maxX+4)
        let right = min(native.maxX,cancelButtonBounds.minX-4)
        return NSRect(x:left,y:native.minY,width:max(1,right-left),height:native.height)
    }
    override func accessibilityPerformPress() -> Bool {
        editor.revealsCaret = true
        guard window?.makeFirstResponder(self) == true else { return false }
        return true
    }
    override func mouseDown(with event: NSEvent) {
        editor.revealsCaret = true
        super.mouseDown(with: event)
    }
    override func becomeFirstResponder() -> Bool {
        if let direction = window?.keyViewSelectionDirection, direction != .directSelection { editor.revealsCaret = true }
        return super.becomeFirstResponder()
    }
}

final class ShelfPanel: NSPanel {
    var prefersActiveGlass: Bool {
        let host = (contentView as? ShelfGenieSurface)?.revealHost ?? contentView as? ShelfRevealHost
        return host?.canvas.usesLiquidGlass == true
    }
    private weak var pointerTile: ShelfTile?
    override func sendEvent(_ event: NSEvent) {
        // NSCollectionView can retarget a custom cell's mouse events to its section
        // after horizontal scrolling. Our tiles own click/drag behavior, so keep
        // the complete pointer sequence on the tile selected by our layout.
        if event.type == .leftMouseDown {
            pointerTile = nil
            if let host = (contentView as? ShelfGenieSurface)?.revealHost ?? contentView as? ShelfRevealHost {
                host.canvas.beforePointerHit?()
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
    override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
        if let search = object as? ShelfSearchField {
            search.editor.isFieldEditor = true
            return search.editor
        }
        return super.fieldEditor(createFlag,for: object)
    }
}

final class ShelfPageLayout: NSCollectionViewLayout {
    var verticalList = false
    var width: CGFloat = 712 { didSet { if oldValue != width { listFrames = nil } } }
    var height: CGFloat = 404
    var horizontalInset: CGFloat = 0
    var gridWidth: CGFloat { max(1,width-2*horizontalInset) }
    var columns = 7 { didSet { if oldValue != columns { packing = nil } } }
    var rows = 4 { didSet { if oldValue != rows { packing = nil } } }
    var preparedPageRange: ClosedRange<Int>?
    var count = 0 { didSet { if oldValue != count { packing = nil; listFrames = nil } } }
    var spans: [Int] = [] { didSet { if oldValue != spans { packing = nil } } }
    var listHeaders: [Int] = [] { didSet { if oldValue != listHeaders { listFrames = nil } } }
    var listColumns: Int { width >= 900 ? 2 : 1 }
    static func listBodyWidth(_ width: CGFloat) -> CGFloat { max(1,min(width >= 900 ? 960 : 680,width-144)) }
    var listBodyWidth: CGFloat { Self.listBodyWidth(width) }
    private var listFrames: [NSRect]?
    private var listContentHeight: CGFloat = 0
    private func prepareList() -> [NSRect] {
        if let listFrames { return listFrames }
        let headers = Set(listHeaders), columns = listColumns
        let body = listBodyWidth, x = (width-body)/2, gap: CGFloat = 36
        let cell = (body-CGFloat(columns-1)*gap)/CGFloat(columns)
        var frames: [NSRect] = []; var y: CGFloat = 12; var column = 0
        for index in 0..<count {
            if headers.contains(index) {
                if column != 0 { y += 50; column = 0 }
                if index > 0 { y += 12 }
                frames.append(NSRect(x:x,y:y,width:body,height:34)); y += 34
            } else {
                frames.append(NSRect(x:x+CGFloat(column)*(cell+gap),y:y,width:cell,height:50))
                column += 1
                if column == columns { column = 0; y += 50 }
            }
        }
        if column != 0 { y += 50 }
        listContentHeight = count == 0 ? 0 : y+16; listFrames = frames; return frames
    }
    func listHeader(at y: CGFloat) -> Int? {
        let frames = prepareList()
        return listHeaders.last { frames.indices.contains($0) && frames[$0].minY <= max(12,y+1) }
    }
    private var packing: ShelfGrid?
    var anchors: [ShelfGrid.Position?] = [] { didSet { if oldValue != anchors { packing = nil } } }
    var grid: ShelfGrid {
        if let packing { return packing }
        let value = ShelfGrid(spans: (0..<count).map { spans.indices.contains($0) ? spans[$0] : 1 },columns: columns,rows: rows,anchors: anchors)
        packing = value; return value
    }
    func slot(for index: Int) -> Int {
        guard grid.placements.indices.contains(index) else { return 0 }
        let p = grid.placements[index]; return p.page*capacity+p.row*columns+p.column
    }
    func page(for index: Int) -> Int { if verticalList { return 0 }; return grid.placements.indices.contains(index) ? grid.placements[index].page : 0 }
    func indices(on page: Int) -> [Int] { verticalList ? (page == 0 ? Array(0..<count) : []) : grid.indices(on: page) }
    func closestItem(on page: Int, to index: Int) -> Int? {
        let slot = slot(for: index)%capacity
        return indices(on: page).min { abs(self.slot(for: $0)%capacity-slot) < abs(self.slot(for: $1)%capacity-slot) }
    }
    var capacity: Int { max(1,columns*rows) }
    var pageCount: Int { verticalList ? 1 : grid.pageCount }
    override var collectionViewContentSize: NSSize {
        if verticalList { _ = prepareList(); return NSSize(width:width,height:max(height,listContentHeight)) }
        return NSSize(width:width*CGFloat(pageCount),height:height)
    }
    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        if verticalList {
            guard (0..<count).contains(indexPath.item) else { return nil }
            let attr = NSCollectionViewLayoutAttributes(forItemWith:indexPath)
            attr.frame = prepareList()[indexPath.item]
            return attr
        }
        guard grid.placements.indices.contains(indexPath.item) else { return nil }
        let p = grid.placements[indexPath.item]
        let attr = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attr.frame = NSRect(x: CGFloat(p.page)*width+horizontalInset+CGFloat(p.column)*gridWidth/CGFloat(max(1,columns)),y: CGFloat(p.row)*height/CGFloat(max(1,rows)),width: CGFloat(p.span)*gridWidth/CGFloat(max(1,columns)),height: CGFloat(p.span)*height/CGFloat(max(1,rows)))
        return attr
    }
    func neighbor(of index: Int, key: UInt16) -> Int {
        guard let frame = layoutAttributesForItem(at: IndexPath(item: index,section: 0))?.frame else { return index }
        let horizontal = key == 123 || key == 124, forward = key == 124 || key == 125
        let candidates = indices(on: page(for: index)).filter { $0 != index && (!verticalList || !listHeaders.contains($0)) }
        return candidates.compactMap { other -> (Int,CGFloat)? in
            guard let rect = layoutAttributesForItem(at: IndexPath(item: other,section: 0))?.frame else { return nil }
            let delta = horizontal ? rect.midX-frame.midX : rect.midY-frame.midY
            guard forward ? delta > 1 : delta < -1 else { return nil }
            let cross = horizontal ? abs(rect.midY-frame.midY) : abs(rect.midX-frame.midX)
            return (other,abs(delta)+cross*3)
        }.min { $0.1 < $1.1 }?.0 ?? max(0,min(count-1,index+(forward ? 1 : -1)))
    }
    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard count > 0, width > 0 else { return [] }
        if verticalList {
            let visible = collectionView?.enclosingScrollView?.documentVisibleRect ?? rect
            let frames = prepareList(), lower = visible.minY-50, upper = visible.maxY+50
            // Frames have monotonic vertical extents even when two cells share a row.
            var low = 0, high = frames.count
            while low < high {
                let middle = (low+high)/2
                if frames[middle].maxY < lower { low = middle+1 } else { high = middle }
            }
            var end = low
            while end < frames.count && frames[end].minY <= upper { end += 1 }
            return (low..<end).compactMap { layoutAttributesForItem(at:IndexPath(item:$0,section:0)) }
        }
        let visible = collectionView?.enclosingScrollView?.documentVisibleRect ?? rect
        let center = max(0,min(pageCount-1,Int((visible.minX/width).rounded())))
        return (preparedPageRange ?? (max(0,center-1)...min(pageCount-1,center+1))).flatMap { indices(on: $0) }
            .compactMap { layoutAttributesForItem(at: IndexPath(item: $0,section: 0)) }
    }
    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool { verticalList }
}

final class ShelfScrollView: NSScrollView {
    private let listEdgeMask = CAGradientLayer()
    func updateListEdges() {
        guard let canvas, canvas.scroll === self, canvas.verticalList else {
            layer?.mask = nil; return
        }
        let maximum = max(0,canvas.collection.bounds.height-contentView.bounds.height)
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
        if canvas?.verticalList == true {
            canvas?.beginListScrolling()
            super.scrollWheel(with:event)
            canvas?.verticalScrolled()
        } else { canvas?.wheel(event) }
    }
    override func reflectScrolledClipView(_ clipView:NSClipView) {
        super.reflectScrolledClipView(clipView)
        if canvas?.scroll === self { canvas?.verticalScrolled() }
    }
}

final class ShelfCollection: NSCollectionView {
    weak var canvas: ShelfCanvas?
    override var visibleRect: NSRect {
        if let canvas, canvas.collection === self, let pages = canvas.pageLayout.preparedPageRange {
            let layout = canvas.pageLayout
            return NSRect(x:CGFloat(pages.lowerBound)*layout.width,y:0,
                          width:CGFloat(pages.count)*layout.width,height:layout.height)
        }
        return super.visibleRect
    }
    override func layout() {
        super.layout()
        // Reloading a projection can reset the clip origin after navigation was
        // restored. Reapply the current offset only after AppKit lays out cells.
        guard let canvas, canvas.collection === self else { return }
        canvas.setOffset(canvas.offset)
    }
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) {
        if canvas?.editingApps == true { canvas?.setEditingApps(false); return }
        super.mouseDown(with: event)
    }
    override func rightMouseDown(with event: NSEvent) { canvas?.rightMouseDown(with:event) }
    override func keyDown(with event: NSEvent) { if canvas?.key(event) != true { super.keyDown(with: event) } }
    override func scrollWheel(with event: NSEvent) { if canvas?.verticalList == true { enclosingScrollView?.scrollWheel(with:event) } else { canvas?.wheel(event) } }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { canvas?.dragUpdate(sender) ?? [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { canvas?.dragUpdate(sender) ?? [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { canvas?.dragExited(sender) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { canvas?.validDrag(sender) == true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { { _ = canvas?.dragUpdate(sender); return canvas?.drop(sender) == true }() }
}

// The real root scroll view stays mounted here through folder transitions.
final class ShelfRootBackdrop: NSView {
    var interactive = true
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { interactive ? super.hitTest(point) : nil }
}

/// AppKit owns the canvas backing layer's sublayer order. Give drag artwork a
/// dedicated view so collection reloads and scope changes cannot cover/remove it.
final class ShelfDragOverlay: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class ShelfPageDot: NSButton {
    var current = false { didSet { if oldValue != current { needsDisplay = true } } }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(current ? 0.72 : isHighlighted ? 0.45 : 0.22).setFill()
        NSBezierPath(ovalIn: NSRect(x: bounds.midX-3,y: bounds.midY-3,width: 6,height: 6)).fill()
        if window?.firstResponder === self {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 2,dy: 5)); ring.lineWidth = 1; ring.stroke()
        }
    }
}

final class ShelfTile: NSView {
    weak var canvas: ShelfCanvas?
    var content: ShelfTileContent?
    var chosen = false { didSet { if oldValue != chosen { setAccessibilitySelected(chosen); needsDisplay = true } } }
    var folderCandidate = false { didSet { if oldValue != folderCandidate { needsDisplay = true } } }
    var folderTarget = false { didSet { if oldValue != folderTarget { visual.feedback(tile:self) } } }
    var pressed = false { didSet { if oldValue != pressed { visual.feedback(tile:self); needsDisplay = true; canvas?.listSelection.update() } } }
    let removeButton = ShelfRemoveButton(frame: .zero)
    private var pageAccessible = true
    func setPageAccessible(_ visible: Bool) {
        pageAccessible = visible
        setAccessibilityElement(visible)
        setAccessibilityHidden(!visible)
        updateRemovalAccessibility()
    }
    private func updateRemovalAccessibility() {
        let visible = pageAccessible && !removeButton.isHidden
        removeButton.setAccessibilityElement(visible)
        removeButton.setAccessibilityHidden(!visible)
    }
    private var longPress: Timer?
    private var enteredEditing = false
    func cancelLongPress() { longPress?.invalidate(); longPress = nil }
    @objc private func removeApplication() {
        guard canvas?.editingApps == true, let id = content?.id else { return }
        canvas?.removeApp?(id)
    }
    func updateRemovalControl() {
        ShelfEditingMotion.update(editingMotionLayer,id:content?.id ?? "",active:canvas?.editingApps == true && !dragConcealed && content?.presentation != .letterHeader && content?.presentation != .letterChoice)
        let kind = content.flatMap { $0.folder || $0.presentation == .letterHeader || $0.presentation == .letterChoice ? nil : canvas?.removalKind?($0.id) }
        removeButton.isHidden = canvas?.editingApps != true || kind == nil || kind == .protected
        updateRemovalAccessibility()
        removeButton.kind = kind ?? .ordinary
        removeButton.renderingMode = canvas?.rendersLiquidGlass == true ? .liquidGlass : .normal
        removeButton.toolTip = kind == .storeReceipt ? "Move to Trash" : "Move to Trash — support files may remain"
        removeButton.setAccessibilityIdentifier("shelf-remove-" + (content?.id ?? ""))
        let art = visibleArtworkFrame
        removeButton.frame = content?.presentation == .list ? NSRect(x:bounds.width-36,y:(bounds.height-24)/2,width:24,height:24) : NSRect(x: max(0,art.minX-9),y: max(0,art.minY-9),width: 24,height: 24)
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            cancelLongPress()
            ShelfEditingMotion.update(editingMotionLayer,id:"",active:false,animated:false)
        }
        super.viewWillMove(toWindow: newWindow)
    }
    private var origin: NSPoint?
    private var dragStarted = false
    private(set) var pressedID: String?
    private let artworkHost = ShelfArtworkHost()
    var editingMotionLayer: CALayer { artworkHost.layer! }
    private(set) var folderMaterial: FolderGlassSurface?
    let visual = ShelfTileVisual()
    let folderShadow = CALayer()
    private var visualSize = NSSize.zero
    private var dragConcealed = false
    private var folderMorphConcealed = false
    var morphArtworkHidden: Bool { artworkHost.isHidden }
    func setFolderMorphConcealed(_ hidden: Bool) {
        folderMorphConcealed = hidden
        // The root name belongs to the retreating Home page. Only its artwork
        // is replaced by the morph; hiding the whole tile makes the name pop in.
        artworkHost.isHidden = hidden
        alphaValue = canvas?.dragOpacity(for:content?.id ?? "") ?? 1
    }
    func setMorphArtworkHidden(_ hidden: Bool) { artworkHost.isHidden = hidden }
    var captionFrame: NSRect {
        NSRect(x:4,y:labelY,width:bounds.width-8,height:max(14,min(34,bounds.height-labelY)))
    }
    private func drawCaption(in rect: NSRect) {
        guard let item = content else { return }
        let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center; paragraph.lineBreakMode = .byTruncatingTail
        (item.name as NSString).draw(with:rect,options:[.usesLineFragmentOrigin,.truncatesLastVisibleLine],attributes:[.font:NSFont.systemFont(ofSize:12),.foregroundColor:item.available || item.folder ? NSColor.labelColor : NSColor.secondaryLabelColor,.paragraphStyle:paragraph])
    }
    func captionImage(scale: CGFloat) -> CGImage? {
        let size = captionFrame.size
        guard let context = CGContext(data:nil,width:Int(ceil(size.width*scale)),height:Int(ceil(size.height*scale)),bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x:scale,y:scale); context.translateBy(x:0,y:size.height); context.scaleBy(x:1,y:-1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext:context,flipped:true)
        effectiveAppearance.performAsCurrentDrawingAppearance { drawCaption(in:NSRect(origin:.zero,size:size)) }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
    override var isFlipped: Bool { true }
    override var allowsVibrancy: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override init(frame: NSRect) {
        super.init(frame: frame); wantsLayer = true
        artworkHost.wantsLayer = true; artworkHost.clipsToBounds = false
        addSubview(artworkHost); editingMotionLayer.addSublayer(folderShadow); editingMotionLayer.addSublayer(visual.root)
        visual.root.zPosition = 1
        setAccessibilityElement(true); setAccessibilityRole(.button)
        removeButton.isHidden = true; removeButton.target = self; removeButton.action = #selector(removeApplication); addSubview(removeButton)
    }
    required init?(coder: NSCoder) { fatalError() }
    private var cellSize: NSSize {
        let span = CGFloat(content?.folder == true ? content!.size.span : 1)
        return NSSize(width: bounds.width/span,height: bounds.height/span)
    }
    var appArtworkFrame: NSRect {
        if content?.presentation == .list { return NSRect(x:8,y:(bounds.height-40)/2,width:40,height:40) }
        return Self.gridArtworkFrame(cellSize,category:false)
    }
    static func gridArtworkFrame(_ size:NSSize,category:Bool) -> NSRect {
        let side = category ? max(1,min(size.width-24,size.height-32)) : max(1,min(94,size.width-12,size.height-28))
        return NSRect(x:(size.width-side)/2,y:category ? 4 : 5,width:side,height:side)
    }
    var artworkFrame: NSRect {
        if content?.category == true {
            return Self.gridArtworkFrame(bounds.size,category:true)
        }
        let app = appArtworkFrame
        guard content?.folder == true else { return app }
        // Match the workspace icon's opaque body, then extend straight edges
        // by one cell pitch for a 2 × 2 folder.
        var body = ShelfIconGeometry.body(in:app)
        let span = CGFloat(content!.size.span-1)
        body.size.width += cellSize.width*span; body.size.height += cellSize.height*span
        return body
    }
    var visibleArtworkFrame: NSRect {
        content?.folder == true ? artworkFrame : ShelfIconGeometry.body(in:artworkFrame)
    }
    var labelY: CGFloat { content?.category == true ? artworkFrame.maxY+6 : appArtworkFrame.maxY+4+cellSize.height*CGFloat((content?.folder == true ? content!.size.span : 1)-1) }
    func previewFrame(_ index: Int) -> NSRect {
        let art = artworkFrame
        let small = content?.size == .small
        let previewCount = max(content?.previewIDs.count ?? 0,content?.artwork.count ?? 0)
        let dimension = small && previewCount > 1 ? min(3,Int(ceil(sqrt(Double(previewCount))))) : 3
        let n = CGFloat(small ? dimension : (content?.size.rawValue ?? 2))
        // Large folders share the surrounding icons' corner scale. Anchor
        // their inner margin to that scale too, rather than to the whole card.
        let inset = small ? min(art.width,art.height)*0.15 : folderCornerReferenceSize*0.18
        let gap = min(art.width,art.height)*(small ? 0.07 : 0.055)
        let width = (art.width-2*inset-(n-1)*gap)/n, height = (art.height-2*inset-(n-1)*gap)/n
        let side = min(width,height)
        return NSRect(x: art.minX+inset+CGFloat(index%Int(n))*(width+gap)+(width-side)/2,y: art.minY+inset+CGFloat(index/Int(n))*(height+gap)+(height-side)/2,width: side,height: side)
    }
    func entrancePreviewFrame(_ index: Int) -> NSRect {
        let more = previewFrame((content?.size.rawValue ?? 2)*(content?.size.rawValue ?? 2)-1)
        let gap = more.width*0.08, side = (more.width-gap)/2
        return NSRect(x:more.minX+CGFloat(index%2)*(side+gap),y:more.minY+CGFloat(index/2)*(side+gap),width:side,height:side)
    }
    func containsEditingTarget(_ point: NSPoint) -> Bool {
        guard content?.presentation == .grid else { return bounds.contains(point) }
        let width = min(bounds.width-8,((content?.name ?? "") as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:12)]).width+8)
        let label = NSRect(x:(bounds.width-width)/2,y:labelY,width:width,height:min(34,max(14,bounds.height-labelY)))
        return visibleArtworkFrame.contains(point) || label.contains(point)
    }
    var listSelectionFrame: NSRect {
        let nameWidth = ((content?.name ?? "") as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:15)]).width
        let displayedWidth = min(max(0,bounds.width-100),ceil(nameWidth))
        return NSRect(x:2,y:3,width:min(bounds.width-4,62+displayedWidth+12-2),height:bounds.height-6)
    }
    func target(at point: NSPoint) -> String? {
        guard let item = content else { return nil }
        if item.folder && item.size != .small && canvas?.editingApps != true {
            for index in 0..<min(item.previewIDs.count,item.directPreviewCount) where previewFrame(index).contains(point) { return item.previewIDs[index] }
        }
        return item.id
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let item = content else { return }
        if item.presentation != .grid {
            let letter = item.presentation == .letterHeader || item.presentation == .letterChoice
            let choice = item.presentation == .letterChoice
            if (choice || (chosen && canvas?.keyboardFocusVisible == true) || pressed) && !(item.presentation == .list && canvas?.rendersLiquidGlass == true) {
                NSColor.labelColor.withAlphaComponent(pressed ? 0.13 : 0.055).setFill()
                NSBezierPath(roundedRect:item.presentation == .list ? listSelectionFrame : bounds.insetBy(dx:choice ? 8 : 2,dy:choice ? 8 : 3),xRadius:14,yRadius:14).fill()
            }
            let font = NSFont.systemFont(ofSize:choice ? 28 : 15,weight:letter ? .medium : .regular)
            let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingTail; style.alignment = choice ? .center : .left
            let rect = choice ? NSRect(x:8,y:(bounds.height-36)/2,width:bounds.width-16,height:36) : NSRect(x:letter ? 8 : 62,y:(bounds.height-20)/2,width:bounds.width-(letter ? 16 : 100),height:20)
            (item.name as NSString).draw(in:rect,withAttributes:[.font:font,.foregroundColor:item.available ? (letter && !choice ? NSColor.secondaryLabelColor : NSColor.labelColor) : NSColor.tertiaryLabelColor,.paragraphStyle:style])
            return
        }
        let art = artworkFrame
        if chosen && canvas?.keyboardFocusVisible == true && !folderMorphConcealed {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let ring = NSBezierPath(roundedRect: art.insetBy(dx: -2,dy: -2),xRadius: 15,yRadius: 15)
            ring.lineWidth = 1.5; ring.stroke()
        }
        drawCaption(in:captionFrame)
    }
    override func layout() {
        super.layout()
        if visualSize != bounds.size { rebuildVisual() }
        updateRemovalControl()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); rebuildVisual() }
    func rebuildVisual(animatePreviewLayout: Bool = false) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        artworkHost.frame = bounds
        editingMotionLayer.bounds = bounds
        let pivot = visibleArtworkFrame
        editingMotionLayer.anchorPoint = CGPoint(x:pivot.midX/max(1,bounds.width),y:pivot.midY/max(1,bounds.height))
        editingMotionLayer.position = CGPoint(x:pivot.midX,y:pivot.midY)
        CATransaction.commit()
        visualSize = bounds.size; visual.configure(tile:self,animatePreviewLayout:animatePreviewLayout); visual.feedback(tile:self,animated:false)
        updateRemovalControl()
    }
    func updateFolderMaterial() {
        folderShadow.isHidden = content?.folder != true && !folderTarget
        if !folderShadow.isHidden {
            ShelfIconGeometry.configureShadow(folderShadow,body:visibleArtworkFrame,cornerReference:folderCornerReferenceSize)
            folderShadow.opacity = ShelfIconGeometry.shadowOpacity(liquidGlass:canvas?.rendersLiquidGlass == true,large:content?.size != .small)
        }
        let visible = canvas?.rendersLiquidGlass == true && (content?.folder == true || folderTarget)
        guard visible else { folderMaterial?.removeFromSuperview(); folderMaterial = nil; return }
        if folderMaterial == nil {
            let surface = FolderGlassSurface()
            surface.setAccessibilityElement(false)
            artworkHost.addSubview(surface); folderMaterial = surface
        }
        guard let surface = folderMaterial else { return }
        surface.frame = visibleArtworkFrame
        surface.configure(cornerReferenceSize:folderCornerReferenceSize)
    }
    func setDragConcealed(_ hidden: Bool, animated: Bool = true) {
        ShelfEditingMotion.update(editingMotionLayer,id:content?.id ?? "",active:canvas?.editingApps == true && !hidden,animated:!hidden)
        if !animated { layer?.removeAnimation(forKey:"shelf-caption") }
        guard hidden != dragConcealed else { return }
        dragConcealed = hidden
        let old = layer?.presentation()?.opacity ?? Float(alphaValue)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        visual.root.opacity = hidden ? 0 : 1
        alphaValue = hidden ? 0 : 1
        CATransaction.commit()
        if animated, let layer {
            let fade = CABasicAnimation(keyPath:"opacity"); fade.fromValue = old; fade.toValue = hidden ? Float(0) : Float(1)
            fade.duration = 0.10; fade.timingFunction = CAMediaTimingFunction(name:.easeOut)
            layer.add(fade,forKey:"shelf-caption")
        } else { layer?.removeAnimation(forKey:"shelf-caption") }
    }
    func snapshotArtwork() -> CGImage? {
        rebuildVisual()
        let art = artworkFrame, scale = window?.backingScaleFactor ?? 2
        guard let c = CGContext(data:nil,width:Int(ceil(art.width*scale)),height:Int(ceil(art.height*scale)),bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Layer contents inherit AppKit's orientation only after the artwork
        // host is attached to a window. Normalize that flipped render into an
        // upright bitmap before handing it to the drag overlay's contents.
        if visual.root.contentsAreFlipped() {
            c.translateBy(x:0,y:CGFloat(c.height))
            c.scaleBy(x:scale,y:-scale)
        } else {
            c.scaleBy(x:scale,y:scale)
        }
        c.translateBy(x:-art.minX,y:-art.minY)
        // Native Glass lives outside visual.root and cannot render into a
        // bitmap. Give its drag surrogate the same folder silhouette before
        // drawing the icon layers; never modify the live material or plate.
        if content?.folder == true, visual.plate.opacity == 0, let outline = visual.plate.path {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                c.addPath(outline)
                c.setFillColor(visual.plate.fillColor ?? NSColor.controlBackgroundColor.cgColor); c.fillPath()
                c.addPath(outline)
                c.setStrokeColor(visual.plate.strokeColor ?? NSColor.separatorColor.cgColor)
                c.setLineWidth(max(1/scale,visual.plate.lineWidth)); c.strokePath()
            }
        }
        visual.root.render(in:c); return c.makeImage()
    }
    var folderCornerReferenceSize: CGFloat {
        appArtworkFrame.width*ShelfIconGeometry.bodyFraction*(content?.size == .small ? 1 : 1.1)
    }
    func folderOutline(in rect: NSRect) -> CGPath {
        TemplateCapsule.path(in:rect,cornerReferenceSize:folderCornerReferenceSize)
    }
    func configure(_ value: ShelfTileContent, canvas: ShelfCanvas) {
        if content?.id != value.id {
            cancelLongPress()
            ShelfEditingMotion.update(editingMotionLayer,id:"",active:false,animated:false)
        }
        self.canvas = canvas
        isHidden = false
        setDragConcealed(canvas.dragOpacity(for:value.id) == 0,animated:false)
        alphaValue = canvas.dragOpacity(for:value.id)
        artworkHost.isHidden = folderMorphConcealed
        if alphaValue < 1 { canvas.trackDimmedTile(self) }
        folderCandidate = canvas.dropFolderCandidate == value.id
        folderTarget = canvas.dropFolderTarget == value.id
        if let old = content, old.id == value.id, old.name == value.name, old.detail == value.detail, old.available == value.available, old.presentation == value.presentation, old.category == value.category, old.size == value.size, old.previewIDs == value.previewIDs,
           old.artwork.count == value.artwork.count, zip(old.artwork,value.artwork).allSatisfy({ $0 === $1 }) { self.canvas = canvas; updateRemovalControl(); return }
        let reused = content?.id != value.id
        pressed = false; content = value; self.canvas = canvas
        if reused { canvas.applyReflow(to:self,animated:false) }
        setAccessibilityIdentifier("shelf-item-"+value.id)
        setAccessibilityLabel(value.name)
        setAccessibilityEnabled(value.available || value.folder)
        setAccessibilityHelp(value.detail + (canvas.searching ? ". Organization is available in the context menu; search result dragging is disabled." : ""))
        toolTip = value.name + (value.available || value.folder ? "" : " — Unavailable")
        rebuildVisual(animatePreviewLayout:canvas.animatingCategoryDensity); updateRemovalControl(); needsDisplay = true
    }
    func applyArtwork(_ images: [CGImage]) {
        guard let old = content else { return }
        guard old.artwork.count != images.count || !zip(old.artwork,images).allSatisfy({ $0 === $1 }) else { return }
        content?.artwork = images; rebuildVisual(); needsDisplay = true
    }
    override func accessibilityPerformPress() -> Bool {
        guard content?.available != false, canvas?.contentMotionActive != true, let id = content?.id else { return false }; canvas?.activate?(id); return true
    }
    override func accessibilityPerformShowMenu() -> Bool {
        guard let id = content?.id, let menu = canvas?.contextMenuForItem?(id) else { return false }
        menu.popUp(positioning: nil,at: NSPoint(x: 0,y: bounds.maxY),in: self); return true
    }
    override func mouseDown(with event: NSEvent) {
        guard content?.available != false, canvas?.contentMotionActive != true, let id = target(at: convert(event.locationInWindow,from: nil)) else { return }
        cancelLongPress(); enteredEditing = false
        pressedID = id
        origin = event.locationInWindow; dragStarted = false; pressed = true
        canvas?.keyboardFocusVisible = false
        canvas?.arm(id); window?.makeFirstResponder(canvas?.collection)
        guard canvas?.editingApps == false, content?.presentation != .letterHeader, content?.presentation != .letterChoice else { return }
        let timer = Timer(timeInterval: 0.6,repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.origin != nil, !self.dragStarted, self.window?.isVisible == true,
                      !self.isHidden, self.canvas?.contentMotionActive != true else { return }
                self.enteredEditing = true; self.pressed = false
                self.canvas?.release(id,inside: false)
                self.canvas?.setEditingApps(true)
                self.cancelLongPress()
            }
        }
        longPress = timer; RunLoop.main.add(timer,forMode: .common)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let origin, let id = content?.id, !dragStarted,
              hypot(event.locationInWindow.x-origin.x,event.locationInWindow.y-origin.y) >= 5 else { return }
        cancelLongPress()
        guard let nonce = canvas?.beginDrag?(id) else { return }
        dragStarted = true; pressed = false
        canvas?.dragGrabOffset = convert(origin,from: nil)
        let item = NSPasteboardItem(); item.setString(id,forType: ShelfCanvas.dragType); item.setString(nonce.uuidString,forType: ShelfCanvas.nonceType)
        let dragging = NSDraggingItem(pasteboardWriter: item)
        // AppKit owns the drag lifecycle; one compositor layer owns its image.
        // A transparent native image avoids a second, mismatched drag snapshot.
        canvas?.startLift(tile:self,point:canvas!.convert(event.locationInWindow,from:nil))
        dragging.setDraggingFrame(NSRect(x:0,y:0,width:1,height:1),contents:NSImage(size:NSSize(width:1,height:1)))
        let session = beginDraggingSession(with: [dragging],event: event,source: canvas!.nativeDragSource(id:id,nonce:nonce))
        session.animatesToStartingPositionsOnCancelOrFail = false
    }
    override func mouseUp(with event: NSEvent) {
        cancelLongPress()
        defer { origin = nil; pressed = false; pressedID = nil }
        guard !enteredEditing, !dragStarted, let id = pressedID else { return }
        let point = convert(event.locationInWindow,from: nil)
        canvas?.release(id,inside: bounds.contains(point) && target(at: point) == id)
    }
    override func rightMouseDown(with event: NSEvent) {
        guard let id = content?.id, let menu = canvas?.contextMenuForItem?(id) else { return }; canvas?.keyboardFocusVisible = false; canvas?.select(id)
        NSMenu.popUpContextMenu(menu,with: event,for: self)
    }

}

private final class ShelfArtworkHost: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class ShelfCell: NSCollectionViewItem {
    override func loadView() { view = ShelfTile(frame: NSRect(x: 0,y: 0,width: 100,height: 104)) }
    override func prepareForReuse() {
        super.prepareForReuse()
        // AppKit can leave recycled custom views attached to the collection.
        // They must not keep drawing old artwork/captions while in the pool.
        (view as? ShelfTile)?.cancelLongPress()
        if let tile = view as? ShelfTile { ShelfEditingMotion.update(tile.editingMotionLayer,id:"",active:false,animated:false) }
        view.isHidden = true
    }
}

@MainActor final class ShelfCanvas: NSView, NSCollectionViewDataSource, NSSearchFieldDelegate {
    static let dragType = NSPasteboard.PasteboardType("app.mactaskbar.shelf.identity")
    static let nonceType = NSPasteboard.PasteboardType("app.mactaskbar.shelf.nonce")
    let material = MaterialSurface()
    let search = ShelfSearchField()
    private(set) var searchSurface: NSView?
    private var searchResizePulse: ShelfDisplayPulse?
    private var searchResizeTarget: NSRect?
    private var settingsResizeTarget: NSRect?
    var searchHeaderAnimating: Bool { searchResizePulse != nil }
    private(set) var editingApps = false
    private struct BrowseTileKey: Hashable {
        let id: String
        let presentation: ShelfTilePresentation
        let category: Bool
        let size: ShelfFolderSize
        init(_ content: ShelfTileContent) {
            id = content.id; presentation = content.presentation
            category = content.category; size = content.size
        }
    }
    private let browseTileStash = NSView()
    private var browseTiles: [BrowseTileKey:ShelfTile] = [:]
    private var browseTileOrder: [BrowseTileKey] = []
    var cachedBrowseTileCount: Int { browseTiles.count }
    func cacheBrowseTile(_ tile: ShelfTile) {
        guard let content = tile.content else { return }
        let key = BrowseTileKey(content)
        if let previous = browseTiles[key], previous !== tile { previous.removeFromSuperview() }
        tile.cancelLongPress(); tile.setPageAccessible(false)
        browseTileStash.addSubview(tile)
        browseTiles[key] = tile
        browseTileOrder.removeAll { $0 == key }; browseTileOrder.append(key)
        while browseTileOrder.count > 96 {
            let oldest = browseTileOrder.removeFirst()
            browseTiles.removeValue(forKey:oldest)?.removeFromSuperview()
        }
    }
    private func takeBrowseTile(_ content: ShelfTileContent) -> ShelfTile? {
        let key = BrowseTileKey(content)
        browseTileOrder.removeAll { $0 == key }
        return browseTiles.removeValue(forKey:key)
    }
    private func clearBrowseTileCache() {
        browseTiles.values.forEach { $0.removeFromSuperview() }
        browseTiles.removeAll(); browseTileOrder.removeAll()
    }
    var removalKind: ((String) -> ShelfRemovalKind?)?
    var removeApp: ((String) -> Void)?
    func setEditingApps(_ editing: Bool) {
        if editing { clearBrowseTileCache() }
        editingApps = editing
        listSelection.update()
        letterIndex.isHidden = editing || !verticalList || letterIndex.available.isEmpty
        if letterIndex.isHidden { letterIndex.endScrubbing(animated:false) }
        for item in collection.visibleItems() + (retainedRoot?.collection.visibleItems() ?? []) {
            (item.view as? ShelfTile)?.cancelLongPress()
            (item.view as? ShelfTile)?.updateRemovalControl()
        }
        settingsButton.image = NSImage(systemSymbolName: editing ? "checkmark.circle.fill" : "gearshape",accessibilityDescription: editing ? "Done editing" : "Taskbar settings")
        settingsButton.toolTip = editing ? "Done editing" : "Taskbar settings"
        settingsButton.setAccessibilityLabel(editing ? "Done editing" : "Taskbar settings")
    }
    func exitEditingOnBlankClick(at windowPoint: NSPoint) -> Bool {
        guard editingApps, let parent = superview, bounds.contains(convert(windowPoint,from:nil)) else { return false }
        var hit = hitTest(parent.convert(windowPoint,from:nil))
        while let view = hit, view !== self {
            if view is ShelfTile || view is NSControl || view is NSTextView { return false }
            hit = view.superview
        }
        setEditingApps(false)
        return true
    }
    let modePicker = ShelfModePicker(frame:.zero)
    let densityPicker = NSButton()
    let categoryManagerButton = NSButton()
    var manageCategories: (() -> Void)?
    private var customCategoryGrouping = false
    func configureCategoryEditing(_ custom: Bool, available: Bool) {
        customCategoryGrouping = custom
        categoryManagerButton.isEnabled = available
        updateRootHeaderVisibility()
    }
    private var categorySize: ShelfFolderSize = .nine
    let letterButton = NSButton(title:"A–Z",target:nil,action:nil)
    let letterIndex = ShelfLetterIndex(frame:.zero)
    var browseMode: ShelfBrowseMode = .custom
    var alphabetPresented = false
    var browseModeChanged: ((ShelfBrowseMode) -> Void)?
    var categorySizeChanged: ((ShelfFolderSize) -> Void)?
    var showAlphabet: (() -> Void)?
    var verticalScrollChanged: (() -> Void)?
    var verticalList: Bool { browseMode == .list && !searching && !alphabetPresented }
    var listScrollY: CGFloat { scroll.contentView.bounds.minY }
    private var indexTargetLetter: String?
    func beginListScrolling() {
        indexTargetLetter = nil
        cancelLetterJumpMotion()
    }
    func restoreListScroll(_ y:CGFloat) {
        guard verticalList else { return }
        beginListScrolling()
        setListScroll(y)
    }
    private func setListScroll(_ y:CGFloat) {
        cancelLetterJumpMotion()
        scroll.contentView.scroll(to:NSPoint(x:0,y:max(0,min(y,collection.bounds.height-scroll.contentView.bounds.height))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
    func cancelLetterJumpMotion() {
        collection.layer?.removeAnimation(forKey:"shelf-letter-jump")
    }
    func scrollToListItem(_ id:String, animated:Bool = false) {
        guard verticalList, let i = items.firstIndex(where:{$0.id == id}), let frame = pageLayout.layoutAttributesForItem(at:IndexPath(item:i,section:0))?.frame else { return }
        let previous = listScrollY
        let displayed = collection.layer?.presentation()?.transform.m42 ?? 0
        indexTargetLetter = items[i].presentation == .letterHeader ? items[i].name : nil
        setListScroll(i == 0 ? 0 : frame.minY)
        // Materialize the target before playback. A small directional glide is
        // independent of section distance, so fast scrubbing never chases a
        // long scroll animation or snapshots hundreds of intermediate rows.
        collection.layoutSubtreeIfNeeded()
        guard animated, !ShelfInteractionMotion.reduced, abs(listScrollY-previous) > 0.5, let layer = collection.layer else { return }
        let glide = CABasicAnimation(keyPath:"transform.translation.y")
        glide.fromValue = max(-18,min(18,displayed+(listScrollY > previous ? 14 : -14)))
        glide.toValue = 0; glide.duration = 0.16
        glide.timingFunction = CAMediaTimingFunction(controlPoints:0.2,0.8,0.2,1)
        layer.add(glide,forKey:"shelf-letter-jump")
    }
    func verticalScrolled() {
        scroll.updateListEdges()
        guard verticalList else { return }
        let maximum = max(0,collection.bounds.height-scroll.contentView.bounds.height)
        if let letter = indexTargetLetter, letterIndex.available.contains(letter) {
            // Several short tail sections share the same clamped offset. Keep
            // the user's index target until actual list navigation takes over.
            letterIndex.setCurrent(letter)
        } else if let index = maximum > 1 && listScrollY >= maximum-1 ? pageLayout.listHeaders.last : pageLayout.listHeader(at:listScrollY), items.indices.contains(index) {
            letterIndex.setCurrent(items[index].name)
        }
        verticalScrollChanged?()
    }
    func configureBrowse(mode:ShelfBrowseMode,size:ShelfFolderSize,alphabet:Bool) {
        if browseMode != mode || alphabetPresented != alphabet { laidOutSize = .zero; indexTargetLetter = nil }
        browseMode = mode; alphabetPresented = alphabet; modePicker.select(mode)
        categorySize = size
        densityPicker.image = NSImage(systemSymbolName:size == .nine ? "square.grid.3x3" : "square.grid.2x2",accessibilityDescription:"Category layout")
        densityPicker.toolTip = size == .nine ? "Switch to 4-grid" : "Switch to 9-grid"
    }
    @objc private func changeDensity() { categorySizeChanged?(categorySize == .nine ? .four : .nine) }
    @objc private func manageCategoryGroups() { manageCategories?() }
    @objc private func chooseLetter() { showAlphabet?() }
    let settingsButton = NSButton()
    let rootBackdrop = ShelfRootBackdrop()
    let folderSurface = MaterialSurface()
    let heading = NSButton(title: "",target: nil,action: nil)
    let allCategoriesButton = ShelfCategoryBackButton(frame:.zero)
    let rename = NSTextField()
    private(set) var scroll = ShelfScrollView()
    private var retainedRoot: (scroll: ShelfScrollView, collection: ShelfCollection, layout: ShelfPageLayout, items: [ShelfTileContent])?
    private var retiredDragScrolls: [ShelfScrollView] = []
    private(set) var collection = ShelfCollection()
    private(set) var pageLayout = ShelfPageLayout()
    let errorLabel = NSTextField(labelWithString: "")
    let retry = NSButton(title: "Retry",target: nil,action: nil)
    let empty = NSTextField(labelWithString: "Loading applications…")
    let liftOverlay = ShelfDragOverlay()
    let liftLayer = CALayer()
    private(set) var dragLiftID: String?
    private var liftGeneration = 0
    private var liftEnding = false
    private var liftStartFrame = NSRect.zero
    private var committedFolderTarget: String?
    private var reflowOffsets: [String:NSPoint] = [:]
    private var finishingFrames: [String:NSRect]?

    private var indicators: [ShelfPageDot] = []
    private(set) var items: [ShelfTileContent] = []
    var draggingProjection = false
    private var pendingProjectionReset = false
    var configuration = ShelfConfiguration() { didSet { if oldValue != configuration { laidOutSize = .zero; needsLayout = true } } }
    var beforePointerHit: (() -> Void)?
    var beforePageLayoutChange: (() -> Void)?
    var offset = 0.0
    var targetPage = 0
    var settledPage = 0
    var keyboardFocusVisible = false { didSet { if oldValue != keyboardFocusVisible { collection.visibleItems().forEach { $0.view.needsDisplay = true }; listSelection.update() } } }
    private(set) lazy var listSelection = ShelfListSelection(canvas:self)
    var folderPresented: Bool { scope != nil && !searching }
    private var folderFrame = NSRect.zero
    var selected: String?
    private var modalDimmer: NSView?
    func setModalDimmed(_ dimmed: Bool) {
        modalDimmer?.removeFromSuperview(); modalDimmer = nil
        setAccessibilityHidden(dimmed)
        guard dimmed else { return }
        let view = NSView(frame:bounds)
        view.wantsLayer = true; view.autoresizingMask = [.width,.height]
        view.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.18).cgColor
        view.layer?.cornerRadius = 18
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
    var wheelInput: ((NSEvent) -> Void)?
    var armInput: ((String) -> Void)?
    var releaseInput: ((String,Bool) -> Void)?
    var beginDrag: ((String) -> UUID?)?
    var endDrag: (() -> Void)?
    var dragBackAction: (() -> Void)?
    var dragValid: ((String,UUID) -> Bool)?
    var dragSourceIsFolder: ((String) -> Bool)?
    var canReorderCategoryScope: ((String) -> Bool)?
    var dragResolution: (([String:Any]) -> Void)?
    private var lastDragResolution: TimeInterval = 0
    var commitFolderDrop: ((String,String,[String:ShelfGrid.Position]?) -> Bool)?
    var commitDrop: ((String,String?,Int,String?) -> Bool)?
    var rootInsertionPlan: ((String,ShelfGrid.Position) -> [String:ShelfGrid.Position]?)?
    var rootInsertionPosition: ((String,ShelfGrid.Position) -> ShelfGrid.Position?)?
    var commitRootInsertion: ((String,ShelfGrid.Position) -> Bool)?
    var commitSpatialDrop: ((String,[String:ShelfGrid.Position],Int,Int) -> Bool)?
    var rootPositions: [String:ShelfGrid.Position] = [:]
    var dragGrabOffset: NSPoint?
    private(set) var spatialPlan: [ShelfGrid.Position]?
    private var spatialSource: Int?
    private var dragEdge = ShelfDragEdge()
    private var previewKey: [ShelfGrid.Position]?
    private var previewDestination: ShelfGrid.Position?
    var contextMenuForItem: ((String) -> NSMenu)?
    var renameFolder: (() -> Void)?
    var renameCommit: ((String) -> Void)?
    var renameEvent: ((String) -> Void)?
    var retryAction: (() -> Void)?
    var geometryChanged: (() -> Void)?
    var openSettings: (() -> Void)?
    private var folderHover = ShelfFolderHover()
    private var insertionKey: String?
    private var insertionBegan = 0.0
    private var insertionRegion = NSRect.zero
    private var acceptedInsertion: ShelfDropProposal?
    private var acceptedInsertionPlan: [ShelfGrid.Position]?
    private var calculatingInsertion = false
    private var pendingInsertionOffsets: [String:NSPoint] = [:]
    private var folderPreviewPlan: [String:ShelfGrid.Position]?

    private func dragVisualCenter(source: String, pointer: NSPoint) -> NSPoint {
        guard let grab = dragGrabOffset else { return pointer }
        if dragLiftID == source {
            return NSPoint(x:pointer.x+(0.5-liftLayer.anchorPoint.x)*liftLayer.bounds.width,
                           y:pointer.y+(0.5-liftLayer.anchorPoint.y)*liftLayer.bounds.height)
        }
        guard let i = items.firstIndex(where:{$0.id == source}),
              let frame = pageLayout.layoutAttributesForItem(at:IndexPath(item:i,section:0))?.frame else { return pointer }
        let tile = ShelfTile(frame:frame); tile.content = items[i]
        return NSPoint(x:pointer.x+tile.artworkFrame.midX-grab.x,y:pointer.y+tile.artworkFrame.midY-grab.y)
    }
    private func visibleDropFrame(_ index: Int) -> NSRect? {
        guard let frame = pageLayout.layoutAttributesForItem(at:IndexPath(item:index,section:0))?.frame else { return nil }
        let offset = reflowOffsets[items[index].id] ?? .zero
        return frame.offsetBy(dx:offset.x,dy:offset.y)
    }
    private(set) var dropFolderCandidate: String?
    private(set) var dropFolderTarget: String?
    private var dropProposal: ShelfDropProposal?
    private var dimmedIDs = Set<String>()
    private let dimmedTiles = NSHashTable<ShelfTile>.weakObjects()
    private var nativeSources: [UUID:ShelfNativeDragSource] = [:]
    func trackDimmedTile(_ tile: ShelfTile) { dimmedTiles.add(tile) }
    func dragOpacity(for id: String) -> CGFloat { id == dragLiftID ? 0 : 1 }
    func nativeDragSource(id: String, nonce: UUID) -> ShelfNativeDragSource {
        let source = ShelfNativeDragSource { [weak self] in
            guard let self else { return }
            self.nativeSources[nonce] = nil
            self.allCategoriesButton.cancelHover()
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
    private var laidOutScope: String?
    private var laidOutSearching = false
    private var laidOutCount = -1
    private var renameSession: UInt64 = 0
    override var isFlipped: Bool { true }
    private var categoryAnchorsGrid: (columns:Int,rows:Int)?
    private var rootContentFrame: NSRect {
        // One header row ends at 64pt; keep a 20pt gap and the footer at 48pt.
        NSRect(x:0,y:84,width:max(136,bounds.width),height:max(96,bounds.height-132))
    }
    private var listContentFrame: NSRect {
        // Keep the header fixed, but let rows reach the panel's inner edge.
        NSRect(x:0,y:72,width:max(136,bounds.width),height:max(96,bounds.height-80))
    }
    // Reclaim header space as row spacing without changing saved grid density.
    private var rootDensityHeight: CGFloat { max(96,bounds.height-172) }
    var categoryGridDimensions: (columns:Int,rows:Int) {
        let height = rootDensityHeight
        let rows = max(1,min(4,Int(height/170)))
        let side = min(180,max(144,height/CGFloat(rows)-32))
        let columns = max(1,Int(max(1,bounds.width-48)/(side+24)))
        return (2*columns,2*rows)
    }
    private var headerContentInset: CGFloat {
        // One stable header for every projection, using the category card edges.
        let grid = categoryGridDimensions
        let size = NSSize(width:max(1,bounds.width-48)/CGFloat(grid.columns)*2,
                          height:rootContentFrame.height/CGFloat(grid.rows)*2)
        return 24+ShelfTile.gridArtworkFrame(size,category:true).minX
    }
    var rootGridColumns: Int { max(1,min(configuration.columns,Int(max(88,bounds.width-48)/72))) }
    var rootGridRows: Int { max(1,min(configuration.rows,Int(rootDensityHeight/84))) }
    var capacity: Int { pageLayout.capacity }
    var pages: Int { pageLayout.pageCount }
    override init(frame: NSRect) {
        super.init(frame: frame); wantsLayer = true
        modePicker.changed = { [weak self] in self?.browseModeChanged?($0) }
        densityPicker.target = self; densityPicker.action = #selector(changeDensity)
        densityPicker.isBordered = false; densityPicker.imagePosition = .imageOnly
        densityPicker.setAccessibilityLabel("Category layout")
        densityPicker.setAccessibilityIdentifier("shelf-category-density")
        categoryManagerButton.target = self; categoryManagerButton.action = #selector(manageCategoryGroups)
        categoryManagerButton.isBordered = false; categoryManagerButton.imagePosition = .imageOnly
        categoryManagerButton.image = NSImage(systemSymbolName:"folder.badge.gearshape",accessibilityDescription:"Manage apps")
        categoryManagerButton.toolTip = "Manage apps"
        categoryManagerButton.setAccessibilityLabel("Manage apps")
        categoryManagerButton.setAccessibilityIdentifier("shelf-category-manager")
        letterButton.target = self; letterButton.action = #selector(chooseLetter); letterButton.isBordered = false
        letterButton.setAccessibilityIdentifier("shelf-alphabet"); letterButton.setAccessibilityLabel("Choose letter")
        letterIndex.jump = { [weak self] letter in self?.scrollToListItem("section:"+letter,animated:true) }
        material.material = .menu
        material.backdropSamplingOutset = ShelfReveal.shadowInset
        search.placeholderString = "Search"; search.delegate = self; search.focusRingType = .none
        search.setAccessibilityIdentifier("shelf-search"); search.setAccessibilityLabel("Search apps")
        search.controlSize = .large; search.bezelStyle = .roundedBezel
        search.font = .systemFont(ofSize:13)
        if #available(macOS 26.0, *) { search.prefersCompactControlSizeMetrics = false }
        search.isBezeled = false; search.isBordered = false; search.drawsBackground = false
        // Keep native search controls over the same passive fill as the view picker.
        let surface = MaterialSurface(frame: .zero)
        surface.setBackdropVisible(false)
        surface.preservesContentAttachment = true
        surface.addContent(search)
        searchSurface = surface
        search.sendsSearchStringImmediately = true
        settingsButton.image = NSImage(systemSymbolName: "gearshape",accessibilityDescription: "Taskbar settings")
        settingsButton.isBordered = false; settingsButton.imagePosition = .imageOnly
        settingsButton.imageScaling = .scaleProportionallyDown
        settingsButton.toolTip = "Taskbar settings"
        settingsButton.setAccessibilityIdentifier("shelf-settings"); settingsButton.setAccessibilityLabel("Taskbar settings")
        settingsButton.target = self; settingsButton.action = #selector(showSettings)
        heading.font = .systemFont(ofSize: 16,weight: .semibold)
        heading.isBordered = false; heading.target = self; heading.action = #selector(renamePressed)
        heading.setAccessibilityHelp("Rename folder")
        allCategoriesButton.canvas = self
        allCategoriesButton.title = "All Categories"; allCategoriesButton.bezelStyle = .inline
        allCategoriesButton.font = .systemFont(ofSize:12)
        allCategoriesButton.target = self; allCategoriesButton.action = #selector(allCategoriesPressed)
        allCategoriesButton.setAccessibilityIdentifier("shelf-all-categories")
        allCategoriesButton.toolTip = "Return to all categories. Hold a dragged app here to change groups."
        rootBackdrop.wantsLayer = true; rootBackdrop.alphaValue = 1
        rootBackdrop.setAccessibilityElement(false)
        folderSurface.wantsLayer = true; folderSurface.isHidden = true
        folderSurface.setFolderShape(cornerReferenceSize:ShelfFolderMorph.expandedCornerReference)
        registerForDraggedTypes([Self.dragType])
        rename.delegate = self; rename.isHidden = true; rename.setAccessibilityLabel("Folder name")
        rename.font = heading.font; rename.alignment = .center
        rename.isBezeled = false; rename.isBordered = false; rename.drawsBackground = false
        rename.focusRingType = .none; rename.textColor = .labelColor
        rename.cell?.isScrollable = true
        collection.wantsLayer = true; collection.canvas = self; collection.collectionViewLayout = pageLayout
        collection.dataSource = self; collection.isSelectable = true; collection.backgroundColors = [.clear]
        collection.register(ShelfCell.self,forItemWithIdentifier: .init("shelf-cell"))
        collection.registerForDraggedTypes([Self.dragType]); collection.setAccessibilityLabel("Applications")
        scroll.wantsLayer = true; scroll.canvas = self; scroll.documentView = collection; scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false; scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .none; scroll.verticalScrollElasticity = .none
        scroll.contentView.postsBoundsChangedNotifications = true
        errorLabel.font = .systemFont(ofSize: 11); errorLabel.textColor = .secondaryLabelColor; errorLabel.lineBreakMode = .byTruncatingTail
        retry.target = self; retry.action = #selector(retryPressed)
        empty.alignment = .center; empty.textColor = .secondaryLabelColor
        [material,rootBackdrop,folderSurface,modePicker,searchSurface ?? search,settingsButton,densityPicker,categoryManagerButton,letterButton,heading,allCategoriesButton,rename,errorLabel,retry,empty,letterIndex].forEach { addSubview($0) }
        rootBackdrop.addSubview(scroll)
        // Keep reusable artwork and native folder hosts in the same appearance
        // hierarchy, hidden and outside accessibility, between settled switches.
        browseTileStash.isHidden = true; browseTileStash.setAccessibilityHidden(true)
        addSubview(browseTileStash)
        liftOverlay.wantsLayer = true; liftOverlay.layer?.zPosition = 100
        liftOverlay.setAccessibilityElement(false); liftOverlay.setAccessibilityHidden(true)
        addSubview(liftOverlay)
    }
    required init?(coder: NSCoder) { fatalError() }
    private var rootHeaderViews: [NSView] { [searchSurface ?? search,settingsButton,modePicker,densityPicker,categoryManagerButton,letterButton] }
    private func updateRootHeaderVisibility(forFolderClose: Bool = false) {
        let hidden = folderPresented && !forFolderClose
        allCategoriesButton.isHidden = !hidden || browseMode != .categories
        if allCategoriesButton.isHidden { allCategoriesButton.cancelHover() }
        searchSurface?.isHidden = hidden; search.isHidden = hidden
        settingsButton.isHidden = hidden
        let searchTransition = searching || searchHeaderAnimating
        modePicker.isHidden = searchTransition || hidden
        densityPicker.isHidden = browseMode != .categories || searchTransition || hidden
        categoryManagerButton.isHidden = browseMode != .categories || searchTransition || hidden
        letterButton.isHidden = browseMode != .list || !alphabetPresented || searchTransition || hidden
        letterIndex.isHidden = !verticalList || editingApps || hidden || !items.contains(where: { $0.presentation == .letterHeader })
        if letterIndex.isHidden { letterIndex.endScrubbing(animated:false) }
    }
    override func layout() {
        super.layout()
        rootBackdrop.frame = bounds; liftOverlay.frame = bounds
        guard bounds.size != laidOutSize || scope != laidOutScope || searching != laidOutSearching || items.count != laidOutCount else { return }
        beforePageLayoutChange?()
        laidOutSize = bounds.size; laidOutScope = scope; laidOutSearching = searching; laidOutCount = items.count
        material.frame = bounds; material.setShape(radius: 18)
        let headerY: CGFloat = 28, surfaceHeight: CGFloat = 36
        let contentLeft = headerContentInset, contentRight = bounds.width-contentLeft
        let modeWidth = min(300,max(210,(contentRight-contentLeft)*0.36))
        modePicker.frame = NSRect(x:contentRight-modeWidth,y:headerY,width:modeWidth,height:surfaceHeight)
        let auxiliarySize: CGFloat = usesLiquidGlass ? surfaceHeight : 28
        let auxiliaryY = headerY+(surfaceHeight-auxiliarySize)/2
        densityPicker.frame = NSRect(x:modePicker.frame.minX-auxiliarySize-10,y:auxiliaryY,width:auxiliarySize,height:auxiliarySize)
        categoryManagerButton.frame = NSRect(x:densityPicker.frame.minX-auxiliarySize-8,y:auxiliaryY,width:auxiliarySize,height:auxiliarySize)
        letterButton.frame = NSRect(x:modePicker.frame.minX-66,y:auxiliaryY,width:54,height:auxiliarySize)
        // Reserve the wider auxiliary slot even when its control is hidden.
        let controlsLeft = min(letterButton.frame.minX,categoryManagerButton.frame.minX)
        let searchWidth = searching ? max(80,contentRight-contentLeft-auxiliarySize-10) : min(320,max(80,controlsLeft-contentLeft-auxiliarySize-22))
        let searchFrame = NSRect(x:contentLeft,y:headerY,width:searchWidth,height:surfaceHeight)
        let settingsFrame = NSRect(x:searchFrame.maxX+10,y:auxiliaryY,width:auxiliarySize,height:auxiliarySize)
        resizeSearchHeader(to:searchFrame,settingsFrame:settingsFrame,animated:!folderPresented && !ShelfInteractionMotion.reduced)
        updateRootHeaderVisibility(forFolderClose:closingFolder)
        letterButton.title = alphabetPresented ? "Back" : "A–Z"
        letterButton.setAccessibilityLabel(alphabetPresented ? "Back to application list" : "Choose letter")
        let listWidth = ShelfPageLayout.listBodyWidth(bounds.width)
        let listFrame = verticalList ? listContentFrame : rootContentFrame
        let indexHeight = min(listFrame.height,CGFloat(letterIndex.letters.count)*19)
        letterIndex.frame = NSRect(x:(bounds.width+listWidth)/2+10,y:listFrame.minY+(listFrame.height-indexHeight)/2,width:26,height:indexHeight)
        let folderWidth = max(120,bounds.width-80)
        let folderColumns = max(1,min(configuration.columns,Int((folderWidth-32)/72)))
        let maxFolderHeight = max(160,bounds.height-164)
        let fittedRows = max(1,min(5,Int((maxFolderHeight-96)/84)))
        let naturalRows = max(1,min(fittedRows,(items.count+folderColumns-1)/folderColumns))
        let folderRows = min(4,naturalRows)
        // Remove one row of space without enlarging the remaining icons/cells.
        let folderRowHeight = min(112,(maxFolderHeight-96)/CGFloat(naturalRows))
        let folderHeight = CGFloat(folderRows)*folderRowHeight+96
        folderFrame = NSRect(x: 40,y: (bounds.height-folderHeight)/2,width: folderWidth,height: folderHeight)
        folderSurface.frame = folderFrame; folderSurface.setFolderShape(cornerReferenceSize:ShelfFolderMorph.expandedCornerReference)
        heading.frame = NSRect(x: folderFrame.minX+20,y: folderFrame.minY+14,width: folderFrame.width-40,height: 26)
        let titleWidth = min(max(40,folderFrame.width-(browseMode == .categories ? 340 : 100)),(heading.title as NSString).size(withAttributes: [.font:heading.font!]).width+20)
        heading.frame = NSRect(x:folderFrame.midX-titleWidth/2,y:folderFrame.minY+14,width:titleWidth,height:26)
        allCategoriesButton.frame = NSRect(x:folderFrame.minX+16,y:folderFrame.minY+14,width:140,height:26)
        layoutRename()
        let oldCapacity = capacity
        scroll.frame = folderPresented
            ? NSRect(x: folderFrame.minX,y: folderFrame.minY+56,width: max(120,folderFrame.width),height: max(96,folderFrame.height-96))
            : (verticalList ? listContentFrame : rootContentFrame)
        // Keep resting grid margins inside each page, not in the clipping viewport.
        pageLayout.verticalList = verticalList
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = verticalList ? .automatic : .none
        pageLayout.horizontalInset = folderPresented ? 16 : 24
        pageLayout.width = scroll.bounds.width; pageLayout.height = scroll.bounds.height
        if browseMode != .categories || searching || folderPresented {
            pageLayout.columns = max(1,min(configuration.columns,Int(pageLayout.gridWidth/72)))
            pageLayout.rows = folderPresented ? max(1,min(folderRows,Int(scroll.bounds.height/84))) : rootGridRows
        }
        if browseMode == .categories && !searching && !folderPresented {
            // Category density is independent of the user's manual app grid.
            // Each folder still spans two packing cells in either direction.
            let dimensions = categoryGridDimensions
            if categoryAnchorsGrid?.columns != dimensions.columns || categoryAnchorsGrid?.rows != dimensions.rows {
                pageLayout.anchors = []; rootPositions = [:]
            }
            pageLayout.columns = dimensions.columns
            pageLayout.rows = dimensions.rows
        }
        if alphabetPresented && !searching { pageLayout.columns = 7; pageLayout.rows = 4 }
        pageLayout.invalidateLayout(); collection.frame.size = pageLayout.collectionViewContentSize
        empty.frame = NSRect(x: 24,y: scroll.frame.minY+24,width: bounds.width-48,height: 40)
        layoutIndicators(); setOffset(offset); scroll.updateListEdges(); listSelection.update(animated:false)
        if oldCapacity != capacity { geometryChanged?() }
    }
    var materialAppearanceChanged: (() -> Void)?
    private func applySearchHeader(_ frame:NSRect, settingsFrame:NSRect) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if let surface = searchSurface as? MaterialSurface {
            surface.frame = frame; surface.setShape(radius:frame.height/2)
            let height = min(28,search.fittingSize.height)
            search.frame = NSRect(x:10,y:(frame.height-height)/2,width:max(1,frame.width-20),height:height)
        } else { search.frame = frame }
        settingsButton.frame = settingsFrame
        CATransaction.commit()
    }
    private func resizeSearchHeader(to target:NSRect, settingsFrame:NSRect, animated:Bool) {
        if searchResizeTarget == target, settingsResizeTarget == settingsFrame, searchResizePulse != nil { return }
        searchResizePulse?.invalidate(); searchResizePulse = nil
        searchResizeTarget = target; settingsResizeTarget = settingsFrame
        let start = searchSurface?.frame ?? search.frame, buttonStart = settingsButton.frame
        guard animated, start.width > 0, start.width != target.width, let window, window.isVisible else {
            applySearchHeader(target,settingsFrame:settingsFrame); return
        }
        // AppKit's text/field-editor geometry and the live material must move
        // together. Animating only the outer layer exposes final-width content.
        let began = CACurrentMediaTime()
        searchResizePulse = ShelfDisplayPulse(window:window) { [weak self] _ in
            guard let self else { return }
            let progress = min(1,max(0,(CACurrentMediaTime()-began)/0.18))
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
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            browseTransition.cancel()
            searchResizePulse?.invalidate(); searchResizePulse = nil
            if let frame = searchResizeTarget, let button = settingsResizeTarget { applySearchHeader(frame,settingsFrame:button) }
        }
    }
    private var shelfStyle = TaskbarStyle()
    var usesLiquidGlass: Bool { shelfStyle.usesLiquidGlass }
    var rendersLiquidGlass: Bool { usesLiquidGlass && !motionMaterialFallback }
    var motionMaterialFallback = false { didSet { refreshAppearanceColors() } }
    var motionStyle: TaskbarStyle {
        var value = shelfStyle
        value.dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        return value
    }
    func style(_ style: TaskbarStyle, appearance mode: ShelfAppearance = .dark) {
        if shelfStyle != style { browseTransition.cancel() }
        let geometryChanged = shelfStyle.usesLiquidGlass != style.usesLiquidGlass
        shelfStyle = style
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
        clearBrowseTileCache()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            var resolved = shelfStyle
            resolved.dark = effectiveAppearance.bestMatch(from: [.darkAqua,.aqua]) == .darkAqua
            if motionMaterialFallback { resolved.renderingMode = .normal }
            // Snapshot only foreground counterparts; never recreate the live backing.
            if !motionMaterialFallback {
                material.renderingMode = resolved.renderingMode
                material.tintColor = resolved.tintColor
            }
            modePicker.renderingMode = resolved.renderingMode
            letterIndex.renderingMode = resolved.renderingMode
            for button in [settingsButton,densityPicker,categoryManagerButton,letterButton] {
                if #available(macOS 26.0, *) {
                    button.bezelStyle = resolved.usesLiquidGlass ? .glass : .regularSquare
                    button.borderShape = usesLiquidGlass ? (button === letterButton ? .capsule : .circle) : .automatic
                }
                button.isBordered = resolved.usesLiquidGlass
                button.controlSize = usesLiquidGlass ? .large : .regular
                button.bezelColor = nil; button.contentTintColor = nil
                button.wantsLayer = true
                button.layer?.backgroundColor = motionMaterialFallback ? ShelfModePicker.backgroundColor(dark:resolved.dark).cgColor : NSColor.clear.cgColor
                button.layer?.cornerRadius = button.bounds.height/2
                button.layer?.cornerCurve = .continuous
            }
            (searchSurface as? MaterialSurface)?.renderingMode = resolved.renderingMode
            (searchSurface as? MaterialSurface)?.interactive = true
            (searchSurface as? MaterialSurface)?.setBackdropVisible(resolved.usesLiquidGlass)
            (searchSurface as? MaterialSurface)?.tintColor = resolved.usesLiquidGlass ? .clear : ShelfModePicker.backgroundColor(dark:resolved.dark)
            folderSurface.renderingMode = resolved.renderingMode
            let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            folderSurface.alphaValue = resolved.usesLiquidGlass || reduceTransparency ? 1 : 0.8
            folderSurface.tintColor = resolved.usesLiquidGlass ? .clear : (reduceTransparency ? NSColor.controlBackgroundColor : (resolved.dark ? NSColor.black : .white).withAlphaComponent(0.12))
            folderSurface.layer?.backgroundColor = NSColor.clear.cgColor
            folderSurface.folderBorderColor = NSColor.separatorColor.withAlphaComponent(0.25).cgColor
            let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            material.isHidden = opaque && !resolved.usesLiquidGlass
            layer?.backgroundColor = opaque && !resolved.usesLiquidGlass ? NSColor.windowBackgroundColor.cgColor : NSColor.clear.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
        listSelection.update(animated:false)
        folderSurface.folderBorderWidth = shelfStyle.usesLiquidGlass ? 0 : 0.5
        layer?.cornerRadius = 18; layer?.borderWidth = 0
        needsDisplay = true
        func refreshTiles(_ view: NSView) {
            if let tile = view as? ShelfTile { tile.rebuildVisual(); tile.needsDisplay = true }
            else { view.subviews.forEach(refreshTiles) }
        }
        refreshTiles(self)
        indicators.forEach { $0.needsDisplay = true }
        materialAppearanceChanged?()
    }
    private(set) var animatingCategoryDensity = false
    func project(_ values: [ShelfTileContent], scope: String?, title: String, searching: Bool, selection: String?, animateCategoryDensity: Bool = false) {
        if scope != nil && self.scope == nil && !self.searching { retainRootPage() }
        if scope == nil, self.scope != nil { restoreRootPage() }
        clearDrop()
        cancelContentMotion()
        let anchors = scope == nil && !searching ? values.map { rootPositions[$0.id] } : []
        if browseMode == .categories && scope == nil && !searching { categoryAnchorsGrid = categoryGridDimensions }
        let densityOnly = animateCategoryDensity && browseMode == .categories && scope == nil && self.scope == nil && !searching && !self.searching && values.count == items.count && zip(items,values).allSatisfy { old,new in
            old.id == new.id && old.category && new.category && old.size.span == new.size.span && old.presentation == new.presentation
        }
        animatingCategoryDensity = densityOnly
        defer { animatingCategoryDensity = false }
        let changed = performingBrowseChange || pageLayout.verticalList != verticalList || anchors != pageLayout.anchors || values.map(\.id) != items.map(\.id) || (!densityOnly && values.map(\.size) != items.map(\.size)) || values.map(\.presentation) != items.map(\.presentation)
        if changed || heading.title != title { laidOutSize = .zero }
        items = values; self.scope = scope; self.searching = searching; selected = selection
        rootBackdrop.interactive = retainedRoot == nil
        rootBackdrop.setAccessibilityHidden(retainedRoot != nil)
        rootBackdrop.isHidden = retainedRoot != nil
        rootBackdrop.alphaValue = retainedRoot == nil ? 1 : 0
        folderSurface.isHidden = !folderPresented
        heading.isHidden = !folderPresented || !rename.isHidden; heading.title = title
        heading.isEnabled = browseMode == .custom
        heading.setAccessibilityHelp(browseMode == .custom ? "Rename folder" : "Application category")
        if !folderPresented && !rename.isHidden { cancelRename() }
        pageLayout.verticalList = verticalList
        pageLayout.listHeaders = items.indices.filter { items[$0].presentation == .letterHeader }
        pageLayout.anchors = anchors; pageLayout.spans = items.map { $0.size.span }; pageLayout.count = items.count; pageLayout.invalidateLayout(); collection.frame.size = pageLayout.collectionViewContentSize
        if draggingProjection && changed {
            // Keep the native drag source attached until AppKit ends the session.
            pendingProjectionReset = true; collection.reloadData()
        } else if changed || pendingProjectionReset {
            pendingProjectionReset = false
            // A changed projection owns a fresh collection, including root search
            // results. reloadData can leave unowned reusable views drawing at
            // their old positions (stacked Safari shadows and stale captions).
            // Active native drags keep their source above until the session ends.
            replaceProjectionView()
        } else { updateCells() }
        empty.isHidden = !items.isEmpty
        empty.stringValue = searching ? "No matching applications" : "No applications in this view"
        letterIndex.configure(available:Set(items.filter { $0.presentation == .letterHeader }.map(\.name)))
        needsLayout = true; layoutSubtreeIfNeeded(); updatePages()
        verticalScrolled()
        if let previous = finishingFrames {
            finishingFrames = nil
            for item in collection.visibleItems() {
                guard let tile = item.view as? ShelfTile, let id = tile.content?.id, let old = previous[id], let layer = tile.layer else { continue }
                // The lift owns the source's flight. Its real tile must already be
                // at the destination when we hand the artwork back.
                if id == dragLiftID {
                    ShelfInteractionMotion.set(layer,"transform",ShelfInteractionMotion.transform(),animated:false)
                    continue
                }
                let now = convert(tile.frame,from:collection)
                let start = ShelfInteractionMotion.transform(x:old.minX-now.minX,y:old.minY-now.minY)
                ShelfInteractionMotion.set(layer,"transform",start,animated:false)
                ShelfInteractionMotion.set(layer,"transform",ShelfInteractionMotion.transform(),duration:ShelfInteractionMotion.reflowDuration)
            }
        }
    }
    private func replaceProjectionView() {
        // Scope/search replacement must discard AppKit's old section backing views.
        // Page motion and artwork updates retain this view and its reusable cells.
        let focused = window?.firstResponder === collection
        let layout = ShelfPageLayout()
        layout.width = pageLayout.width; layout.height = pageLayout.height; layout.horizontalInset = pageLayout.horizontalInset
        layout.columns = pageLayout.columns; layout.rows = pageLayout.rows; layout.verticalList = verticalList
        layout.listHeaders = pageLayout.listHeaders
        layout.count = items.count; layout.spans = items.map { $0.size.span }; layout.anchors = pageLayout.anchors
        let replacement = ShelfCollection()
        replacement.wantsLayer = true; replacement.canvas = self; replacement.collectionViewLayout = layout
        replacement.dataSource = self; replacement.isSelectable = true; replacement.backgroundColors = [.clear]
        replacement.register(ShelfCell.self,forItemWithIdentifier: .init("shelf-cell"))
        replacement.registerForDraggedTypes([Self.dragType]); replacement.setAccessibilityLabel("Applications")
        replacement.frame = NSRect(origin: .zero,size: layout.collectionViewContentSize)
        pageLayout = layout; collection = replacement; scroll.documentView = replacement
        replacement.reloadData()
        if focused { window?.makeFirstResponder(replacement) }
    }
    func updateArtwork(_ values: [ShelfTileContent]) {
        guard values.map(\.id) == items.map(\.id) else { return }
        applyArtwork(Dictionary(uniqueKeysWithValues: values.indices.map { ($0,values[$0].artwork) }))
    }
    func applyArtwork(_ updates: [Int:[CGImage]]) {
        guard !updates.isEmpty else { return }
        var affected: [String:[CGImage]] = [:]
        for (index,images) in updates where items.indices.contains(index) {
            let old = items[index].artwork
            guard old.count != images.count || !zip(old,images).allSatisfy({ $0 === $1 }) else { continue }
            items[index].artwork = images; affected[items[index].id] = images
        }
        guard !affected.isEmpty else { return }
        // Existing cells only: artwork delivery changes no metadata, selection, or AX state.
        for item in collection.visibleItems() {
            guard let tile = item.view as? ShelfTile, let id = tile.content?.id, let images = affected[id] else { continue }
            tile.applyArtwork(images)
        }
    }
    private func updateAccessibility() {
        for path in collection.indexPathsForVisibleItems() {
            guard let tile = collection.item(at: path)?.view as? ShelfTile else { continue }
            tile.setPageAccessible(pageLayout.page(for: path.item) == settledPage)
        }
    }
    private func updateCells() {
        defer { listSelection.update() }
        for path in collection.indexPathsForVisibleItems() {
            guard path.item < items.count, let tile = collection.item(at: path)?.view as? ShelfTile else { continue }
            tile.configure(items[path.item],canvas: self); tile.chosen = items[path.item].id == selected
            tile.setPageAccessible(pageLayout.page(for: path.item) == settledPage)
        }
    }
    func setOffset(_ value: Double) {
        guard !verticalList else { return }
        offset = min(Double(max(0,pages-1)),max(0,value))
        scroll.contentView.scroll(to: NSPoint(x: offset*Double(pageLayout.width),y: 0)); scroll.reflectScrolledClipView(scroll.contentView)
    }
    func updatePages() {
        collection.setAccessibilityValue("Page \(settledPage+1) of \(pages)")
        let shown = min(15,pages)
        if indicators.count != shown {
            indicators.forEach { $0.removeFromSuperview() }; indicators = (0..<shown).map { _ in
                let button = ShelfPageDot(title: "",target: self,action: #selector(indicatorPressed(_:)))
                button.isBordered = false; addSubview(button); return button
            }
        }
        let start = max(0,min(pages-shown,targetPage-shown/2))
        for (slot,button) in indicators.enumerated() {
            let page = start+slot
            button.tag = page; button.current = page == targetPage
            button.setAccessibilityLabel("Page \(page+1) of \(pages)")
            button.setAccessibilityValue(page == settledPage ? "Current page" : "")
        }
        layoutIndicators(); updateAccessibility()
    }
    private func layoutIndicators() {
        let shown = indicators.count
        let width: CGFloat = min(18,max(12,(bounds.width-128)/CGFloat(max(1,shown))))
        let statusBelowDots = !errorLabel.isHidden && pages > 1 && !folderPresented
        for (slot,button) in indicators.enumerated() {
            button.isHidden = pages <= 1
            button.frame = NSRect(x: (bounds.width-CGFloat(shown)*width)/2+CGFloat(slot)*width,
                y: folderPresented ? folderFrame.maxY-32 : bounds.height-(statusBelowDots ? 47 : 38),
                width: width,height: statusBelowDots ? 20 : 24)
        }
        // Both rows fit inside the existing 48pt footer; the app grid never
        // moves when an asynchronous error arrives or clears.
        let rightInset: CGFloat = retry.isHidden ? 24 : 88
        errorLabel.frame = NSRect(x:24,y:bounds.height-(statusBelowDots ? 23 : 29),
            width:max(0,bounds.width-24-rightInset),height:statusBelowDots ? 16 : 20)
        retry.frame = NSRect(x:bounds.width-76,y:bounds.height-(statusBelowDots ? 25 : 31),
            width:52,height:statusBelowDots ? 20 : 24)
    }
    private(set) lazy var browseTransition = ShelfBrowseTransition(canvas:self)
    private var performingBrowseChange = false
    var browseMotionViews: [NSView] { [scroll,letterIndex,empty]+indicators }
    func performBrowseChange(to mode: ShelfBrowseMode, reduced: Bool? = nil, update: () -> Void) {
        performingBrowseChange = true
        defer { performingBrowseChange = false }
        browseTransition.perform(to:mode,reduced:reduced ?? ShelfInteractionMotion.reduced,update:update)
    }
    func animateBrowseChange() {
        guard let layer = scroll.layer else { return }
        let fade = CABasicAnimation(keyPath:"opacity")
        fade.fromValue = Float(0.72); fade.toValue = Float(1); fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name:.easeOut)
        layer.add(fade,forKey:"shelf-browse-fade")
    }
    private(set) var contentMotionActive = false
    private var contentMotionEnd: DispatchWorkItem?
    private(set) var closingFolder = false
    private var scopeAnchor: NSRect?
    private(set) var folderMorph: ShelfFolderMorph?
    private(set) var folderSurfaceMotion = ShelfSurfaceMotion()
    func folderAnchor(_ id: String) -> NSRect? {
        guard let index = items.firstIndex(where: { $0.id == id }),
              let attributes = pageLayout.layoutAttributesForItem(at: IndexPath(item: index,section: 0)) else { return nil }
        if let tile = collection.item(at:IndexPath(item:index,section:0))?.view as? ShelfTile {
            folderMorph?.restoreSource()
            folderMorph = ShelfFolderMorph(tile:tile,canvas:self)
            return folderMorph?.anchor
        }
        let tile = ShelfTile(frame: attributes.frame); tile.content = items[index]
        return convert(tile.visibleArtworkFrame.offsetBy(dx: attributes.frame.minX,dy: attributes.frame.minY),from: collection)
    }
    func animateScopeChange(anchor: NSRect? = nil) {
        scopeAnchor = anchor
        animateFolderTransition(closing:false)
    }
    func animateFolderClose(completion: @escaping () -> Void) {
        guard folderPresented else { completion(); return }
        guard !closingFolder else { return }
        animateFolderTransition(closing:true,completion:completion)
    }
    private func animateFolderTransition(closing: Bool, completion: (() -> Void)? = nil) {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let views: [NSView] = (reduced ? [folderSurface] : [])+[heading,scroll]+indicators.filter { !$0.isHidden }
        // Capture the displayed values before replacing an unfinished opening.
        let interrupted = contentMotionActive
        let displayedSurfaceFrame = folderSurface.frame
        let displayedSurfaceRadius = folderSurfaceMotion.radius
        let displayed = views.map { $0.layer?.presentation() }
        let backdropPresentation = rootBackdrop.layer?.presentation()
        cancelContentMotion()
        let duration = ShelfFolderMotion.duration(closing:closing,reduced:reduced)
        let start = CACurrentMediaTime()
        func opacity(from: Float, to: Float) -> CAKeyframeAnimation {
            ShelfFolderMotion.animation("opacity",duration:duration) { from+(to-from)*Float($0) }
        }
        func install(_ animation: CAAnimation, on layer: CALayer, key: String) {
            animation.beginTime = layer.convertTime(start,from:nil)
            layer.add(animation,forKey:key)
        }
        contentMotionActive = true; closingFolder = closing
        if !reduced {
            let source = scopeAnchor ?? folderFrame.insetBy(dx:folderFrame.width*0.06,dy:folderFrame.height*0.06)
            let sourceRadius = (folderMorph?.sourceCornerSize ?? min(source.width,source.height))*0.365
            folderMorph?.begin(in:self)
            let foreground = views.compactMap { view -> (CALayer, NSRect, Bool)? in
                guard let layer = view.layer else { return nil }
                return (layer,view.frame,view.isFlipped != self.isFlipped)
            }
            folderSurfaceMotion.animate(folderSurface,from:interrupted ? displayedSurfaceFrame : (closing ? folderFrame : source),to:closing ? source : folderFrame,
                                        fromRadius:interrupted ? displayedSurfaceRadius : (closing ? 16 : sourceRadius),toRadius:closing ? sourceRadius : 16,duration:duration,startTime:start,progress:ShelfFolderMotion.progress) { [weak self] frame in
                guard let self else { return }
                for (layer,restingFrame,inverted) in foreground {
                    layer.transform = ShelfFolderGeometry.transform(frame:restingFrame,anchor:layer.anchorPoint,inverted:inverted,expanded:self.folderFrame,current:frame)
                }
                self.folderMorph?.update(outline:frame,expanded:self.folderFrame)
            }
        }
        if closing {
            // Restore the existing header during the retreat, not at the final
            // projection swap. Model opacity is already final for a clean handoff.
            updateRootHeaderVisibility(forFolderClose:true)
            for view in rootHeaderViews where !view.isHidden {
                view.wantsLayer = true
                if let layer = view.layer { install(opacity(from:0,to:1),on:layer,key:"shelf-header-return") }
            }
        }
        if let layer = rootBackdrop.layer {
            rootBackdrop.isHidden = false; rootBackdrop.alphaValue = closing ? 1 : 0
            let initialOpacity = interrupted ? (backdropPresentation?.opacity ?? rootBackdrop.layer!.opacity) : (closing ? Float(0) : Float(1))
            var animations: [CAAnimation] = [opacity(from:initialOpacity,to:closing ? 1 : 0)]
            if !reduced {
                let initialScale = interrupted ? ((backdropPresentation?.value(forKeyPath:"transform.scale") as? NSNumber)?.doubleValue ?? 1) : (closing ? 0.88 : 1)
                let endScale = closing ? 1.0 : 0.88
                let retreat = ShelfFolderMotion.animation("transform.scale",duration:duration) { initialScale+(endScale-initialScale)*$0 }
                let recessed = NSPoint(x:layer.position.x+(0.5-layer.anchorPoint.x)*layer.bounds.width*0.12,y:layer.position.y+(0.5-layer.anchorPoint.y)*layer.bounds.height*0.12)
                let initialPosition = interrupted ? (backdropPresentation?.position ?? layer.position) : (closing ? recessed : layer.position)
                let endPosition = closing ? layer.position : recessed
                let center = ShelfFolderMotion.animation("position",duration:duration) {
                    NSValue(point:NSPoint(x:initialPosition.x+(endPosition.x-initialPosition.x)*$0,y:initialPosition.y+(endPosition.y-initialPosition.y)*$0))
                }
                animations += [retreat,center]
            }
            let group = CAAnimationGroup(); group.animations = animations; group.duration = duration
            group.fillMode = .both; group.isRemovedOnCompletion = false
            install(group,on:layer,key:"shelf-root-retreat")
        }
        for (index,view) in views.enumerated() {
            view.wantsLayer = true
            guard let layer = view.layer else { continue }
            let initial = interrupted ? (displayed[index]?.opacity ?? layer.opacity) : (closing ? Float(view.alphaValue) : 0)
            install(opacity(from:initial,to:closing ? 0 : Float(view.alphaValue)),on:layer,key:"shelf-folder-opacity")
        }
        let end = DispatchWorkItem { [weak self] in
            guard let self else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            self.cancelContentMotion(); completion?()
            CATransaction.commit()
        }
        contentMotionEnd = end; DispatchQueue.main.asyncAfter(deadline:.now()+duration,execute:end)
    }
    func cancelContentMotion() {
        if !performingBrowseChange { browseTransition.cancel() }
        folderSurfaceMotion.cancel()
        folderMorph?.endMotion()
        if folderFrame.width > 0 && folderFrame.height > 0 { folderSurface.frame = folderFrame; folderSurface.setFolderShape(cornerReferenceSize:ShelfFolderMorph.expandedCornerReference) }
        contentMotionEnd?.cancel(); contentMotionEnd = nil; contentMotionActive = false; closingFolder = false
        for view in rootHeaderViews { view.layer?.removeAnimation(forKey:"shelf-header-return") }
        updateRootHeaderVisibility()
        rootBackdrop.layer?.removeAnimation(forKey:"shelf-root-retreat")
        rootBackdrop.alphaValue = retainedRoot == nil ? 1 : 0; rootBackdrop.isHidden = retainedRoot != nil
        let views: [NSView] = [scroll,folderSurface,heading,rootBackdrop]+indicators
        for view in views {
            if view !== rootBackdrop && view !== folderSurface { view.layer?.transform = CATransform3DIdentity }
            view.layer?.removeAnimation(forKey:"shelf-folder-opacity")
            view.layer?.removeAnimation(forKey:"shelf-folder-transform")
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point,from: superview)
        if let modalDimmer { return bounds.contains(local) ? modalDimmer : nil }
        if contentMotionActive { return bounds.contains(local) ? self : nil }
        // AppKit's private collection section can intercept hits on horizontal pages.
        // Resolve our tile geometry before traversing that section's backing views.
        if !letterIndex.isHidden && letterIndex.frame.contains(local) { return letterIndex.hitTest(local) ?? letterIndex }
        if scroll.frame.contains(local), !scroll.isHidden {
            let gridPoint = collection.convert(local,from: self)
            let page = Int(floor(gridPoint.x/max(1,pageLayout.width)))
            for index in pageLayout.indices(on: page) {
                let path = IndexPath(item:index,section:0)
                if pageLayout.layoutAttributesForItem(at:path)?.frame.contains(gridPoint) == true,
                   let tile = collection.item(at:path)?.view as? ShelfTile {
                    let tilePoint = tile.convert(local,from: self)
                    if !tile.removeButton.isHidden && tile.removeButton.frame.contains(tilePoint) { return tile.removeButton }
                    if editingApps && !tile.containsEditingTarget(tilePoint) { return self }
                    return tile
                }
            }
        }
        let hit = super.hitTest(point)
        if editingApps, hit == nil || hit === scroll || hit === scroll.contentView || hit === collection || hit === rootBackdrop { return bounds.contains(local) ? self : nil }
        return hit
    }
    func showError(_ message: String?, retryable: Bool) {
        errorLabel.stringValue = message ?? ""; errorLabel.toolTip = message
        errorLabel.isHidden = message == nil; retry.isHidden = !retryable;
        layoutIndicators()
    }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        collectionView === collection ? items.count : (retainedRoot?.items.count ?? 0)
    }
    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let values = collectionView === collection ? items : (retainedRoot?.items ?? [])
        // Let AppKit establish the item's collection/accessibility ownership,
        // even when its expensive artwork and native material can be reused.
        let cell = collectionView.makeItem(withIdentifier: .init("shelf-cell"),for: indexPath)
        if collectionView === collection, values.indices.contains(indexPath.item), let tile = takeBrowseTile(values[indexPath.item]) {
            cell.view = tile
            // Retired tiles carry viewport-relative animation frames. AppKit can
            // already consider the item's attributes applied when its view is
            // replaced, so restore document coordinates before reusing the tile.
            if let attributes = collectionView.collectionViewLayout?.layoutAttributesForItem(at:indexPath) {
                tile.frame = attributes.frame
            }
        }
        if values.indices.contains(indexPath.item), let tile = cell.view as? ShelfTile {
            tile.configure(values[indexPath.item],canvas: self)
            tile.chosen = values[indexPath.item].id == selected
            tile.setPageAccessible(collectionView === collection && pageLayout.page(for:indexPath.item) == settledPage)
        }
        return cell
    }
    func select(_ id: String) { selected = id; selectionChanged?(id); collection.selectionIndexPaths = Set(items.firstIndex(where: { $0.id == id }).map { [IndexPath(item: $0,section: 0)] } ?? []); updateCells() }
    func arm(_ id: String) {
        armInput?(id)
        // Direct-launch previews still select their containing tile for keyboard and drag restoration.
        select(items.first(where: { $0.folder && $0.previewIDs.contains(id) })?.id ?? id)
    }
    func release(_ id: String, inside: Bool) { releaseInput?(id,inside) }
    override func scrollWheel(with event: NSEvent) { wheel(event) }
    func wheel(_ event: NSEvent) { guard modalDimmer == nil else { return }; if verticalList { scroll.scrollWheel(with:event) } else if !contentMotionActive { wheelInput?(event) } }
    func key(_ event: NSEvent) -> Bool {
        if contentMotionActive && event.keyCode != 53 { return true }
        keyboardFocusVisible = true
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "f" { focusSearch(); return true }
        if event.keyCode == 53 { escape?(); return true }
        if event.keyCode == 48 {
            if event.modifierFlags.contains(.shift) { window?.selectPreviousKeyView(nil) } else { window?.selectNextKeyView(nil) }; return true
        }
        if event.modifierFlags.contains(.command), event.keyCode == 49 { return false }
        if event.keyCode == 36 || event.keyCode == 49 { activateFocused?(); return true }
        if verticalList && (event.keyCode == 121 || event.keyCode == 116) { restoreListScroll(listScrollY + (event.keyCode == 121 ? 1 : -1)*scroll.bounds.height); return true }
        if event.keyCode == 121 || event.keyCode == 116 || (event.modifierFlags.contains(.command) && [123,124].contains(event.keyCode)) {
            navigate?(targetPage + ((event.keyCode == 121 || event.keyCode == 124) ? 1 : -1)); return true
        }
        if event.keyCode == 110 || (event.keyCode == 109 && event.modifierFlags.contains(.shift)), let selected, let menu = contextMenuForItem?(selected) { menu.popUp(positioning: nil,at: NSPoint(x: 24,y: 90),in: self); return true }
        guard [123,124,125,126,115,119].contains(event.keyCode), !items.isEmpty else {
            if !event.modifierFlags.intersection([.command,.control]).isEmpty { return false }
            if !folderPresented, let characters = event.characters, !characters.isEmpty, characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                keyboardFocusVisible = false; window?.makeFirstResponder(search)
                window?.firstResponder?.keyDown(with: event); return true
            }
            return false
        }
        let current = items.firstIndex { $0.id == selected } ?? min(items.count-1,(pageLayout.indices(on: targetPage).first ?? 0))
        let index = event.keyCode == 115 ? 0 : event.keyCode == 119 ? items.count-1 : verticalList ? max(0,min(items.count-1,current+([124,125].contains(event.keyCode) ? 1 : -1))) : pageLayout.neighbor(of: current,key: event.keyCode)
        select(items[index].id); if verticalList { scrollToListItem(items[index].id) } else { navigate?(pageLayout.page(for: index)) }; return true
    }
    @objc private func showSettings() { if editingApps { setEditingApps(false) } else { openSettings?() } }
    func focusSearch(explicit: Bool = true) {
        guard !folderPresented else { return }
        layoutSubtreeIfNeeded()
        keyboardFocusVisible = false; search.editor.revealsCaret = explicit
        window?.makeFirstResponder(search); search.selectText(nil)
    }
    var composing: Bool { (window?.firstResponder as? NSTextView)?.hasMarkedText() == true }
    func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSTextField === rename { layoutRename(); return }
        guard obj.object as? NSSearchField === search, !composing else { return }; queryChanged?(search.stringValue)
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if control === rename {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) { cancelRename(); return true }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) { finishRename(); return true }
            return false
        }
        if commandSelector == #selector(NSResponder.moveDown(_:)) {
            keyboardFocusVisible = true; window?.makeFirstResponder(collection); if selected == nil, let first = items.first { select(first.id) }; return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            activateFocused?(); return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { escape?(); return true }
        return false
    }
    func controlTextDidEndEditing(_ obj: Notification) {
        guard obj.object as? NSTextField === rename, !rename.isHidden else { return }
        renameEvent?("editingEnded")
        let session = renameSession
        // AppKit can end and reattach the shared field editor during a focus handoff.
        // Commit only after that handoff has completed and this field really lost focus.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.renameSession == session, !self.rename.isHidden else { return }
            if let editor = self.rename.currentEditor(), self.window?.firstResponder === editor {
                self.renameEvent?("retainedEditorAfterHandoff"); return
            }
            self.finishRename()
        }
    }
    func beginRename(_ name: String) {
        cancelContentMotion()
        renameSession &+= 1; renameEvent?("begin")
        rename.stringValue = name; rename.isHidden = false; heading.isHidden = true
        layoutRename()
        let accepted = window?.makeFirstResponder(rename) == true
        if let editor = rename.currentEditor() as? NSTextView {
            editor.drawsBackground = false; editor.backgroundColor = .clear
            editor.insertionPointColor = .labelColor
        }
        // Selecting in the existing editor avoids a second control-level focus request.
        rename.currentEditor()?.selectAll(nil)
        renameEvent?(accepted ? "focusAccepted" : "focusRejected")
    }
    private func layoutRename() {
        let text = rename.currentEditor()?.string ?? rename.stringValue
        let measured = (text as NSString).size(withAttributes:[.font:rename.font ?? NSFont.systemFont(ofSize:16,weight:.semibold)]).width
        let width = min(max(0,folderFrame.width-48),min(420,max(140,ceil(measured)+28)))
        rename.frame = NSRect(x:folderFrame.midX-width/2,y:heading.frame.minY,width:width,height:heading.frame.height)
    }
    func cancelRename() {
        renameSession &+= 1
        if !rename.isHidden { renameEvent?("cancel") }
        rename.isHidden = true; heading.isHidden = !folderPresented; window?.makeFirstResponder(collection)
    }
    private func finishRename() {
        guard !rename.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { NSSound.beep(); return }
        renameSession &+= 1; renameEvent?("commit")
        let name = rename.stringValue; rename.isHidden = true; heading.isHidden = !folderPresented; renameCommit?(name)
    }
    @objc private func indicatorPressed(_ sender: NSButton) { keyboardFocusVisible = false; navigate?(sender.tag) }
    @objc private func renamePressed() { renameFolder?() }
    @objc private func allCategoriesPressed() { goBack?() }
    override func mouseDown(with event: NSEvent) {
        if editingApps { setEditingApps(false); return }
        if !contentMotionActive && folderPresented && !folderFrame.contains(convert(event.locationInWindow,from: nil)) { goBack?() }
    }
    override func rightMouseDown(with event: NSEvent) {
        guard folderPresented, browseMode == .custom, !contentMotionActive,
              !composing, !draggingProjection, let scope,
              let menu = contextMenuForItem?(scope) else { return }
        NSMenu.popUpContextMenu(menu,with:event,for:self)
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard validDrag(sender) else { return [] }
        let point = convert(sender.draggingLocation,from: nil)
        if folderPresented && !folderFrame.contains(point) { dragBack() }
        guard !folderPresented, scroll.frame.contains(point) else { return [] }
        return dragUpdate(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        validDrag(sender) && !folderPresented && scroll.frame.contains(convert(sender.draggingLocation,from: nil))
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard prepareForDragOperation(sender) else { return false }
        // A release can arrive before AppKit retargets the newly exposed collection.
        _ = dragUpdate(sender); return drop(sender)
    }
    private func retainRootPage() {
        guard retainedRoot == nil else { return }
        retainedRoot = (scroll,collection,pageLayout,items)
        scroll = ShelfScrollView()
        scroll.wantsLayer = true; scroll.canvas = self; scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false; scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .none; scroll.verticalScrollElasticity = .none
        addSubview(scroll,positioned:.below,relativeTo:liftOverlay)
        // A new collection owns folder cells; the real root cells remain mounted.
        replaceProjectionView()
        pendingProjectionReset = false
    }
    private func restoreRootPage() {
        guard let saved = retainedRoot else { return }
        folderMorph?.restoreSource(); folderMorph = nil
        scroll.isHidden = true
        if draggingProjection { retiredDragScrolls.append(scroll) }
        else { scroll.removeFromSuperview() }
        scroll = saved.scroll; collection = saved.collection; pageLayout = saved.layout; items = saved.items
        retainedRoot = nil; pendingProjectionReset = false
        scroll.isHidden = false
    }
    @objc private func retryPressed() { retryAction?() }
    func validDrag(_ info: NSDraggingInfo) -> Bool {
        guard !searching, let id = info.draggingPasteboard.string(forType: Self.dragType), let raw = info.draggingPasteboard.string(forType: Self.nonceType), let nonce = UUID(uuidString: raw) else { return false }
        return dragValid?(id,nonce) == true
    }
    // A CA page settle moves the destination collection under a stationary drag.
    // AppKit can issue an exit while the pointer is still inside our viewport.
    func dragExited(_ info: NSDraggingInfo?) {
        guard let info, validDrag(info), scroll.frame.contains(convert(info.draggingLocation,from:nil)) else { clearDrop(); return }
        _ = dragUpdate(info)
    }
    func dragBack() { clearDrop(); dragBackAction?() }
    func dragUpdate(_ info: NSDraggingInfo) -> NSDragOperation {
        guard validDrag(info) else { clearDrop(); return [] }
        latestDrag = info
        if dropTimer == nil {
            let timer = Timer(timeInterval: 0.05,repeats: true) { [weak self] _ in MainActor.assumeIsolated { if let info = self?.latestDrag { _ = self?.updateDrop(info) } } }
            dropTimer = timer; RunLoop.main.add(timer,forMode: .common)
        }
        return updateDrop(info)
    }
    private func updateDrop(_ info: NSDraggingInfo) -> NSDragOperation {
        guard validDrag(info), let source = info.draggingPasteboard.string(forType:Self.dragType) else { clearDrop(); return [] }
        let point = collection.convert(info.draggingLocation,from:nil), now = ProcessInfo.processInfo.systemUptime
        let result = updateDrop(source:source,point:point,time:now)
        if now-lastDragResolution >= 0.15, dragResolution != nil {
            lastDragResolution = now
            dragResolution?(["source":source,"scope":scope ?? "root","x":point.x,"y":point.y,
                             "operation":result.rawValue,"proposal":dropProposal.map { String(describing:$0.action) } ?? "none",
                             "contentMotion":contentMotionActive,"offset":offset,"targetPage":targetPage])
        }
        return result
    }
    /// Same resolver for native motion, hover ticks and the final mouse release.
    @discardableResult func updateDrop(source: String, point: NSPoint, time: Double) -> NSDragOperation {
        dropProposal = nil
        let local = scroll.convert(point,from:collection)
        let inside = scroll.bounds.contains(local)
        let direction = inside ? (local.x < 24 ? -1 : local.x > scroll.bounds.width-24 ? 1 : 0) : 0
        if let step = dragEdge.update(direction:direction,time:time) { navigate?(targetPage+step) }
        guard inside, abs(offset-Double(targetPage)) <= 0.01, !contentMotionActive else { resetDropFeedback(); return [] }
        let point = dragVisualCenter(source:source,pointer:point)
        let sourceIsFolder = dragSourceIsFolder?(source) ?? items.first(where:{$0.id == source})?.folder ?? false
        let pageItems = pageLayout.indices(on:targetPage)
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
            let tile = ShelfTile(frame:frame); tile.content = target
            let art = tile.visibleArtworkFrame.offsetBy(dx:frame.minX,dy:frame.minY)
            if folderHover.contains(point,in:art,target:target.id) { candidate = target.id }
        }
        _ = folderHover.update(candidate,point:point,time:time)
        dropFolderCandidate = candidate; dropFolderTarget = candidate
        for item in collection.visibleItems() {
            if let tile = item.view as? ShelfTile {
                tile.folderCandidate = tile.content?.id == candidate
                tile.folderTarget = tile.content?.id == candidate
            }
        }
        if let folder = candidate {
            insertionKey = nil; acceptedInsertion = nil
            // Keep the visible preview in place while accepting the folder. The
            // same positions are committed atomically with the folder operation.
            if let plan = spatialPlan { folderPreviewPlan = Dictionary(uniqueKeysWithValues:zip(items.map(\.id),plan)) }
            if target?.folder == true && folderHover.shouldOpen(at:time) {
                clearDrop(); activate?(folder); return []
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
            guard let plan = pageLayout.grid.inserting(sourceIndex,relativeTo:hit,after:after,onPage:targetPage,columns:pageLayout.columns,rows:pageLayout.rows) else { resetDropFeedback(); return [] }
            spatialPlan = plan
            previewRootPositions(Dictionary(uniqueKeysWithValues:zip(items.map(\.id),plan)),source:source)
            action = .place(plan)
        } else if scope == nil {
            guard !sourceIsFolder else { resetDropFeedback(); return [] }
            let destination: ShelfGrid.Position
            if let hit {
                let q = pageLayout.grid.placements[hit]
                let slot = q.row*pageLayout.columns+q.column+(after ? 1 : 0)
                destination = .init(page:targetPage,column:slot%pageLayout.columns,row:slot/pageLayout.columns)
            } else { destination = .init(page:targetPage,column:0,row:pageLayout.rows) }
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
        if insertionKey != key { insertionKey = key; insertionBegan = time }
        let proposed = ShelfDropProposal(source:source,identities:items.map(\.id),scope:scope,page:targetPage,action:action)
        if time-insertionBegan >= 0.2 {
            applyReflow(pendingInsertionOffsets)
            acceptedInsertion = proposed
            acceptedInsertionPlan = spatialPlan
            insertionRegion = attr ?? NSRect(x:CGFloat(targetPage)*pageLayout.width,y:0,width:pageLayout.width,height:pageLayout.height)
            var gap: NSRect?
            if case .place(let plan) = action, let i = items.firstIndex(where:{$0.id == source}),
               let frame = pageLayout.layoutAttributesForItem(at:IndexPath(item:i,section:0))?.frame {
                let old = pageLayout.grid.placements[i], q = plan[i]
                gap = frame.offsetBy(dx:CGFloat(q.page-old.page)*pageLayout.width+CGFloat(q.column-old.column)*pageLayout.gridWidth/CGFloat(pageLayout.columns),dy:CGFloat(q.row-old.row)*pageLayout.height/CGFloat(pageLayout.rows))
            } else if case .insert(let index) = action {
                let old = items.firstIndex(where:{$0.id == source}) ?? items.count
                let slot = max(0,min(items.count-1,index-(old < index ? 1 : 0)))
                gap = pageLayout.layoutAttributesForItem(at:IndexPath(item:slot,section:0))?.frame
            }
            if let gap { insertionRegion = insertionRegion.union(gap) }
            dropProposal = proposed
        } else {
            // An early release keeps the last displayed insertion, never an
            // unseen collision result. With no preview yet it is a no-op.
            spatialPlan = acceptedInsertionPlan
            dropProposal = acceptedInsertion
        }
        return .move
    }
    func spatialDestination(source: Int, point: NSPoint) -> ShelfGrid.Position {
        rootDestination(point:point,span:pageLayout.grid.placements[source].span)
    }
    private func rootDestination(point: NSPoint, span: Int) -> ShelfGrid.Position {
        let cell = NSSize(width: pageLayout.gridWidth/CGFloat(pageLayout.columns),height: pageLayout.height/CGFloat(pageLayout.rows))
        let grab = dragGrabOffset ?? NSPoint(x:cell.width*CGFloat(span)/2,y:cell.height*CGFloat(span)/2)
        let x = Int(((point.x-CGFloat(targetPage)*pageLayout.width-pageLayout.horizontalInset-grab.x)/cell.width).rounded())
        let y = Int(((point.y-grab.y)/cell.height).rounded())
        return ShelfGrid.Position(page:targetPage,column:max(0,min(pageLayout.columns-span,x)),row:max(0,min(pageLayout.rows-span,y)))
    }
    @discardableResult func updateSpatialDrop(_ source: Int, point: NSPoint, preview: Bool = true) -> NSDragOperation {
        let grid = pageLayout.grid, destination = spatialDestination(source:source,point:point)
        if preview, spatialSource == source, previewDestination == destination { return spatialPlan == nil ? [] : .move }
        let plan = grid.moving(source,to:destination,columns:pageLayout.columns,rows:pageLayout.rows).map {
            ShelfGrid(spans:grid.placements.map(\.span),columns:pageLayout.columns,rows:pageLayout.rows,anchors:$0.map(Optional.some))
                .fillingGaps(columns:pageLayout.columns,rows:pageLayout.rows)
        }
        spatialPlan = plan; spatialSource = source; previewKey = plan; previewDestination = destination
        var offsets: [String:NSPoint] = [:]
        if preview, let plan {
            let cell = NSSize(width:pageLayout.gridWidth/CGFloat(pageLayout.columns),height:pageLayout.height/CGFloat(pageLayout.rows))
            for i in items.indices where i != source {
                let old = grid.placements[i].position, new = plan[i]
                offsets[items[i].id] = NSPoint(x:CGFloat(new.page-old.page)*pageLayout.width+CGFloat(new.column-old.column)*cell.width,y:CGFloat(new.row-old.row)*cell.height)
            }
        }
        applyReflow(offsets)
        return plan == nil ? [] : .move
    }
    private func previewRootPositions(_ positions: [String:ShelfGrid.Position], source: String) {
        let cell = NSSize(width:pageLayout.gridWidth/CGFloat(pageLayout.columns),height:pageLayout.height/CGFloat(pageLayout.rows))
        var offsets: [String:NSPoint] = [:]
        for (i,item) in items.enumerated() where item.id != source {
            guard let p = positions[item.id], let attr = pageLayout.layoutAttributesForItem(at:IndexPath(item:i,section:0)) else { continue }
            offsets[item.id] = NSPoint(x:CGFloat(p.page)*pageLayout.width+pageLayout.horizontalInset+CGFloat(p.column)*cell.width-attr.frame.minX,y:CGFloat(p.row)*cell.height-attr.frame.minY)
        }
        applyReflow(offsets)
    }
    private func previewInsertion(source: String, index: Int) {
        var order = items.map(\.id)
        let old = order.firstIndex(of:source)
        if let old { order.remove(at:old) }
        let destination = max(0,min(order.count,index-((old ?? Int.max) < index ? 1 : 0)))
        order.insert(source,at:destination)
        let cell = NSSize(width:pageLayout.gridWidth/CGFloat(pageLayout.columns),height:pageLayout.height/CGFloat(pageLayout.rows))
        var offsets: [String:NSPoint] = [:]
        for (i,id) in items.map(\.id).enumerated() where id != source {
            guard let new = order.firstIndex(of:id), let attr = pageLayout.layoutAttributesForItem(at:IndexPath(item:i,section:0)) else { continue }
            let x = CGFloat(new/capacity)*pageLayout.width+pageLayout.horizontalInset+CGFloat(new%pageLayout.columns)*cell.width
            let y = CGFloat(new%capacity/pageLayout.columns)*cell.height
            offsets[id] = NSPoint(x:x-attr.frame.minX,y:y-attr.frame.minY)
        }
        applyReflow(offsets)
    }
    private func applyReflow(_ offsets: [String:NSPoint]) {
        reflowOffsets = offsets
        guard !calculatingInsertion else { return }
        for item in collection.visibleItems() {
            guard let tile = item.view as? ShelfTile else { continue }
            applyReflow(to:tile)
        }
    }
    func applyReflow(to tile: ShelfTile, animated: Bool = true) {
        guard let id = tile.content?.id, let layer = tile.layer else { return }
        let p = reflowOffsets[id] ?? .zero
        ShelfInteractionMotion.set(layer,"transform",ShelfInteractionMotion.transform(x:p.x,y:p.y),duration:ShelfInteractionMotion.reflowDuration,animated:animated && !ShelfInteractionMotion.reduced)
        tile.setDragConcealed(dragOpacity(for:id) == 0)
    }
    private func clearSpatialPreview() {
        spatialPlan = nil; spatialSource = nil; previewKey = nil; previewDestination = nil
        dimmedIDs.removeAll()
        dimmedTiles.allObjects.forEach { $0.alphaValue = dragOpacity(for:$0.content?.id ?? "") }; dimmedTiles.removeAllObjects()
        applyReflow([:])
    }
    private func displayedFrames() -> [String:NSRect] {
        var result: [String:NSRect] = [:]
        for item in collection.visibleItems() {
            guard let tile = item.view as? ShelfTile, let id = tile.content?.id else { continue }
            var frame = convert(tile.frame,from:collection)
            let transform = tile.layer?.presentation()?.transform ?? tile.layer?.transform ?? CATransform3DIdentity
            frame.origin.x += transform.m41; frame.origin.y += transform.m42
            result[id] = frame
        }
        return result
    }
    func startLift(tile: ShelfTile, point: NSPoint) {
        finishLiftImmediately()
        guard let id = tile.content?.id, let image = tile.snapshotArtwork() else { return }
        dragLiftID = id; liftEnding = false; liftGeneration += 1
        liftStartFrame = convert(tile.artworkFrame,from:tile)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        liftLayer.removeAllAnimations(); liftLayer.contents = image; liftLayer.contentsGravity = .resizeAspect
        liftLayer.bounds = CGRect(origin:.zero,size:liftStartFrame.size)
        let grab = dragGrabOffset ?? CGPoint(x:tile.artworkFrame.midX,y:tile.artworkFrame.midY)
        liftLayer.anchorPoint = CGPoint(x:(grab.x-tile.artworkFrame.minX)/tile.artworkFrame.width,y:(grab.y-tile.artworkFrame.minY)/tile.artworkFrame.height)
        liftLayer.position = point; liftLayer.opacity = 1
        liftLayer.transform = CATransform3DMakeScale(ShelfInteractionMotion.reduced ? 1 : 0.96,ShelfInteractionMotion.reduced ? 1 : 0.96,1)
        liftLayer.shadowColor = NSColor.black.cgColor; liftLayer.shadowRadius = 10; liftLayer.shadowOffset = CGSize(width:0,height:5); liftLayer.shadowOpacity = 0
        liftOverlay.layer?.addSublayer(liftLayer); CATransaction.commit()
        tile.setDragConcealed(true)
        ShelfInteractionMotion.set(liftLayer,"transform",ShelfInteractionMotion.transform(scale:ShelfInteractionMotion.reduced ? 1 : 1.05),duration:0.16)
        ShelfInteractionMotion.set(liftLayer,"shadowOpacity",Float(0.28),duration:0.16)
    }
    func moveLift(to point: NSPoint) {
        guard dragLiftID != nil, !liftEnding else { return }
        ShelfInteractionMotion.set(liftLayer,"position",NSValue(point:point),animated:false)
    }
    private func finishLift() {
        guard let id = dragLiftID else { return }
        liftEnding = true
        collection.layoutSubtreeIfNeeded()
        var destination: NSRect?
        var fadesIntoFolder = false
        for (i,item) in items.enumerated() {
            guard item.id == id || item.previewIDs.contains(id) || item.id == committedFolderTarget, let attr = pageLayout.layoutAttributesForItem(at:IndexPath(item:i,section:0)) else { continue }
            let tile = ShelfTile(frame:attr.frame); tile.content = item
            var art = tile.artworkFrame
            if item.id != id, let slot = item.previewIDs.firstIndex(of:id) {
                let last = item.size.rawValue*item.size.rawValue-1
                let body = item.size == .small || slot < last ? tile.previewFrame(min(slot,8)) : tile.entrancePreviewFrame(min(slot-last,3))
                art = body.insetBy(dx:-body.width*ShelfIconGeometry.outsetFraction,dy:-body.height*ShelfIconGeometry.outsetFraction)
            }
            if item.id == committedFolderTarget && !item.previewIDs.contains(id) {
                art = art.insetBy(dx:art.width*0.4,dy:art.height*0.4)
                fadesIntoFolder = true
            }
            destination = convert(art.offsetBy(dx:attr.frame.minX,dy:attr.frame.minY),from:collection); break
        }
        let end = destination ?? liftStartFrame
        let position = CGPoint(x:end.minX+end.width*liftLayer.anchorPoint.x,y:end.minY+end.height*liftLayer.anchorPoint.y)
        let generation = liftGeneration
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor in
                guard let self, self.liftGeneration == generation else { return }
                self.finishLiftImmediately()
            }
        }
        ShelfInteractionMotion.set(liftLayer,"position",NSValue(point:position),duration:0.24)
        ShelfInteractionMotion.set(liftLayer,"transform",NSValue(caTransform3D:CATransform3DMakeScale(end.width/liftLayer.bounds.width,end.height/liftLayer.bounds.height,1)),duration:0.24)
        ShelfInteractionMotion.set(liftLayer,"shadowOpacity",Float(0),duration:0.24)
        if fadesIntoFolder { ShelfInteractionMotion.set(liftLayer,"opacity",Float(0),duration:0.24) }
        CATransaction.commit()
    }

    func finishLiftImmediately() {
        liftGeneration += 1; dragLiftID = nil; liftEnding = false; committedFolderTarget = nil
        // Reveal the real artwork and remove the lift in one render transaction.
        // Fading the tile here leaves a blank frame after the lift disappears.
        CATransaction.begin(); CATransaction.setDisableActions(true)
        collection.visibleItems().forEach { item in
            if let tile = item.view as? ShelfTile { tile.setDragConcealed(false,animated:false); tile.visual.feedback(tile:tile) }
        }
        collection.displayIfNeeded()
        liftLayer.removeAllAnimations(); liftLayer.removeFromSuperlayer()
        retiredDragScrolls.forEach { $0.removeFromSuperview() }; retiredDragScrolls.removeAll()
        CATransaction.commit()
    }
    func drop(_ info: NSDraggingInfo) -> Bool {
        guard validDrag(info), let id = info.draggingPasteboard.string(forType:Self.dragType) else { clearDrop(); return false }
        _ = updateDrop(info)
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
            result = commitSpatialDrop?(source,Dictionary(uniqueKeysWithValues:zip(proposal.identities,plan)),pageLayout.columns,pageLayout.rows) == true
        case .folder(let target):
            if let commitFolderDrop { result = commitFolderDrop(source,target,folderPreviewPlan) }
            else { result = commitDrop?(source,scope,0,target) == true }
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
        dropProposal = nil; folderHover = ShelfFolderHover(); dropFolderCandidate = nil; dropFolderTarget = nil
        calculatingInsertion = false
        clearSpatialPreview()
        collection.visibleItems().forEach {
            ($0.view as? ShelfTile)?.folderCandidate = false
            ($0.view as? ShelfTile)?.folderTarget = false
        }
    }
    func clearDrop() {
        dropTimer?.invalidate(); dropTimer = nil; latestDrag = nil; dragEdge = ShelfDragEdge()
        resetDropFeedback()
    }
}
