import AppKit
import SwiftUI
import TaskbarCore

@MainActor struct ShelfCategoryAppTable: NSViewRepresentable {
    let applications: [ShelfApplication]
    let data: ShelfCategoryManagerData
    let showsGroups: Bool
    let customCategories: Bool
    @Binding var selection: Set<String>
    let drag: ShelfCategoryManagerDrag
    let canDrag: Bool
    let enabled: Bool
    let label: String
    let iconForApp: (ShelfApplication) -> NSImage?
    let moveApp: (String, String) -> Void
    let toggleVisibility: (String, Bool) -> Void
    func makeNSView(context: Context) -> ShelfCategoryDragSource { ShelfCategoryDragSource() }
    func updateNSView(_ view: ShelfCategoryDragSource, context: Context) { view.update(self) }
}

@MainActor private final class ShelfCategoryRowInput: NSView {
    var appID: String
    var pressed: (String, NSEvent) -> Void
    var dragged: (String, NSEvent) -> Void
    var released: (String, NSEvent) -> Void
    init(id: String, pressed: @escaping (String,NSEvent) -> Void,
         dragged: @escaping (String,NSEvent) -> Void, released: @escaping (String,NSEvent) -> Void) {
        appID = id; self.pressed = pressed; self.dragged = dragged; self.released = released
        super.init(frame:.zero); setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pressed(appID,event) }
    override func mouseDragged(with event: NSEvent) { dragged(appID,event) }
    override func mouseUp(with event: NSEvent) { released(appID,event) }
}

@MainActor private struct ShelfCategoryRowInputView: NSViewRepresentable {
    let id: String
    let pressed: (String,NSEvent) -> Void
    let dragged: (String,NSEvent) -> Void
    let released: (String,NSEvent) -> Void
    func makeNSView(context: Context) -> ShelfCategoryRowInput {
        ShelfCategoryRowInput(id:id,pressed:pressed,dragged:dragged,released:released)
    }
    func updateNSView(_ view: ShelfCategoryRowInput, context: Context) {
        view.appID = id; view.pressed = pressed; view.dragged = dragged; view.released = released
    }
}

@MainActor private final class ShelfCategoryAppIcons {
    private var images: [String: NSImage] = [:]
    func image(_ app: ShelfApplication, shared: (ShelfApplication) -> NSImage?) -> NSImage {
        if let image = images[app.id] { return image }
        if let sharedImage = shared(app) {
            images[app.id] = sharedImage
            return sharedImage
        }
        let pixels = 56
        let rendered: NSImage = autoreleasepool {
            guard FileManager.default.fileExists(atPath: app.url.path),
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: pixels * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return NSWorkspace.shared.icon(forFile: app.url.path)
            }
            let icon = NSWorkspace.shared.icon(forFile: app.url.path)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            icon.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .copy, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            guard let cg = context.makeImage() else { return icon }
            return NSImage(cgImage: cg, size: NSSize(width: 28, height: 28))
        }
        images[app.id] = rendered
        return rendered
    }
}

@MainActor private struct ShelfCategoryAppList: View {
    let owner: ShelfCategoryAppTable
    let icons: ShelfCategoryAppIcons
    let focusRequest: UInt64
    let pressed: (String,NSEvent) -> Void
    let dragged: (String,NSEvent) -> Void
    let released: (String,NSEvent) -> Void
    @State private var hoveredID: String?
    @FocusState private var focused: Bool
    var body: some View {
        List(selection:owner.$selection) {
            ForEach(owner.applications,id:\.id) { app in
                let isHidden = owner.data.hiddenApplications.contains(app.id)
                let isHovered = hoveredID == app.id
                HStack(spacing:8) {
                    HStack(spacing:10) {
                        Image(nsImage:icons.image(app, shared: owner.iconForApp)).resizable().frame(width:28,height:28).accessibilityHidden(true)
                        Text(app.name).lineLimit(1).help(app.name)
                        Spacer(minLength:8)
                    }
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
                    .contentShape(Rectangle())
                    .overlay {
                        if owner.canDrag && owner.enabled {
                            ShelfCategoryRowInputView(id:app.id,pressed:pressed,dragged:dragged,released:released)
                                .frame(maxWidth:.infinity,maxHeight:.infinity)
                        }
                    }
                    .accessibilityElement(children:.combine)
                    .accessibilityIdentifier("category-app-"+app.id)
                    if owner.customCategories, let rawGroup = owner.data.groupName(for:app.id) {
                        let currentID = owner.data.layout.assignments[app.id]
                        let currentGroup = currentID == ShelfCategoryLayout.otherID ? L10n.tr("Other") : rawGroup
                        Menu {
                            ForEach(owner.data.layout.groups.filter { $0.id != currentID }) { target in
                                Button(target.displayName) { owner.moveApp(app.id,target.id) }
                            }
                        } label: {
                            HStack(spacing:3) {
                                Text(currentGroup).lineLimit(1)
                                Image(systemName:"chevron.up.chevron.down").font(.system(size:9,weight:.semibold))
                            }
                            .font(.system(size:12))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal,6).padding(.vertical,3)
                            .background(RoundedRectangle(cornerRadius:5,style:.continuous).fill(Color.primary.opacity(isHovered ? 0.06 : 0)))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .disabled(!owner.enabled)
                        .accessibilityLabel(L10n.fmt("Category for %@: %@", app.name, currentGroup))
                    } else if owner.showsGroups, let rawGroup = owner.data.groupName(for:app.id) {
                        let group = owner.data.layout.assignments[app.id] == ShelfCategoryLayout.otherID ? L10n.tr("Other") : rawGroup
                        Text(group).font(.system(size:12)).foregroundStyle(.secondary)
                            .lineLimit(1).frame(maxWidth:130,alignment:.trailing)
                    }
                    Button {
                        owner.toggleVisibility(app.id,!isHidden)
                    } label: {
                        Image(systemName:isHidden ? "eye.slash" : "eye")
                            .font(.system(size:12))
                            .foregroundStyle(isHidden ? .primary : .secondary)
                            .frame(width:24,height:24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .opacity(isHidden || isHovered ? 1 : 0)
                    .allowsHitTesting(isHidden || isHovered)
                    .disabled(!owner.enabled)
                    .help(isHidden ? L10n.tr("Show in App Panel") : L10n.tr("Hide from App Panel"))
                    .accessibilityLabel(isHidden ? L10n.fmt("Show %@ in App Panel", app.name) : L10n.fmt("Hide %@ from App Panel", app.name))
                    .accessibilityIdentifier("category-app-visibility-"+app.id)
                }
                .frame(height:40)
                .onHover { inside in
                    if inside { hoveredID = app.id }
                    else if hoveredID == app.id { hoveredID = nil }
                }
                .tag(app.id)
            }
        }.listStyle(.inset).scrollContentBackground(.hidden).disabled(!owner.enabled)
            .accessibilityLabel(owner.label).focused($focused)
            .onChange(of:focusRequest) { _,_ in focused = true }
    }
}

/// SwiftUI owns row rendering, keyboard selection, scrolling and accessibility.
/// In Custom mode the native adapter owns each pointer sequence from its down
/// event, so starting a system drag cannot strand the List's own tracking loop.
@MainActor final class ShelfCategoryDragSource: NSView, NSDraggingSource {
    private var owner: ShelfCategoryAppTable?
    private var host: NSHostingView<ShelfCategoryAppList>?
    private let icons = ShelfCategoryAppIcons()
    private var focusRequest: UInt64 = 0
    private var selectionAnchor: String?
    private var down: (id:String,event:NSEvent,clickSelection:Set<String>)?
    private var sessionDrag: ShelfCategoryManagerDrag?
    var isDragging: Bool { sessionDrag != nil }
    override var isFlipped: Bool { true }
    override init(frame: NSRect) { super.init(frame:frame); setAccessibilityElement(false) }
    convenience init() { self.init(frame:.zero) }
    required init?(coder: NSCoder) { fatalError() }
    func update(_ owner: ShelfCategoryAppTable) {
        self.owner = owner; render(owner)
        if !owner.enabled || !owner.canDrag { down = nil }
    }
    private func render(_ owner: ShelfCategoryAppTable) {
        let content = ShelfCategoryAppList(owner:owner,icons:icons,focusRequest:focusRequest,
            pressed:{ [weak self] in self?.pressed($0,event:$1) },
            dragged:{ [weak self] in self?.dragged($0,event:$1) },
            released:{ [weak self] in self?.released($0,event:$1) })
        if let host { host.rootView = content }
        else {
            let view = NSHostingView(rootView:content); view.sizingOptions = []
            view.frame = bounds; view.autoresizingMask = [.width,.height]; addSubview(view); host = view
        }
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); down = nil }
    private func pressed(_ id: String, event: NSEvent) {
        guard !isDragging, let owner, owner.enabled, owner.canDrag,
              let index = owner.applications.firstIndex(where:{ $0.id == id }) else { return }
        let current = owner.selection
        let command = event.modifierFlags.contains(.command), shift = event.modifierFlags.contains(.shift)
        var clicked: Set<String>
        if shift {
            let anchorID = current.count == 1 ? current.first : selectionAnchor
            let anchor = owner.applications.firstIndex(where:{ $0.id == anchorID }) ?? index
            selectionAnchor = owner.applications[anchor].id
            let range = Set(owner.applications[min(anchor,index)...max(anchor,index)].map(\.id))
            clicked = command ? current.union(range) : range
            owner.selection = clicked
        } else {
            selectionAnchor = id
            clicked = command ? current.symmetricDifference([id]) : [id]
            // Preserve an existing batch while deciding between click and drag.
            if !current.contains(id) { owner.selection = command ? clicked : [id] }
        }
        down = (id,event,clicked)
        focusRequest &+= 1; render(owner)
    }
    private func released(_ id: String, event: NSEvent) {
        guard let down else { return }
        self.down = nil
        guard down.id == id, let owner, owner.enabled, owner.applications.contains(where:{ $0.id == id }) else { return }
        owner.selection = down.clickSelection
    }
    private func dragged(_ id: String, event: NSEvent) {
        guard !isDragging, let down, down.id == id, let owner, owner.enabled, owner.canDrag, !owner.drag.pending,
              owner.applications.contains(where:{ $0.id == id }),
              hypot(event.locationInWindow.x-down.event.locationInWindow.x,event.locationInWindow.y-down.event.locationInWindow.y) >= 4 else { return }
        self.down = nil
        let selected = owner.selection.contains(id) ? owner.selection : [id]
        let apps = owner.applications.filter { selected.contains($0.id) }
        guard let data = owner.drag.data(apps.map(\.id)) else { return }
        let item = NSPasteboardItem(); item.setData(data,forType:.init(ShelfCategoryManagerDrag.type))
        let image = ShelfManagerDragArtwork.image(title:apps.count == 1 ? apps[0].name : L10n.fmt("%lld apps", apps.count),
                                                  icons:apps.prefix(3).map { icons.image($0, shared: owner.iconForApp) },appearance:effectiveAppearance)
        let dragging = NSDraggingItem(pasteboardWriter:item), point = convert(event.locationInWindow,from:nil)
        dragging.setDraggingFrame(NSRect(x:point.x-18,y:point.y-23,width:image.size.width,height:image.size.height),contents:image)
        sessionDrag = owner.drag
        beginDraggingSession(with:[dragging],event:event,source:self)
    }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        sessionDrag?.finishSession(); sessionDrag = nil; down = nil
    }
}
@MainActor enum ShelfManagerDragArtwork {
    static func image(title: String, icons: [NSImage], appearance: NSAppearance) -> NSImage {
        let content = HStack(spacing:10) {
            ZStack(alignment:.leading) {
                ForEach(Array(icons.prefix(3).enumerated()),id:\.offset) { index,icon in
                    Image(nsImage:icon).resizable().frame(width:30,height:30)
                        .offset(x:CGFloat(index)*9).zIndex(Double(3-index))
                }
            }.frame(width:30+CGFloat(max(0,min(3,icons.count)-1))*9,height:30)
            Text(title).font(.system(size:13,weight:.medium)).lineLimit(1).frame(maxWidth:220)
        }.padding(.horizontal,10).frame(minWidth:150).frame(height:46)
            .background(RoundedRectangle(cornerRadius:11).fill(Color(nsColor:.windowBackgroundColor).opacity(0.96)))
            .overlay(RoundedRectangle(cornerRadius:11).strokeBorder(Color(nsColor:.separatorColor).opacity(0.45)))
            .environment(\.colorScheme,appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? .dark : .light)
        return ImageRenderer(content:content).nsImage!
    }
}
