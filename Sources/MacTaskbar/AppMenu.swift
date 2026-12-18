import AppKit
import SwiftUI

/// A current command snapshot shared by menu presentation and command tests.
/// SwiftUI authors the controls, checks, submenus and accessibility tree.
@MainActor struct AppMenu {
    struct Item {
        let title: String
        var symbol: String? = nil
        var enabled = true
        var checked: Bool?
        var children: AppMenu?
        var action: (() -> Void)?
        var separator: Bool { title.isEmpty && action == nil && children == nil }
        func perform() { if enabled { action?() } }
    }
    var items: [Item] = []
    mutating func command(_ title: String, symbol: String? = nil, enabled: Bool = true, checked: Bool? = nil, action: @escaping () -> Void) {
        items.append(Item(title:title,symbol:symbol,enabled:enabled,checked:checked,action:action))
    }
    mutating func divider() { items.append(Item(title:"")) }
    mutating func submenu(_ title: String, symbol: String? = nil, enabled: Bool = true, _ children: AppMenu) {
        items.append(Item(title:title,symbol:symbol,enabled:enabled,children:children))
    }
}

@MainActor struct AppMenuContent: View {
    let menu: AppMenu
    @ViewBuilder private func itemLabel(_ item: AppMenu.Item) -> some View {
        if let symbol = item.symbol { Label(item.title,systemImage:symbol).labelStyle(.titleAndIcon) }
        else { Text(item.title) }
    }
    var body: some View {
        ForEach(Array(menu.items.enumerated()),id:\.offset) { _,item in
            if item.separator { Divider() }
            else if let children = item.children {
                Menu { AppMenuContent(menu:children) } label: { itemLabel(item) }.disabled(!item.enabled)
            } else if let checked = item.checked {
                Toggle(isOn:Binding(get:{ checked },set:{ _ in item.perform() })) {
                    itemLabel(item)
                }.disabled(!item.enabled)
            } else {
                Button { item.perform() } label: {
                    itemLabel(item)
                }.disabled(!item.enabled)
            }
        }
    }
}

@MainActor final class StatusMenuBarVisibility: ObservableObject {
    @Published private(set) var isInserted = true
    func setInserted(_ value: Bool) {
        if isInserted != value { isInserted = value }
    }
}

@MainActor final class StatusMenuBarModel: ObservableObject {
    @Published private(set) var menu = AppMenu()
    func update(_ next: AppMenu) {
        menu = next
    }
}

@MainActor struct StatusMenuBarContent: View {
    @ObservedObject var model: StatusMenuBarModel
    var body: some View { AppMenuContent(menu: model.menu) }
}

@MainActor private struct AppContextMenuContent: View {
    let menu: AppMenu
    var body: some View {
        Color.clear.contentShape(Rectangle()).contextMenu { AppMenuContent(menu:menu) }
    }
}

/// A temporary public SwiftUI context-menu anchor in the existing input owner.
/// No native menu items or private SwiftUI view/layer traversal are involved.
@MainActor final class AppContextMenuPresenter {
    func popUp(_ menu: AppMenu, with event: NSEvent, for owner: NSView) {
        guard !menu.items.isEmpty else { return }
        let host = NSHostingView(rootView:AppContextMenuContent(menu:menu))
        host.sizingOptions = []; host.frame = owner.bounds
        owner.addSubview(host)
        defer { host.removeFromSuperview() }
        host.layoutSubtreeIfNeeded()
        // The native input adapter owns primary presses. Forward only this
        // secondary event through the public hit-testing/responder API.
        let point = owner.convert(event.locationInWindow,from:nil)
        host.hitTest(point)?.rightMouseDown(with:event)
    }
    func popUp(_ menu: AppMenu, at point: NSPoint, for owner: NSView) {
        guard let window = owner.window,
              let event = NSEvent.mouseEvent(with:.rightMouseDown,location:owner.convert(point,to:nil),
                modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1) else { return }
        popUp(menu,with:event,for:owner)
    }
}
