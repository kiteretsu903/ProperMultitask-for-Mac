import AppKit
import SwiftUI
import TaskbarCore

private struct ShelfCategoryManagerDragPayload: Codable, Equatable, Sendable {
    let nonce: UUID
    let applications: [String]
}

@MainActor final class ShelfCategoryManagerDrag: ObservableObject {
    static let type = "app.mactaskbar.category-apps"
    private var active: ShelfCategoryManagerDragPayload?
    private var generation: UInt64 = 0
    private(set) var pending = false
    func data(_ applications: [String], reuse: Bool = false) -> Data? {
        guard !pending else { return nil }
        if !reuse || active?.applications != applications {
            active = .init(nonce:UUID(),applications:applications)
        }
        return active.flatMap { try? JSONEncoder().encode($0) }
    }
    func provider(_ applications: [String]) -> NSItemProvider {
        guard let data = data(applications) else { return NSItemProvider() }
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier:Self.type,visibility:.ownProcess) { completion in
            completion(data,nil); return nil
        }
        return provider
    }
    func finishSession() { active = nil }
    func clear() { generation &+= 1; active = nil; pending = false }
    func validates(_ data: Data?) -> Bool {
        guard !pending, let active, let data,
              let payload = try? JSONDecoder().decode(ShelfCategoryManagerDragPayload.self,from:data) else { return false }
        return payload == active
    }
    func accept(_ data: Data, to group: String, model: SettingsPanelModel,
                completion: @escaping @MainActor () -> Void) -> Bool {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier:Self.type,visibility:.ownProcess) { callback in
            callback(data,nil); return nil
        }
        return accept([provider],to:group,model:model,completion:completion)
    }
    func accept(_ providers: [NSItemProvider], to group: String, model: SettingsPanelModel,
                completion: @escaping @MainActor () -> Void) -> Bool {
        guard model.customCategories, model.categoryControlsReady,
              let provider = providers.first(where:{ $0.hasItemConformingToTypeIdentifier(Self.type) }),
              let expected = active, !pending else { return false }
        let epoch = generation
        active = nil; pending = true
        provider.loadDataRepresentation(forTypeIdentifier:Self.type) { [weak self, weak model] data,_ in
            Task { @MainActor in
                guard let self, self.generation == epoch else { return }
                guard let model, let data,
                      let payload = try? JSONDecoder().decode(ShelfCategoryManagerDragPayload.self,from:data),
                      expected == payload, model.customCategories, model.categoryControlsReady else {
                    self.pending = false; return
                }
                model.changeCategories(.edit(.moveApps(payload.applications,to:group))) { success in
                    if self.generation == epoch { self.pending = false }
                    if success { completion() }
                }
            }
        }
        return true
    }
}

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
    let drag = ShelfCategoryManagerDrag()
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
            ShelfCategoryManagerView(model:model,selection:selection,drag:drag,close:{ [weak self] in self?.close() }))
    }
    func show(parent: NSWindow, selecting group: String?) {
        drag.clear()
        selection.select(group,groups:model.categoryGroups)
        if window.sheetParent == nil { parent.beginSheet(window) }
        window.makeKeyAndOrderFront(nil)
    }
    func close() {
        guard model.controller?.shelf.categoryBusy != true else { return }
        drag.clear()
        window.sheetParent?.endSheet(window); window.orderOut(nil)
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { close(); return false }
}

@MainActor struct ShelfCategoryManagerView: View {
    @ObservedObject var model: SettingsPanelModel
    @ObservedObject var selection: ShelfCategoryManagerSelection
    @ObservedObject var drag: ShelfCategoryManagerDrag
    let close: () -> Void
    @State private var selectedApps = Set<String>()
    @State private var hoveredGroup: String?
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
                                let members = data.members[item.id] ?? []
                                let visible = members.filter { !data.hiddenApplications.contains($0.id) }.count
                                ShelfCategoryGroupTarget(name:item.name,count:visible == members.count ? "\(visible)" : "\(visible)/\(members.count)",
                                    identifier:"category-group-"+item.id,available:model.customCategories && model.categoryControlsReady,
                                    enabled:model.categoryControlsReady,
                                    drag:drag,select:{ selection.group = item.id },receive:{ data in
                                        drag.accept(data,to:item.id,model:model) { selectedApps.removeAll() }
                                    },hover:{ value in
                                        if value { hoveredGroup = item.id }
                                        else if hoveredGroup == item.id { hoveredGroup = nil }
                                    })
                                    .frame(maxWidth:.infinity).frame(height:24)
                                    .background {
                                        RoundedRectangle(cornerRadius:9,style:.continuous)
                                            .fill(Color.accentColor.opacity(hoveredGroup == item.id ? 0.13 : 0))
                                            .overlay(RoundedRectangle(cornerRadius:9,style:.continuous).strokeBorder(Color.accentColor.opacity(hoveredGroup == item.id ? 0.65 : 0),lineWidth:1))
                                            .padding(.horizontal,-8).padding(.vertical,-5)
                                    }
                                    .tag(item.id)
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
                    ShelfCategoryAppTable(applications:filteredApps,data:data,showsGroups:allApps || hiddenApps,
                                          selection:$selectedApps,drag:drag,canDrag:model.customCategories && model.categoryControlsReady,
                                          enabled:model.categoryControlsReady,
                                          label:allApps ? "All installed apps" : hiddenApps ? "Hidden apps" : "Apps in selected group")
                        .frame(minHeight:80,maxHeight:.infinity)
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
            .onDisappear { drag.clear(); hoveredGroup = nil }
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
