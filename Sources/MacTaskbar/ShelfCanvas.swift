import AppKit
import TaskbarCore

struct ShelfTileContent {
    let id: String
    let name: String
    let detail: String
    let folder: Bool
    let available: Bool
    var artwork: [CGImage] = []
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

final class ShelfSearchField: NSSearchField {
    let editor = ShelfSearchEditor()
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
    var width: CGFloat = 712
    var height: CGFloat = 404
    var columns = 7
    var rows = 4
    var count = 0
    func slot(for index: Int) -> Int { index }
    func page(for index: Int) -> Int { index/capacity }
    func range(for page: Int) -> Range<Int> {
        let lower = max(0,page)*capacity
        return min(count,lower)..<min(count,lower+capacity)
    }
    var capacity: Int { max(1,columns*rows) }
    var pageCount: Int { max(1,(count+capacity-1)/capacity) }
    override var collectionViewContentSize: NSSize { NSSize(width: width*CGFloat(pageCount),height: height) }
    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard indexPath.item < count else { return nil }
        let index = indexPath.item, page = page(for: index), slot = slot(for: index)%capacity
        let attr = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attr.frame = NSRect(x: CGFloat(page)*width+CGFloat(slot%columns)*width/CGFloat(columns),y: CGFloat(slot/columns)*height/CGFloat(rows),width: width/CGFloat(columns),height: height/CGFloat(rows))
        return attr
    }
    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard count > 0, width > 0 else { return [] }
        let visible = collectionView?.enclosingScrollView?.documentVisibleRect ?? rect
        let center = max(0,min(pageCount-1,Int((visible.minX/width).rounded())))
        let first = range(for: max(0,center-1)).lowerBound
        let last = range(for: min(pageCount-1,center+1)).upperBound
        guard first < last else { return [] }
        return (first..<last).compactMap { layoutAttributesForItem(at: IndexPath(item: $0,section: 0)) }
    }
    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool { false }
}

final class ShelfScrollView: NSScrollView {
    weak var canvas: ShelfCanvas?
    override func scrollWheel(with event: NSEvent) { canvas?.wheel(event) }
}

final class ShelfCollection: NSCollectionView {
    weak var canvas: ShelfCanvas?
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { if canvas?.key(event) != true { super.keyDown(with: event) } }
    override func scrollWheel(with event: NSEvent) { canvas?.wheel(event) }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { canvas?.dragUpdate(sender) ?? [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { canvas?.dragUpdate(sender) ?? [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { canvas?.clearDrop() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { canvas?.validDrag(sender) == true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { canvas?.drop(sender) == true }
}

// The background is a retained, noninteractive root page, not a second live grid.
final class ShelfRootBackdrop: NSView {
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

final class ShelfTile: NSView, NSDraggingSource {
    weak var canvas: ShelfCanvas?
    var content: ShelfTileContent?
    var chosen = false { didSet { if oldValue != chosen { setAccessibilitySelected(chosen); needsDisplay = true } } }
    var folderTarget = false { didSet { if oldValue != folderTarget { needsDisplay = true } } }
    var pressed = false { didSet { if oldValue != pressed { needsDisplay = true } } }
    private var origin: NSPoint?
    private var dragStarted = false
    override var isFlipped: Bool { true }
    override var allowsVibrancy: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override init(frame: NSRect) {
        super.init(frame: frame); wantsLayer = true; setAccessibilityElement(true); setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        guard let item = content else { return }
        if folderTarget {
            NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
            NSBezierPath(roundedRect: NSRect(x: (bounds.width-64)/2,y: 3,width: 64,height: 64),xRadius: 14,yRadius: 14).fill()
        }
        if chosen && canvas?.keyboardFocusVisible == true {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let ring = NSBezierPath(roundedRect: NSRect(x: (bounds.width-62)/2,y: 4,width: 62,height: 62),xRadius: 13,yRadius: 13)
            ring.lineWidth = 1.5; ring.stroke()
        }
        let art = NSRect(x: (bounds.width-56)/2,y: 7,width: 56,height: 56)
        if item.folder {
            NSColor.quaternaryLabelColor.setFill(); NSBezierPath(roundedRect: art,xRadius: 12,yRadius: 12).fill()
            for (i,image) in item.artwork.prefix(4).enumerated() {
                NSImage(cgImage: image,size: .zero).draw(in: NSRect(x: art.minX+5+CGFloat(i%2)*24,y: art.minY+5+CGFloat(i/2)*24,width: 22,height: 22),from: .zero,operation: .sourceOver,fraction: 1,respectFlipped: true,hints: nil)
            }
        } else if let image = item.artwork.first {
            NSImage(cgImage: image,size: .zero).draw(in: art,from: .zero,operation: .sourceOver,fraction: item.available ? 1 : 0.45,respectFlipped: true,hints: nil)
        } else {
            NSColor.quaternaryLabelColor.setFill(); NSBezierPath(roundedRect: art.insetBy(dx: 4,dy: 4),xRadius: 10,yRadius: 10).fill()
            let mark = item.available ? "·" : "?"
            (mark as NSString).draw(in: art.insetBy(dx: 20,dy: 13),withAttributes: [.font:NSFont.systemFont(ofSize: 24),.foregroundColor:NSColor.secondaryLabelColor])
        }
        if pressed {
            NSColor.black.withAlphaComponent(0.18).setFill()
            NSBezierPath(roundedRect: art.insetBy(dx: 4,dy: 4),xRadius: 10,yRadius: 10).fill()
        }
        let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center; paragraph.lineBreakMode = .byTruncatingTail
        (item.name as NSString).draw(with: NSRect(x: 4,y: 68,width: bounds.width-8,height: min(34,bounds.height-69)),options: [.usesLineFragmentOrigin,.truncatesLastVisibleLine],attributes: [.font:NSFont.systemFont(ofSize: 12),.foregroundColor:item.available || item.folder ? NSColor.labelColor : NSColor.secondaryLabelColor,.paragraphStyle:paragraph])
    }
    func configure(_ value: ShelfTileContent, canvas: ShelfCanvas) {
        if let old = content, old.id == value.id, old.name == value.name, old.detail == value.detail, old.available == value.available,
           old.artwork.count == value.artwork.count, zip(old.artwork,value.artwork).allSatisfy({ $0 === $1 }) { self.canvas = canvas; return }
        pressed = false; content = value; self.canvas = canvas
        setAccessibilityIdentifier("shelf-item-"+value.id)
        setAccessibilityLabel(value.name)
        setAccessibilityHelp(value.detail + (canvas.searching ? ". Organization is available in the context menu; search result dragging is disabled." : ""))
        toolTip = value.name + (value.available || value.folder ? "" : " — Unavailable")
        needsDisplay = true
    }
    func applyArtwork(_ images: [CGImage]) {
        guard let old = content else { return }
        guard old.artwork.count != images.count || !zip(old.artwork,images).allSatisfy({ $0 === $1 }) else { return }
        content?.artwork = images; needsDisplay = true
    }
    override func accessibilityPerformPress() -> Bool {
        guard let id = content?.id else { return false }; canvas?.activate?(id); return true
    }
    override func accessibilityPerformShowMenu() -> Bool {
        guard let id = content?.id, let menu = canvas?.contextMenuForItem?(id) else { return false }
        menu.popUp(positioning: nil,at: NSPoint(x: 0,y: bounds.maxY),in: self); return true
    }
    override func mouseDown(with event: NSEvent) {
        guard let id = content?.id else { return }
        origin = event.locationInWindow; dragStarted = false; pressed = true
        canvas?.keyboardFocusVisible = false
        canvas?.arm(id); window?.makeFirstResponder(canvas?.collection)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let origin, let id = content?.id, !dragStarted,
              hypot(event.locationInWindow.x-origin.x,event.locationInWindow.y-origin.y) >= 5,
              let nonce = canvas?.beginDrag?(id) else { return }
        dragStarted = true; pressed = false
        let item = NSPasteboardItem(); item.setString(id,forType: ShelfCanvas.dragType); item.setString(nonce.uuidString,forType: ShelfCanvas.nonceType)
        let dragging = NSDraggingItem(pasteboardWriter: item)
        let image = NSImage(size: bounds.size,flipped: true) { [weak self] _ in self?.draw(.zero); return true }
        dragging.setDraggingFrame(bounds,contents: image)
        let session = beginDraggingSession(with: [dragging],event: event,source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }
    override func mouseUp(with event: NSEvent) {
        defer { origin = nil; pressed = false }
        guard !dragStarted, let id = content?.id else { return }
        canvas?.release(id,inside: bounds.contains(convert(event.locationInWindow,from: nil)))
    }
    override func rightMouseDown(with event: NSEvent) {
        guard let id = content?.id, let menu = canvas?.contextMenuForItem?(id) else { return }; canvas?.keyboardFocusVisible = false; canvas?.select(id)
        NSMenu.popUpContextMenu(menu,with: event,for: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { context == .withinApplication ? .move : [] }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { canvas?.endDrag?(); canvas?.clearDrop() }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
}

final class ShelfCell: NSCollectionViewItem {
    override func loadView() { view = ShelfTile(frame: NSRect(x: 0,y: 0,width: 100,height: 104)) }
}

@MainActor final class ShelfCanvas: NSView, NSCollectionViewDataSource, NSSearchFieldDelegate {
    static let dragType = NSPasteboard.PasteboardType("app.mactaskbar.shelf.identity")
    static let nonceType = NSPasteboard.PasteboardType("app.mactaskbar.shelf.nonce")
    let material = MaterialSurface()
    let search = ShelfSearchField()
    let settingsButton = NSButton()
    let rootBackdrop = ShelfRootBackdrop()
    let folderSurface = NSView()
    let heading = NSButton(title: "",target: nil,action: nil)
    let rename = NSTextField()
    let scroll = ShelfScrollView()
    private(set) var collection = ShelfCollection()
    private(set) var pageLayout = ShelfPageLayout()
    let errorLabel = NSTextField(labelWithString: "")
    let retry = NSButton(title: "Retry",target: nil,action: nil)
    let empty = NSTextField(labelWithString: "Loading applications…")
    private let marker = NSView()
    private var indicators: [ShelfPageDot] = []
    private(set) var items: [ShelfTileContent] = []
    var draggingProjection = false
    private var pendingProjectionReset = false
    var configuration = ShelfConfiguration() { didSet { if oldValue != configuration { laidOutSize = .zero; needsLayout = true } } }
    var offset = 0.0
    var targetPage = 0
    var settledPage = 0
    var keyboardFocusVisible = false { didSet { if oldValue != keyboardFocusVisible { collection.visibleItems().forEach { $0.view.needsDisplay = true } } } }
    var folderPresented: Bool { scope != nil && !searching }
    private var folderFrame = NSRect.zero
    var selected: String?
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
    var commitDrop: ((String,String?,Int,String?) -> Bool)?
    var contextMenuForItem: ((String) -> NSMenu)?
    var renameFolder: (() -> Void)?
    var renameCommit: ((String) -> Void)?
    var renameEvent: ((String) -> Void)?
    var retryAction: (() -> Void)?
    var geometryChanged: (() -> Void)?
    var openSettings: (() -> Void)?
    private var hoverIdentity: String?
    private var hoverStart = 0.0
    private var armedTarget: String?
    private var insertion = 0
    private var edge = 0
    private var edgeStart = 0.0
    private var edgeRepeat = false
    private var dropTimer: Timer?
    private var latestDrag: NSDraggingInfo?
    private var laidOutSize = NSSize.zero
    private var laidOutScope: String?
    private var laidOutSearching = false
    private var laidOutCount = -1
    private var renameSession: UInt64 = 0
    override var isFlipped: Bool { true }
    var capacity: Int { pageLayout.capacity }
    var pages: Int { pageLayout.pageCount }
    override init(frame: NSRect) {
        super.init(frame: frame); wantsLayer = true
        material.material = .menu
        search.placeholderString = "Search"; search.delegate = self; search.focusRingType = .none
        search.setAccessibilityIdentifier("shelf-search"); search.setAccessibilityLabel("Search apps")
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
        rootBackdrop.wantsLayer = true; rootBackdrop.alphaValue = 0.22; rootBackdrop.isHidden = true
        rootBackdrop.setAccessibilityElement(false); rootBackdrop.setAccessibilityHidden(true)
        folderSurface.wantsLayer = true; folderSurface.isHidden = true
        folderSurface.layer?.cornerRadius = 16
        registerForDraggedTypes([Self.dragType])
        rename.delegate = self; rename.isHidden = true; rename.setAccessibilityLabel("Folder name")
        collection.canvas = self; collection.collectionViewLayout = pageLayout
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
        marker.wantsLayer = true; marker.layer?.backgroundColor = NSColor.controlAccentColor.cgColor; marker.isHidden = true; marker.setAccessibilityElement(false)
        [material,rootBackdrop,folderSurface,search,settingsButton,heading,rename,scroll,errorLabel,retry,empty,marker].forEach { addSubview($0) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        guard bounds.size != laidOutSize || scope != laidOutScope || searching != laidOutSearching || items.count != laidOutCount else { return }
        laidOutSize = bounds.size; laidOutScope = scope; laidOutSearching = searching; laidOutCount = items.count
        material.frame = bounds; material.setShape(radius: TaskbarStyle.panelCornerRadius)
        let searchWidth = min(260,max(80,bounds.width-120))
        search.frame = NSRect(x: (bounds.width-searchWidth)/2,y: 22,width: searchWidth,height: 28)
        settingsButton.frame = NSRect(x: search.frame.maxX+8,y: search.frame.minY,width: 28,height: 28)
        let folderWidth = max(120,bounds.width-80)
        let folderColumns = max(1,min(configuration.columns,Int((folderWidth-32)/72)))
        let folderRows = max(1,min(3,(items.count+folderColumns-1)/folderColumns))
        let folderHeight = min(max(160,bounds.height-182),CGFloat(folderRows)*96+96)
        folderFrame = NSRect(x: 40,y: (bounds.height-folderHeight)/2+12,width: folderWidth,height: folderHeight)
        folderSurface.frame = folderFrame
        heading.frame = NSRect(x: folderFrame.minX+20,y: folderFrame.minY+14,width: folderFrame.width-40,height: 26)
        rename.frame = heading.frame
        let oldCapacity = capacity
        scroll.frame = folderPresented
            ? NSRect(x: folderFrame.minX+16,y: folderFrame.minY+56,width: max(88,folderFrame.width-32),height: max(96,folderFrame.height-96))
            : NSRect(x: 24,y: 76,width: max(88,bounds.width-48),height: max(96,bounds.height-124))
        pageLayout.width = scroll.bounds.width; pageLayout.height = scroll.bounds.height
        pageLayout.columns = max(1,min(configuration.columns,Int(scroll.bounds.width/72)))
        pageLayout.rows = max(1,min(folderPresented ? 3 : configuration.rows,Int(scroll.bounds.height/84)))
        pageLayout.invalidateLayout(); collection.frame.size = pageLayout.collectionViewContentSize
        errorLabel.frame = NSRect(x: 24,y: bounds.height-29,width: max(30,bounds.width-104),height: 20)
        retry.frame = NSRect(x: bounds.width-76,y: bounds.height-31,width: 52,height: 24)
        empty.frame = NSRect(x: 24,y: scroll.frame.minY+24,width: bounds.width-48,height: 40)
        layoutIndicators(); setOffset(offset)
        if oldCapacity != capacity { geometryChanged?() }
    }
    func style(_ style: TaskbarStyle) {
        appearance = style.appearance; material.appearance = style.appearance; material.tintColor = style.tintColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            folderSurface.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            folderSurface.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.25).cgColor
        }
        folderSurface.layer?.borderWidth = 0.5
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        material.isHidden = opaque
        layer?.backgroundColor = opaque ? NSColor.windowBackgroundColor.cgColor : NSColor.clear.cgColor
        layer?.cornerRadius = TaskbarStyle.panelCornerRadius; layer?.cornerCurve = .continuous
        layer?.borderWidth = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 2 : 0.5
        layer?.borderColor = NSColor.separatorColor.cgColor
    }
    func project(_ values: [ShelfTileContent], scope: String?, title: String, searching: Bool, selection: String?) {
        if scope != nil && self.scope == nil && !self.searching { retainRootPage() }
        let changed = values.map(\.id) != items.map(\.id)
        items = values; self.scope = scope; self.searching = searching; selected = selection
        rootBackdrop.isHidden = !folderPresented; folderSurface.isHidden = !folderPresented
        heading.isHidden = !folderPresented || !rename.isHidden; heading.title = title
        if scope == nil { rootBackdrop.subviews.forEach { $0.removeFromSuperview() } }
        if !folderPresented && !rename.isHidden { cancelRename() }
        pageLayout.count = items.count; pageLayout.invalidateLayout(); collection.frame.size = pageLayout.collectionViewContentSize
        if draggingProjection && changed {
            // Keep the native drag source attached until AppKit ends the session.
            pendingProjectionReset = true; collection.reloadData()
        } else if changed || pendingProjectionReset {
            pendingProjectionReset = false; replaceProjectionView()
        } else { updateCells() }
        empty.isHidden = !items.isEmpty
        empty.stringValue = searching ? "No matching applications" : "No applications in this view"
        needsLayout = true; layoutSubtreeIfNeeded(); updatePages()
    }
    private func replaceProjectionView() {
        // Scope/search replacement must discard AppKit's old section backing views.
        // Page motion and artwork updates retain this view and its reusable cells.
        let focused = window?.firstResponder === collection
        let layout = ShelfPageLayout()
        layout.width = pageLayout.width; layout.height = pageLayout.height
        layout.columns = pageLayout.columns; layout.rows = pageLayout.rows
        layout.count = items.count
        let replacement = ShelfCollection()
        replacement.canvas = self; replacement.collectionViewLayout = layout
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
            tile.setAccessibilityElement(pageLayout.page(for: path.item) == settledPage)
        }
    }
    private func updateCells() {
        for path in collection.indexPathsForVisibleItems() {
            guard path.item < items.count, let tile = collection.item(at: path)?.view as? ShelfTile else { continue }
            tile.configure(items[path.item],canvas: self); tile.chosen = items[path.item].id == selected
            tile.setAccessibilityElement(pageLayout.page(for: path.item) == settledPage)
        }
    }
    func setOffset(_ value: Double) {
        offset = min(Double(max(0,pages-1)),max(0,value))
        scroll.contentView.scroll(to: NSPoint(x: offset*Double(pageLayout.width),y: 0)); scroll.reflectScrolledClipView(scroll.contentView)
    }
    func updatePages() {
        collection.setAccessibilityValue("Page \(settledPage+1) of \(pages)")
        if indicators.count != pages {
            indicators.forEach { $0.removeFromSuperview() }; indicators = (0..<pages).map { index in
                let button = ShelfPageDot(title: "",target: self,action: #selector(indicatorPressed(_:)))
                button.tag = index; button.isBordered = false; button.setAccessibilityLabel("Page \(index+1) of \(pages)")
                addSubview(button); return button
            }
        }
        for (index,button) in indicators.enumerated() { button.current = index == targetPage; button.setAccessibilityValue(index == settledPage ? "Current page" : "") }
        layoutIndicators(); updateAccessibility()
    }
    private func layoutIndicators() {
        let shown = min(15,indicators.count), start = max(0,min(indicators.count-shown,targetPage-shown/2))
        let width: CGFloat = min(18,max(12,(bounds.width-128)/CGFloat(max(1,shown))))
        for (i,button) in indicators.enumerated() {
            button.isHidden = pages <= 1 || i < start || i >= start+shown
            button.frame = NSRect(x: (bounds.width-CGFloat(shown)*width)/2+CGFloat(i-start)*width,y: folderPresented ? folderFrame.maxY-32 : bounds.height-38,width: width,height: 24)
        }
    }
    func animateScopeChange() {
        guard let layer = scroll.layer else { return }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let opacity = layer.animation(forKey: "shelf-folder-opacity") == nil ? Float(0.68) : (layer.presentation()?.opacity ?? 0.68)
        cancelContentMotion()
        let fade = CABasicAnimation(keyPath: "opacity"); fade.fromValue = opacity; fade.toValue = 1
        fade.duration = reduced ? 0.06 : 0.16; layer.add(fade,forKey: "shelf-folder-opacity")
        if folderPresented {
            for view in [folderSurface,heading] {
                view.wantsLayer = true
                let appearance = CABasicAnimation(keyPath: "opacity"); appearance.fromValue = 0; appearance.toValue = 1
                appearance.duration = reduced ? 0.06 : 0.16; view.layer?.add(appearance,forKey: "shelf-folder-opacity")
            }
        }
    }
    func cancelContentMotion() {
        for view in [scroll,folderSurface,heading,rootBackdrop] {
            view.layer?.removeAnimation(forKey: "shelf-folder-opacity")
        }
    }
    func showError(_ message: String?, retryable: Bool) {
        errorLabel.stringValue = message ?? ""; errorLabel.toolTip = message
        errorLabel.isHidden = message == nil; retry.isHidden = !retryable;
    }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }
    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let cell = collectionView.makeItem(withIdentifier: .init("shelf-cell"),for: indexPath)
        if let tile = cell.view as? ShelfTile { tile.configure(items[indexPath.item],canvas: self); tile.chosen = items[indexPath.item].id == selected; tile.setAccessibilityElement(pageLayout.page(for: indexPath.item) == settledPage) }
        return cell
    }
    func select(_ id: String) { selected = id; selectionChanged?(id); collection.selectionIndexPaths = Set(items.firstIndex(where: { $0.id == id }).map { [IndexPath(item: $0,section: 0)] } ?? []); updateCells() }
    func arm(_ id: String) { armInput?(id); select(id) }
    func release(_ id: String, inside: Bool) { releaseInput?(id,inside) }
    func wheel(_ event: NSEvent) { wheelInput?(event) }
    func key(_ event: NSEvent) -> Bool {
        keyboardFocusVisible = true
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "f" { focusSearch(); return true }
        if event.keyCode == 53 { escape?(); return true }
        if event.keyCode == 48 {
            if event.modifierFlags.contains(.shift) { window?.selectPreviousKeyView(nil) } else { window?.selectNextKeyView(nil) }; return true
        }
        if event.modifierFlags.contains(.command), event.keyCode == 49 { return false }
        if event.keyCode == 36 || event.keyCode == 49 { activateFocused?(); return true }
        if event.keyCode == 121 || event.keyCode == 116 || (event.modifierFlags.contains(.command) && [123,124].contains(event.keyCode)) {
            navigate?(targetPage + ((event.keyCode == 121 || event.keyCode == 124) ? 1 : -1)); return true
        }
        if event.keyCode == 110 || (event.keyCode == 109 && event.modifierFlags.contains(.shift)), let selected, let menu = contextMenuForItem?(selected) { menu.popUp(positioning: nil,at: NSPoint(x: 24,y: 90),in: self); return true }
        guard [123,124,125,126,115,119].contains(event.keyCode), !items.isEmpty else {
            if !event.modifierFlags.intersection([.command,.control]).isEmpty { return false }
            if let characters = event.characters, !characters.isEmpty, characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                keyboardFocusVisible = false; window?.makeFirstResponder(search)
                window?.firstResponder?.keyDown(with: event); return true
            }
            return false
        }
        let current = items.firstIndex { $0.id == selected } ?? min(items.count-1,pageLayout.range(for: targetPage).lowerBound)
        let step = event.keyCode == 123 ? -1 : event.keyCode == 124 ? 1 : event.keyCode == 125 ? pageLayout.columns : -pageLayout.columns
        let index = event.keyCode == 115 ? 0 : event.keyCode == 119 ? items.count-1 : max(0,min(items.count-1,current+step))
        select(items[index].id); navigate?(pageLayout.page(for: index)); return true
    }
    @objc private func showSettings() { openSettings?() }
    func focusSearch(explicit: Bool = true) {
        keyboardFocusVisible = false; search.editor.revealsCaret = explicit
        window?.makeFirstResponder(search); search.selectText(nil)
    }
    var composing: Bool { (window?.firstResponder as? NSTextView)?.hasMarkedText() == true }
    func controlTextDidChange(_ obj: Notification) {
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
        renameSession &+= 1; renameEvent?("begin")
        rename.stringValue = name; rename.isHidden = false; heading.isHidden = true
        let accepted = window?.makeFirstResponder(rename) == true
        // Selecting in the existing editor avoids a second control-level focus request.
        rename.currentEditor()?.selectAll(nil)
        renameEvent?(accepted ? "focusAccepted" : "focusRejected")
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
    override func mouseDown(with event: NSEvent) {
        if folderPresented && !folderFrame.contains(convert(event.locationInWindow,from: nil)) { goBack?() }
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
        rootBackdrop.subviews.forEach { $0.removeFromSuperview() }
        rootBackdrop.frame = scroll.frame
        let range = pageLayout.range(for: settledPage), lower = range.lowerBound, upper = range.upperBound
        for index in lower..<upper {
            guard let attributes = pageLayout.layoutAttributesForItem(at: IndexPath(item: index,section: 0)) else { continue }
            var frame = attributes.frame; frame.origin.x -= CGFloat(settledPage)*pageLayout.width
            let tile = ShelfTile(frame: frame); tile.configure(items[index],canvas: self)
            tile.canvas = nil; tile.setAccessibilityElement(false); rootBackdrop.addSubview(tile)
        }
    }
    @objc private func retryPressed() { retryAction?() }
    func validDrag(_ info: NSDraggingInfo) -> Bool {
        guard !searching, let id = info.draggingPasteboard.string(forType: Self.dragType), let raw = info.draggingPasteboard.string(forType: Self.nonceType), let nonce = UUID(uuidString: raw) else { return false }
        return dragValid?(id,nonce) == true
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
        guard validDrag(info) else { clearDrop(); return [] }
        let point = collection.convert(info.draggingLocation,from: nil)
        let local = scroll.convert(info.draggingLocation,from: nil)
        let now = ProcessInfo.processInfo.systemUptime
        let direction = local.x < 24 ? -1 : local.x > scroll.bounds.width-24 ? 1 : 0
        if direction != edge { edge = direction; edgeStart = now; edgeRepeat = false }
        if edge != 0 && now-edgeStart >= (edgeRepeat ? 0.35 : 0.5) { navigate?(targetPage+edge); edgeStart = now; edgeRepeat = true }
        let path = collection.indexPathForItem(at: point)
        let index = path?.item ?? pageLayout.range(for: targetPage).upperBound
        let attr = path.flatMap { pageLayout.layoutAttributesForItem(at: $0) }
        let id = path.flatMap { $0.item < items.count ? items[$0.item].id : nil }
        let source = info.draggingPasteboard.string(forType: Self.dragType)
        let center = attr?.frame.insetBy(dx: (attr?.frame.width ?? 0)*0.25,dy: (attr?.frame.height ?? 0)*0.25).contains(point) == true
        let sourceIsFolder = items.first(where: { $0.id == source })?.folder == true
        let canNestApp = scope == nil || items.first(where: { $0.id == id })?.folder == true
        let candidate = center && id != source && !sourceIsFolder && canNestApp ? id : nil
        if hoverIdentity != candidate { hoverIdentity = candidate; hoverStart = now; armedTarget = nil }
        if candidate != nil && now-hoverStart >= 0.45 { armedTarget = candidate }
        insertion = min(items.count,index + ((attr != nil && point.x > attr!.frame.midX) ? 1 : 0))
        for path in collection.indexPathsForVisibleItems() {
            (collection.item(at: path)?.view as? ShelfTile)?.folderTarget = path.item < items.count && items[path.item].id == armedTarget
        }
        marker.isHidden = armedTarget != nil
        if let attr {
            let x = point.x > attr.frame.midX ? attr.frame.maxX : attr.frame.minX
            let p = convert(NSPoint(x: x,y: attr.frame.minY),from: collection)
            marker.frame = NSRect(x: p.x-1,y: p.y+4,width: 3,height: attr.frame.height-8)
        } else { marker.isHidden = true }
        // Folder hover opens only after the insertion highlight has been visible.
        if let candidate, items.first(where: { $0.id == candidate })?.folder == true, now-hoverStart >= 0.85 {
            clearDrop(); activate?(candidate)
        }
        return .move
    }
    func drop(_ info: NSDraggingInfo) -> Bool {
        guard validDrag(info), let id = info.draggingPasteboard.string(forType: Self.dragType) else { clearDrop(); return false }
        let result = commitDrop?(id,scope,insertion,armedTarget) == true; clearDrop(); return result
    }
    func clearDrop() {
        dropTimer?.invalidate(); dropTimer = nil; latestDrag = nil; hoverIdentity = nil; armedTarget = nil; edge = 0
        marker.isHidden = true; insertion = 0
        for item in collection.visibleItems() { (item.view as? ShelfTile)?.folderTarget = false }
    }
}
