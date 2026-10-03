import AppKit
import SwiftUI
import TaskbarCore

@MainActor final class ShelfCategoryManagerSelection: ObservableObject {
    @Published var group: String?
}

@MainActor final class ShelfCategoryManagerWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    let selection = ShelfCategoryManagerSelection()
    private let model: SettingsPanelModel
    init(model: SettingsPanelModel) {
        self.model = model
        window = NSWindow(contentRect:NSRect(x:0,y:0,width:760,height:520),
                          styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        super.init()
        window.title = "Category Groups"; window.identifier = .init("category-groups-manager")
        window.isReleasedWhenClosed = false; window.delegate = self
        window.contentMinSize = NSSize(width:680,height:420)
        window.contentViewController = NSHostingController(rootView:
            ShelfCategoryManagerView(model:model,selection:selection,close:{ [weak self] in self?.close() }))
    }
    func show(parent: NSWindow, selecting group: String?) {
        let available = Set(model.categoryGroups.map(\.id))
        selection.group = group.flatMap { available.contains($0) ? $0 : nil }
            ?? selection.group.flatMap { available.contains($0) ? $0 : nil }
            ?? model.categoryGroups.first?.id
        if window.sheetParent == nil { parent.beginSheet(window) }
        window.makeKeyAndOrderFront(nil)
    }
    func close() {
        guard model.controller?.shelf.categoryBusy != true else { return }
        window.sheetParent?.endSheet(window); window.orderOut(nil)
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { close(); return false }
}

@MainActor struct ShelfCategoryManagerView: View {
    @ObservedObject var model: SettingsPanelModel
    @ObservedObject var selection: ShelfCategoryManagerSelection
    let close: () -> Void
    @State private var selectedApps = Set<String>()
    @State private var query = ""
    @State private var nameEditor: String?
    @State private var name = ""
    @State private var pendingDeletion: ShelfCategoryGroup?
    @FocusState private var editingName: Bool
    private var group: ShelfCategoryGroup? { model.categoryGroups.first { $0.id == selection.group } }
    private var apps: [ShelfApplication] { selection.group.map { model.categoryApps(in:$0) } ?? [] }
    private var filteredApps: [ShelfApplication] {
        let value = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return value.isEmpty ? apps : apps.filter { $0.name.localizedStandardContains(value) }
    }
    var body: some View {
        VStack(spacing:0) {
            HSplitView {
                VStack(alignment:.leading,spacing:10) {
                    Text("Groups").font(.headline).padding(.horizontal,12).padding(.top,14)
                    List(model.categoryGroups,selection:$selection.group) { item in
                        HStack {
                            Text(item.name).lineLimit(1).help(item.name)
                            Spacer()
                            Text("\(model.categoryApps(in:item.id).count)").foregroundStyle(.secondary).monospacedDigit()
                        }.tag(item.id).accessibilityIdentifier("category-group-"+item.id)
                    }.listStyle(.sidebar).accessibilityLabel("Category groups")
                    HStack(spacing:8) {
                        Button("New Group") { nameEditor = "new"; name = ""; editingName = true }
                            .accessibilityIdentifier("category-group-new")
                        Spacer()
                        Button { moveGroup(-1) } label: { Image(systemName:"arrow.up") }
                            .help("Move group up").accessibilityLabel("Move group up")
                            .disabled(!canMoveGroup(-1))
                        Button { moveGroup(1) } label: { Image(systemName:"arrow.down") }
                            .help("Move group down").accessibilityLabel("Move group down")
                            .disabled(!canMoveGroup(1))
                    }.padding(.horizontal,12)
                    HStack {
                        Button("Rename…") {
                            guard let group else { return }; nameEditor = group.id; name = group.name; editingName = true
                        }.accessibilityIdentifier("category-group-rename")
                        Button("Delete…") { pendingDeletion = group }
                            .accessibilityIdentifier("category-group-delete")
                    }.disabled(group == nil || group?.id == ShelfCategoryLayout.otherID)
                        .padding(.horizontal,12)
                    if nameEditor != nil {
                        VStack(alignment:.leading,spacing:8) {
                            TextField("Group name",text:$name).textFieldStyle(.roundedBorder)
                                .focused($editingName).onSubmit(saveName)
                                .accessibilityIdentifier("category-group-name")
                            HStack {
                                Button("Cancel") { nameEditor = nil }
                                Spacer()
                                Button(nameEditor == "new" ? "Add" : "Save",action:saveName)
                                    .disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                                    .accessibilityIdentifier("category-group-name-save")
                            }
                        }.padding(.horizontal,12)
                    }
                    Text("Other collects apps without a group.").font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal:false,vertical:true).padding(.horizontal,12).padding(.bottom,12)
                }.frame(minWidth:220,idealWidth:245,maxWidth:290)
                VStack(alignment:.leading,spacing:12) {
                    HStack {
                        Text(group?.name ?? "Select a group").font(.headline).lineLimit(1)
                        Spacer()
                        Text(apps.count == 1 ? "1 app" : "\(apps.count) apps").foregroundStyle(.secondary)
                    }
                    TextField("Search apps in this group",text:$query).textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("category-app-search")
                    List(filteredApps,id:\.id,selection:$selectedApps) { app in
                        ShelfCategoryAppRow(app:app).tag(app.id).accessibilityIdentifier("category-app-"+app.id)
                    }.listStyle(.inset).accessibilityLabel("Apps in selected group")
                        .overlay {
                            if filteredApps.isEmpty {
                                Text(query.isEmpty ? "No apps in this group" : "No matching apps")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    HStack {
                        Text(selectedApps.isEmpty ? "Select apps to move them." : "\(selectedApps.count) selected")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Menu("Move to Group") {
                            ForEach(model.categoryGroups.filter { $0.id != selection.group }) { target in
                                Button(target.name) {
                                    model.changeCategories(.edit(.moveApps(Array(selectedApps),to:target.id))) { success in
                                        if success { selectedApps.removeAll() }
                                    }
                                }
                            }
                        }.disabled(selectedApps.isEmpty).accessibilityIdentifier("category-app-move")
                    }
                }.padding(16).frame(minWidth:380,maxWidth:.infinity,maxHeight:.infinity)
            }.disabled(!model.categoryControlsReady)
            Divider()
            HStack(spacing:14) {
                if let status = model.categoryStatus {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal:false,vertical:true).accessibilityIdentifier("category-manager-status")
                }
                Spacer()
                Button("Done",action:close).keyboardShortcut(.cancelAction)
                    .disabled(model.controller?.shelf.categoryBusy == true).accessibilityIdentifier("category-manager-done")
            }.padding(12)
        }.frame(minWidth:680,minHeight:420)
            .onChange(of:selection.group) { _,_ in selectedApps.removeAll(); query = ""; nameEditor = nil }
            .onChange(of:query) { _,_ in selectedApps.removeAll() }
            .onChange(of:model.revision) { _,_ in
                if !model.categoryGroups.contains(where:{ $0.id == selection.group }) {
                    selection.group = model.categoryGroups.first?.id
                }
                selectedApps.formIntersection(Set(apps.map(\.id)))
            }
            .alert("Delete this group?",isPresented:Binding(get:{ pendingDeletion != nil },set:{ if !$0 { pendingDeletion = nil } })) {
                Button("Cancel",role:.cancel) { pendingDeletion = nil }
                Button("Delete Group",role:.destructive) {
                    if let item = pendingDeletion { model.changeCategories(.edit(.delete(item.id))) }
                    pendingDeletion = nil
                }
            } message: {
                Text("Apps in “\(pendingDeletion?.name ?? "")” will move to Other. New apps will not recreate this group automatically.")
            }
    }
    private func saveName() {
        guard let editor = nameEditor, model.categoryControlsReady else { return }
        let id = editor == "new" ? "category:custom:"+UUID().uuidString : editor
        let change: ShelfCategoryLayout.Change = editor == "new" ? .create(name,id:id) : .rename(id,name)
        model.changeCategories(.edit(change)) { success in
            if success { selection.group = id; nameEditor = nil }
        }
    }
    private func canMoveGroup(_ offset: Int) -> Bool {
        guard let index = model.categoryGroups.firstIndex(where:{ $0.id == selection.group }) else { return false }
        return model.categoryGroups.indices.contains(index+offset)
    }
    private func moveGroup(_ offset: Int) {
        guard let id = selection.group else { return }
        model.changeCategories(.edit(.moveGroup(id,offset:offset)))
    }
}

@MainActor private struct ShelfCategoryAppRow: View {
    let app: ShelfApplication
    @State private var icon: NSImage?
    var body: some View {
        HStack(spacing:10) {
            if let icon { Image(nsImage:icon).resizable().scaledToFit().frame(width:28,height:28) }
            else { Image(systemName:"app").frame(width:28,height:28) }
            Text(app.name).lineLimit(1).help(app.name)
        }.padding(.vertical,3).onAppear {
            if icon == nil { icon = NSWorkspace.shared.icon(forFile:app.url.path) }
        }
    }
}
