import AppKit
import SwiftUI

@MainActor private final class ShelfManagerTable: NSTableView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor struct ShelfCategoryAppTable: NSViewRepresentable {
    let applications: [ShelfApplication]
    let data: ShelfCategoryManagerData
    let showsGroups: Bool
    @Binding var selection: Set<String>
    let drag: ShelfCategoryManagerDrag
    let canDrag: Bool
    let enabled: Bool
    let label: String
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true
        let table = ShelfManagerTable()
        let column = NSTableColumn(identifier:.init("application"))
        table.addTableColumn(column); table.headerView = nil
        table.allowsMultipleSelection = true; table.allowsEmptySelection = true
        table.rowHeight = 40; table.intercellSpacing = .zero; table.style = .inset
        table.backgroundColor = .clear; table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.setDraggingSourceOperationMask(.move,forLocal:true)
        table.setDraggingSourceOperationMask([],forLocal:false)
        table.delegate = context.coordinator; table.dataSource = context.coordinator
        scroll.documentView = table
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        let coordinator = context.coordinator
        let changed = coordinator.owner.applications != applications || coordinator.owner.data.names != data.names
            || coordinator.owner.data.layout.assignments != data.layout.assignments
            || coordinator.owner.data.hiddenApplications != data.hiddenApplications || coordinator.owner.showsGroups != showsGroups
        coordinator.owner = self
        table.setAccessibilityLabel(label); table.setAccessibilityIdentifier("category-app-list")
        table.isEnabled = enabled
        coordinator.syncing = true
        if !coordinator.configured || changed || table.numberOfRows != applications.count { table.reloadData() }
        coordinator.configured = true
        let rows = IndexSet(applications.indices.filter { selection.contains(applications[$0].id) })
        if table.selectedRowIndexes != rows { table.selectRowIndexes(rows,byExtendingSelection:false) }
        coordinator.syncing = false
    }
    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var owner: ShelfCategoryAppTable
        var syncing = false
        var configured = false
        private var icons: [String:NSImage] = [:]
        private var dragIDs: [String] = []
        init(_ owner: ShelfCategoryAppTable) { self.owner = owner }
        func numberOfRows(in tableView: NSTableView) -> Int { owner.applications.count }
        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !syncing, let table = notification.object as? NSTableView else { return }
            owner.selection = Set(table.selectedRowIndexes.compactMap { owner.applications.indices.contains($0) ? owner.applications[$0].id : nil })
        }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard owner.applications.indices.contains(row) else { return nil }
            let app = owner.applications[row]
            let id = NSUserInterfaceItemIdentifier("application-cell")
            let cell = (tableView.makeView(withIdentifier:id,owner:self) as? ShelfManagerAppCell) ?? ShelfManagerAppCell()
            cell.identifier = id
            if icons[app.id] == nil { icons[app.id] = NSWorkspace.shared.icon(forFile:app.url.path) }
            cell.configure(app,icon:icons[app.id],group:owner.showsGroups ? owner.data.groupName(for:app.id) : nil,
                           hidden:owner.data.hiddenApplications.contains(app.id))
            return cell
        }
        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard owner.canDrag, !owner.drag.pending, owner.applications.indices.contains(row) else { return nil }
            let indices = tableView.selectedRowIndexes.contains(row) ? tableView.selectedRowIndexes : IndexSet(integer:row)
            guard row == indices.first else { return nil }
            dragIDs = indices.compactMap { owner.applications.indices.contains($0) ? owner.applications[$0].id : nil }
            guard let data = owner.drag.data(dragIDs,reuse:true) else { return nil }
            let item = NSPasteboardItem(); item.setData(data,forType:.init(ShelfCategoryManagerDrag.type)); return item
        }
        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
            let apps = dragIDs.compactMap { id in owner.applications.first { $0.id == id } }
            let images = apps.prefix(3).map { app in icons[app.id] ?? NSWorkspace.shared.icon(forFile:app.url.path) }
            let image = ShelfManagerDragArtwork.image(title:apps.count == 1 ? apps[0].name : "\(apps.count) apps",icons:images,appearance:tableView.effectiveAppearance)
            session.enumerateDraggingItems(options:[],for:nil,classes:[NSPasteboardItem.self],searchOptions:[:]) { item,_,_ in
                item.setDraggingFrame(NSRect(origin:item.draggingFrame.origin,size:image.size),contents:image)
            }
        }
        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            owner.drag.finishSession(); dragIDs = []
        }
    }
}

@MainActor enum ShelfManagerDragArtwork {
    static func image(title: String, icons: [NSImage], appearance: NSAppearance) -> NSImage {
        let count = min(3,icons.count), iconWidth = CGFloat(max(1,count)-1)*9+30
        let font = NSFont.systemFont(ofSize:13,weight:.medium)
        let width = min(300,max(150,ceil((title as NSString).size(withAttributes:[.font:font]).width)+iconWidth+38))
        let image = NSImage(size:NSSize(width:width,height:46))
        appearance.performAsCurrentDrawingAppearance {
            image.lockFocus()
            let card = NSBezierPath(roundedRect:NSRect(origin:.zero,size:image.size).insetBy(dx:0.5,dy:0.5),xRadius:11,yRadius:11)
            NSColor.windowBackgroundColor.withAlphaComponent(0.96).setFill(); card.fill()
            NSColor.separatorColor.withAlphaComponent(0.45).setStroke(); card.lineWidth = 1; card.stroke()
            for index in (0..<count).reversed() {
                icons[index].draw(in:NSRect(x:10+CGFloat(index)*9,y:8,width:30,height:30),from:.zero,operation:.sourceOver,fraction:1)
            }
            let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingTail
            (title as NSString).draw(in:NSRect(x:20+iconWidth,y:14,width:width-iconWidth-30,height:18),withAttributes:[.font:font,.foregroundColor:NSColor.labelColor,.paragraphStyle:paragraph])
            image.unlockFocus()
        }
        return image
    }
}

@MainActor private final class ShelfManagerAppCell: NSTableCellView {
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString:"")
    private let group = NSTextField(labelWithString:"")
    private let hiddenIcon = NSImageView()
    override init(frame: NSRect) {
        super.init(frame:frame)
        icon.imageScaling = .scaleProportionallyUpOrDown
        name.font = .systemFont(ofSize:13); name.lineBreakMode = .byTruncatingTail
        group.font = .systemFont(ofSize:12); group.textColor = .secondaryLabelColor
        group.lineBreakMode = .byTruncatingTail; group.alignment = .right
        hiddenIcon.image = NSImage(systemSymbolName:"eye.slash",accessibilityDescription:"Hidden from App Panel")
        hiddenIcon.contentTintColor = .secondaryLabelColor
        [icon,name,group,hiddenIcon].forEach { addSubview($0) }
        textField = name; imageView = icon
    }
    convenience init() { self.init(frame:.zero) }
    required init?(coder: NSCoder) { fatalError() }
    func configure(_ app: ShelfApplication, icon image: NSImage?, group groupName: String?, hidden: Bool) {
        icon.image = image; name.stringValue = app.name; name.toolTip = app.name
        name.setAccessibilityIdentifier("category-app-"+app.id)
        group.stringValue = groupName ?? ""; group.toolTip = groupName
        group.isHidden = groupName == nil; hiddenIcon.isHidden = !hidden
        needsLayout = true
    }
    override func layout() {
        super.layout()
        icon.frame = NSRect(x:6,y:(bounds.height-28)/2,width:28,height:28)
        let groupWidth = group.isHidden ? 0 : min(130,bounds.width*0.34)
        group.frame = NSRect(x:bounds.width-groupWidth-8,y:(bounds.height-18)/2,width:groupWidth,height:18)
        let hiddenWidth: CGFloat = hiddenIcon.isHidden ? 0 : 22
        let nameWidth = max(20,bounds.width-groupWidth-hiddenWidth-58)
        name.frame = NSRect(x:44,y:(bounds.height-20)/2,width:nameWidth,height:20)
        hiddenIcon.frame = NSRect(x:name.frame.maxX+2,y:(bounds.height-16)/2,width:16,height:16)
    }
}
