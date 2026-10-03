import AppKit
import SwiftUI
import TaskbarCore

@MainActor final class ShelfCategoryManagerSelection: ObservableObject {
    static let allAppsID = "manager:all-apps"
    static let hiddenAppsID = "manager:hidden-apps"
    @Published var group: String? = allAppsID
    func select(_ requested: String?, groups: [ShelfCategoryGroup]) {
        group = requested.flatMap { id in groups.contains { $0.id == id } ? id : nil } ?? Self.allAppsID
    }
    func reconcile(groups: [ShelfCategoryGroup]) {
        if group != Self.allAppsID && group != Self.hiddenAppsID && !groups.contains(where:{ $0.id == group }) { group = Self.allAppsID }
    }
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
        window.title = "Manage Apps"; window.identifier = .init("category-groups-manager")
        window.isReleasedWhenClosed = false; window.delegate = self
        window.contentMinSize = NSSize(width:680,height:420)
        window.contentViewController = NSHostingController(rootView:
            ShelfCategoryManagerView(model:model,selection:selection,close:{ [weak self] in self?.close() }))
    }
    func show(parent: NSWindow, selecting group: String?) {
        selection.select(group,groups:model.categoryGroups)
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
    private var allApps: Bool { selection.group == ShelfCategoryManagerSelection.allAppsID }
    private var hiddenApps: Bool { selection.group == ShelfCategoryManagerSelection.hiddenAppsID }
    private func filtered(_ apps: [ShelfApplication]) -> [ShelfApplication] {
        let value = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return value.isEmpty ? apps : apps.filter { $0.name.localizedStandardContains(value) }
    }
    var body: some View {
        let data = model.categoryManagerData
        let group = data.layout.groups.first { $0.id == selection.group }
        let apps = allApps ? data.applications : hiddenApps ? data.applications.filter { data.hiddenApplications.contains($0.id) } : selection.group.flatMap { data.members[$0] } ?? []
        let filteredApps = filtered(apps)
        let selected = filteredApps.filter { selectedApps.contains($0.id) }
        let toHide = selected.filter { !data.hiddenApplications.contains($0.id) }.map(\.id)
        let toShow = selected.filter { data.hiddenApplications.contains($0.id) }.map(\.id)
        VStack(spacing:0) {
            HSplitView {
                VStack(alignment:.leading,spacing:10) {
                    List(selection:$selection.group) {
                        HStack {
                            Text("All Apps")
                            Spacer()
                            Text("\(data.applications.count)").foregroundStyle(.secondary).monospacedDigit()
                        }.tag(ShelfCategoryManagerSelection.allAppsID).accessibilityIdentifier("category-all-apps")
                        HStack {
                            Text("Hidden")
                            Spacer()
                            Text("\(data.applications.filter { data.hiddenApplications.contains($0.id) }.count)").foregroundStyle(.secondary).monospacedDigit()
                        }.tag(ShelfCategoryManagerSelection.hiddenAppsID).accessibilityIdentifier("category-hidden-apps")
                        Section("Groups") {
                            ForEach(data.layout.groups) { item in
                                HStack {
                                    Text(item.name).lineLimit(1).help(item.name)
                                    Spacer()
                                    let members = data.members[item.id] ?? []
                                    let visible = members.filter { !data.hiddenApplications.contains($0.id) }.count
                                    Text(visible == members.count ? "\(visible)" : "\(visible)/\(members.count)").foregroundStyle(.secondary).monospacedDigit()
                                }.tag(item.id).accessibilityIdentifier("category-group-"+item.id)
                            }
                        }
                    }.listStyle(.sidebar).accessibilityLabel("Application scopes")
                    HStack(spacing:8) {
                        Button("New Group") { nameEditor = "new"; name = ""; editingName = true }
                            .accessibilityIdentifier("category-group-new")
                            .disabled(!model.customCategories)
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
                    }.disabled(!model.customCategories || group == nil || group?.id == ShelfCategoryLayout.otherID)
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
                        Text(allApps ? "All Apps" : hiddenApps ? "Hidden Apps" : group?.name ?? "Select a group").font(.headline).lineLimit(1)
                        Spacer()
                        Text(apps.count == 1 ? "1 app" : "\(apps.count) apps").foregroundStyle(.secondary)
                    }
                    if !model.customCategories {
                        HStack {
                            Text("Switch to Custom to organize groups.").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Switch to Custom") { model.categoryGrouping.wrappedValue = .custom }
                                .accessibilityIdentifier("category-manager-enable-custom")
                        }
                    }
                    if let group {
                        HStack {
                            Picker("App order",selection:Binding(get:{ group.appSort },set:{ model.changeCategories(.edit(.sortApps(group.id,$0))) })) {
                                ForEach(ShelfCategoryAppSort.allCases,id:\.self) { Text($0.title).tag($0) }
                            }.pickerStyle(.segmented).accessibilityIdentifier("category-app-order")
                                .disabled(!model.customCategories)
                            Button { moveApps(-1,apps:apps,group:group) } label: { Image(systemName:"arrow.up") }
                                .help("Move selected apps up").accessibilityLabel("Move selected apps up")
                                .accessibilityIdentifier("category-app-up")
                                .disabled(!canMoveApps(-1,apps:apps,group:group))
                            Button { moveApps(1,apps:apps,group:group) } label: { Image(systemName:"arrow.down") }
                                .help("Move selected apps down").accessibilityLabel("Move selected apps down")
                                .accessibilityIdentifier("category-app-down")
                                .disabled(!canMoveApps(1,apps:apps,group:group))
                        }
                    }
                    TextField(allApps ? "Search all apps" : hiddenApps ? "Search hidden apps" : "Search apps in this group",text:$query).textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("category-app-search")
                    List(filteredApps,id:\.id,selection:$selectedApps) { app in
                        ShelfCategoryAppRow(app:app,groupName:allApps || hiddenApps ? data.groupName(for:app.id) : nil,hidden:data.hiddenApplications.contains(app.id))
                            .tag(app.id).accessibilityIdentifier("category-app-"+app.id)
                    }.listStyle(.inset).accessibilityLabel(allApps ? "All installed apps" : hiddenApps ? "Hidden apps" : "Apps in selected group")
                        .overlay {
                            if filteredApps.isEmpty {
                                Text(query.isEmpty ? "No apps in this group" : "No matching apps")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    VStack(alignment:.leading,spacing:8) {
                        Text(selectedApps.isEmpty ? "Select apps to move or hide them." : "\(selectedApps.count) selected")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("Hide") { changeVisibility(toHide,hidden:true) }
                                .help("Hide from App Panel").accessibilityLabel("Hide from App Panel")
                                .accessibilityIdentifier("category-app-hide").disabled(toHide.isEmpty)
                            Button("Show") { changeVisibility(toShow,hidden:false) }
                                .help("Show in App Panel").accessibilityLabel("Show in App Panel")
                                .accessibilityIdentifier("category-app-show").disabled(toShow.isEmpty)
                            Spacer()
                        Menu("Move to Group") {
                            ForEach(data.layout.groups.filter { $0.id != selection.group }) { target in
                                Button(target.name) {
                                    model.changeCategories(.edit(.moveApps(selected.map(\.id),to:target.id))) { success in
                                        if success { selectedApps.removeAll() }
                                    }
                                }
                            }
                        }.disabled(!model.customCategories || selectedApps.isEmpty).accessibilityIdentifier("category-app-move")
                        }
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
                selection.reconcile(groups:data.layout.groups)
                selectedApps.formIntersection(Set(filteredApps.map(\.id)))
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
    private func changeVisibility(_ ids: [String], hidden: Bool) {
        model.changeCategories(.visibility(ids,hidden:hidden)) { success in
            if success { selectedApps.removeAll() }
        }
    }
    private func reordered(_ offset: Int, apps: [ShelfApplication]) -> [String] {
        var result = apps.map(\.id)
        guard result.count > 1 else { return result }
        let indices = offset < 0 ? Array(1..<result.count) : Array((0..<result.count-1).reversed())
        for i in indices where selectedApps.contains(result[i]) && !selectedApps.contains(result[i+offset]) {
            result.swapAt(i,i+offset)
        }
        return result
    }
    private func canMoveApps(_ offset: Int, apps: [ShelfApplication], group: ShelfCategoryGroup) -> Bool {
        model.customCategories && group.appSort == .custom && query.isEmpty && !selectedApps.isEmpty
            && reordered(offset,apps:apps) != apps.map(\.id)
    }
    private func moveApps(_ offset: Int, apps: [ShelfApplication], group: ShelfCategoryGroup) {
        guard canMoveApps(offset,apps:apps,group:group) else { return }
        model.changeCategories(.edit(.reorderApps(group.id,reordered(offset,apps:apps))))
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
        guard model.customCategories, let index = model.categoryGroups.firstIndex(where:{ $0.id == selection.group }) else { return false }
        return model.categoryGroups.indices.contains(index+offset)
    }
    private func moveGroup(_ offset: Int) {
        guard let id = selection.group else { return }
        model.changeCategories(.edit(.moveGroup(id,offset:offset)))
    }
}

@MainActor private struct ShelfCategoryAppRow: View {
    let app: ShelfApplication
    var groupName: String?
    var hidden = false
    @State private var icon: NSImage?
    var body: some View {
        HStack(spacing:10) {
            if let icon { Image(nsImage:icon).resizable().scaledToFit().frame(width:28,height:28) }
            else { Image(systemName:"app").frame(width:28,height:28) }
            Text(app.name).lineLimit(1).help(app.name)
            if hidden {
                Image(systemName:"eye.slash").foregroundStyle(.secondary)
                    .accessibilityLabel("Hidden from App Panel").help("Hidden from App Panel")
            }
            if let groupName {
                Spacer()
                Text(groupName).foregroundStyle(.secondary).lineLimit(1).help(groupName)
            }
        }.padding(.vertical,3).onAppear {
            if icon == nil { icon = NSWorkspace.shared.icon(forFile:app.url.path) }
        }
    }
}
