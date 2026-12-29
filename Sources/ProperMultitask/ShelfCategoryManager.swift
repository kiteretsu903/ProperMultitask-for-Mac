import AppKit
import SwiftUI
import TaskbarCore
import UniformTypeIdentifiers

private struct ShelfCategoryManagerDragPayload: Codable, Equatable, Sendable {
    let nonce: UUID
    let applications: [String]
}

@MainActor final class ShelfCategoryManagerDrag {
    static let type = "app.propermultitask.category-apps"
    static let contentType = UTType(exportedAs:type,conformingTo:.data)
    private var active: ShelfCategoryManagerDragPayload?
    private var generation: UInt64 = 0
    private(set) var pending = false
    var hasActiveSession: Bool { active != nil && !pending }
    func data(_ applications: [String]) -> Data? {
        guard !pending else { return nil }
        let payload = ShelfCategoryManagerDragPayload(nonce:UUID(),applications:applications)
        active = payload
        return try! JSONEncoder().encode(payload)
    }
    func finishSession() { active = nil }
    func clear() { generation &+= 1; active = nil; pending = false }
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
        window.title = L10n.tr("Manage Apps & Categories"); window.identifier = .init("category-groups-manager")
        window.isReleasedWhenClosed = false; window.delegate = self
        window.contentMinSize = NSSize(width:680,height:420)
        window.contentViewController = NSHostingController(rootView:
            ShelfCategoryManagerView(model:model,selection:selection,drag:drag,
                                     openAIOrganizer:{ [weak self] in
                                         guard let self else { return }
                                         self.model.owner?.showAIOrganizer(on:self.window)
                                     },
                                     close:{ [weak self] in self?.close() }))
    }
    func show(parent: NSWindow, selecting group: String?) {
        drag.clear()
        selection.select(group,groups:model.categoryGroups)
        if window.sheetParent == nil { parent.beginSheet(window) }
        window.makeKeyAndOrderFront(nil)
    }
    func close() {
        guard !model.controller.shelf.categoryBusy, window.attachedSheet == nil else { return }
        drag.clear()
        window.sheetParent?.endSheet(window); window.orderOut(nil)
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { close(); return false }
}

@MainActor struct ShelfCategoryManagerView: View {
    @ObservedObject var model: SettingsPanelModel
    @ObservedObject var selection: ShelfCategoryManagerSelection
    let drag: ShelfCategoryManagerDrag
    let openAIOrganizer: () -> Void
    let close: () -> Void
    @State private var selectedApps = Set<String>()
    @State private var hoveredGroup: String?
    @State private var query = ""
    @State private var nameEditor: String?
    @State private var name = ""
    @State private var pendingDeletion: ShelfCategoryGroup?
    @FocusState private var editingName: Bool
    private var allApps: Bool { selection.group == ShelfCategoryManagerSelection.allAppsID }
    private var hiddenApps: Bool { selection.group == ShelfCategoryManagerSelection.hiddenAppsID }
    private func filtered(_ apps: [ShelfApplication]) -> [ShelfApplication] {
        let value = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return value.isEmpty ? apps : apps.filter { $0.name.localizedStandardContains(value) }
    }
    @ViewBuilder private func groupRow(_ item: ShelfCategoryGroup, data: ShelfCategoryManagerData) -> some View {
        let members = data.members[item.id] ?? []
        let visible = members.filter { !data.hiddenApplications.contains($0.id) }.count
        let countText = visible == members.count ? "\(visible)" : "\(visible)/\(members.count)"
        let highlighted = hoveredGroup == item.id
        let row = ShelfCategoryGroupTarget(
            name:item.displayName,
            count:countText,
            identifier:"category-group-"+item.id,
            available:model.customCategories && model.categoryControlsReady,
            enabled:model.categoryControlsReady,
            drag:drag,
            receive:{ providers in
                drag.accept(providers,to:item.id,model:model) { selectedApps.removeAll() }
            },
            hover:{ value in
                if value { hoveredGroup = item.id }
                else if hoveredGroup == item.id { hoveredGroup = nil }
            }
        )
        .frame(maxWidth:.infinity).frame(height:24)
        .background {
            RoundedRectangle(cornerRadius:9,style:.continuous)
                .fill(Color.accentColor.opacity(highlighted ? 0.13 : 0))
                .overlay(RoundedRectangle(cornerRadius:9,style:.continuous).strokeBorder(Color.accentColor.opacity(highlighted ? 0.65 : 0),lineWidth:1))
                .padding(.horizontal,-8).padding(.vertical,-5)
        }
        if model.customCategories && item.id != ShelfCategoryLayout.otherID {
            row.contextMenu {
                Button(L10n.tr("Rename…")) {
                    selection.group = item.id
                    nameEditor = item.id; name = item.name; editingName = true
                }
                Button(L10n.tr("Delete…"),role:.destructive) { pendingDeletion = item }
            }.tag(item.id)
        } else {
            row.tag(item.id)
        }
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
            HStack(spacing:12) {
                Picker(L10n.tr("Grouping"),selection:model.categoryGrouping) {
                    ForEach(ShelfCategoryGrouping.allCases,id:\.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    .accessibilityLabel(L10n.tr("Category grouping"))
                    .accessibilityIdentifier("category-manager-grouping")
                    .disabled(!model.categoryControlsReady)
                if !model.customCategories {
                    Text(L10n.tr("Automatic groups apps by their built-in category. Switch to Custom to edit categories."))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength:0)
                if model.aiAvailability.shouldShowEntry {
                    Button(action:openAIOrganizer) {
                        Label(L10n.tr("Organize with AI…"),systemImage:ShelfAIArtwork.symbolName)
                    }
                    .controlSize(.small)
                    .disabled(!model.categoryControlsReady || !model.aiAvailability.isAvailable)
                    .help(model.aiAvailability.unavailableReason ?? L10n.tr("Organize apps with Apple Intelligence"))
                    .accessibilityIdentifier("category-manager-ai-organize")
                }
            }.padding(.horizontal,16).padding(.vertical,10)
            Divider()
            HSplitView {
                VStack(alignment:.leading,spacing:8) {
                    List(selection:$selection.group) {
                        Section(L10n.tr("App Panel")) {
                            HStack {
                                Text(L10n.tr("All Apps"))
                                Spacer()
                                Text("\(data.applications.count)").foregroundStyle(.secondary).monospacedDigit()
                            }.tag(ShelfCategoryManagerSelection.allAppsID).accessibilityIdentifier("category-all-apps")
                            HStack {
                                Text(L10n.tr("Hidden"))
                                Spacer()
                                Text("\(data.applications.filter { data.hiddenApplications.contains($0.id) }.count)").foregroundStyle(.secondary).monospacedDigit()
                            }.tag(ShelfCategoryManagerSelection.hiddenAppsID).accessibilityIdentifier("category-hidden-apps")
                        }
                        Section(L10n.tr("Categories")) {
                            ForEach(data.layout.groups) { item in
                                groupRow(item,data:data)
                            }
                        }
                    }.listStyle(.sidebar).accessibilityLabel(L10n.tr("Application scopes"))
                    if model.customCategories {
                        VStack(alignment:.leading,spacing:8) {
                            HStack(spacing:6) {
                                Button { nameEditor = "new"; name = ""; editingName = true } label: { Image(systemName:"plus") }
                                    .help(L10n.tr("New Category")).accessibilityLabel(L10n.tr("New Category"))
                                    .accessibilityIdentifier("category-group-new")
                                Button { pendingDeletion = group } label: { Image(systemName:"minus") }
                                    .help(L10n.tr("Delete Category")).accessibilityLabel(L10n.tr("Delete Category"))
                                    .accessibilityIdentifier("category-group-delete")
                                    .disabled(group == nil || group?.id == ShelfCategoryLayout.otherID)
                                Spacer()
                                Button { moveGroup(-1) } label: { Image(systemName:"arrow.up") }
                                    .help(L10n.tr("Move category up")).accessibilityLabel(L10n.tr("Move category up"))
                                    .disabled(!canMoveGroup(-1))
                                Button { moveGroup(1) } label: { Image(systemName:"arrow.down") }
                                    .help(L10n.tr("Move category down")).accessibilityLabel(L10n.tr("Move category down"))
                                    .disabled(!canMoveGroup(1))
                            }.buttonStyle(.borderless)
                            if nameEditor != nil {
                                VStack(alignment:.leading,spacing:8) {
                                    TextField(L10n.tr("Category name"),text:$name).textFieldStyle(.roundedBorder)
                                        .focused($editingName).onSubmit(saveName)
                                        .accessibilityIdentifier("category-group-name")
                                    HStack {
                                        Button(L10n.tr("Cancel")) { nameEditor = nil }
                                        Spacer()
                                        Button(nameEditor == "new" ? L10n.tr("Add") : L10n.tr("Save"),action:saveName)
                                            .disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                                            .accessibilityIdentifier("category-group-name-save")
                                    }
                                }
                            }
                        }.padding(.horizontal,12).padding(.bottom,10)
                    }
                }.frame(minWidth:220,idealWidth:245,maxWidth:290)
                VStack(alignment:.leading,spacing:12) {
                    HStack {
                        Text(allApps ? L10n.tr("All Apps") : hiddenApps ? L10n.tr("Hidden Apps") : group?.displayName ?? L10n.tr("Select a category")).font(.headline).lineLimit(1)
                        Spacer()
                        Text(apps.count == 1 ? L10n.tr("1 app") : L10n.fmt("%lld apps", apps.count)).foregroundStyle(.secondary)
                    }
                    if model.customCategories, let group {
                        HStack {
                            Picker(L10n.tr("Sort"),selection:Binding(get:{ group.appSort },set:{ model.changeCategories(.edit(.sortApps(group.id,$0))) })) {
                                ForEach(ShelfCategoryAppSort.allCases,id:\.self) { Text($0.title).tag($0) }
                            }.pickerStyle(.segmented).accessibilityIdentifier("category-app-order")
                            if group.appSort == .custom {
                                Button { moveApps(-1,apps:apps,group:group) } label: { Image(systemName:"arrow.up") }
                                    .help(L10n.tr("Move selected apps up")).accessibilityLabel(L10n.tr("Move selected apps up"))
                                    .accessibilityIdentifier("category-app-up")
                                    .disabled(!canMoveApps(-1,apps:apps,group:group))
                                Button { moveApps(1,apps:apps,group:group) } label: { Image(systemName:"arrow.down") }
                                    .help(L10n.tr("Move selected apps down")).accessibilityLabel(L10n.tr("Move selected apps down"))
                                    .accessibilityIdentifier("category-app-down")
                                    .disabled(!canMoveApps(1,apps:apps,group:group))
                            }
                        }
                    }
                    TextField(allApps ? L10n.tr("Search all apps") : hiddenApps ? L10n.tr("Search hidden apps") : L10n.tr("Search apps in this category"),text:$query).textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("category-app-search")
                    ShelfCategoryAppTable(applications:filteredApps,data:data,showsGroups:allApps || hiddenApps,
                                          customCategories:model.customCategories,selection:$selectedApps,drag:drag,
                                          canDrag:model.customCategories && model.categoryControlsReady,
                                          enabled:model.categoryControlsReady,
                                          label:allApps ? L10n.tr("All installed apps") : hiddenApps ? L10n.tr("Hidden apps") : L10n.tr("Apps in selected category"),
                                          iconForApp:{ model.controller.shelf.cachedCategoryIcon(for: $0) },
                                          moveApp:{ appID, targetID in
                                              model.changeCategories(.edit(.moveApps([appID],to:targetID))) { success in
                                                  if success { selectedApps.remove(appID) }
                                              }
                                          },
                                          toggleVisibility:{ appID, hidden in changeVisibility([appID],hidden:hidden) })
                        .frame(minHeight:80,maxHeight:.infinity)
                        .overlay {
                            if filteredApps.isEmpty {
                                Text(query.isEmpty ? (hiddenApps ? L10n.tr("No hidden apps") : L10n.tr("No apps in this category")) : L10n.tr("No matching apps"))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    if !selected.isEmpty {
                        HStack(spacing:10) {
                            Text(L10n.fmt("%lld selected", selected.count))
                                .font(.caption).foregroundStyle(.secondary)
                            if !toHide.isEmpty {
                                Button(L10n.tr("Hide")) { changeVisibility(toHide,hidden:true) }
                                    .help(L10n.tr("Hide from App Panel")).accessibilityLabel(L10n.tr("Hide from App Panel"))
                                    .accessibilityIdentifier("category-app-hide")
                            }
                            if !toShow.isEmpty {
                                Button(L10n.tr("Show")) { changeVisibility(toShow,hidden:false) }
                                    .help(L10n.tr("Show in App Panel")).accessibilityLabel(L10n.tr("Show in App Panel"))
                                    .accessibilityIdentifier("category-app-show")
                            }
                            Spacer()
                            if model.customCategories {
                                Menu(L10n.tr("Move to Category")) {
                                    ForEach(data.layout.groups.filter { $0.id != selection.group }) { target in
                                        Button(target.displayName) {
                                            model.changeCategories(.edit(.moveApps(selected.map(\.id),to:target.id))) { success in
                                                if success { selectedApps.removeAll() }
                                            }
                                        }
                                    }
                                }.accessibilityIdentifier("category-app-move")
                            }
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
                Button(L10n.tr("Done"),action:close).keyboardShortcut(.cancelAction)
                    .disabled(model.controller.shelf.categoryBusy).accessibilityIdentifier("category-manager-done")
            }.padding(12)
        }.frame(minWidth:680,minHeight:420)
            .onDisappear { drag.clear(); hoveredGroup = nil }
            .onChange(of:model.customCategories) { _, custom in if !custom { nameEditor = nil } }
            .onChange(of:selection.group) { _, group in
                selectedApps.removeAll(); query = ""
                if nameEditor != group { nameEditor = nil }
            }
            .onChange(of:query) { _,_ in selectedApps.removeAll() }
            .onChange(of:model.revision) { _,_ in
                selection.reconcile(groups:data.layout.groups)
                selectedApps.formIntersection(Set(filteredApps.map(\.id)))
            }
            .alert(L10n.tr("Delete this category?"),isPresented:Binding(get:{ pendingDeletion != nil },set:{ if !$0 { pendingDeletion = nil } })) {
                Button(L10n.tr("Cancel"),role:.cancel) { pendingDeletion = nil }
                Button(L10n.tr("Delete Category"),role:.destructive) {
                    if let item = pendingDeletion { model.changeCategories(.edit(.delete(item.id))) }
                    pendingDeletion = nil
                }
            } message: {
                Text(L10n.fmt("Apps in “%@” will move to Other.", pendingDeletion?.displayName ?? ""))
            }
    }
    private func changeVisibility(_ ids: [String], hidden: Bool) {
        model.changeCategories(.visibility(ids,hidden:hidden)) { success in
            if success { selectedApps.subtract(ids) }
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
