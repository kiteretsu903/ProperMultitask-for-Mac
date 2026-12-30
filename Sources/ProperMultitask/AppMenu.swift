import AppKit
import SwiftUI

/// A current command snapshot shared by menu presentation and command tests.
/// SwiftUI authors status/header menus while `AppContextMenuPresenter` builds native `NSMenu`s.
@MainActor struct AppMenu {
    struct Item {
        struct Alternate {
            let title: String
            var symbol: String? = nil
            var enabled = true
            let action: () -> Void
            func perform() { if enabled { action() } }
        }
        let title: String
        var symbol: String? = nil
        var enabled = true
        var checked: Bool?
        var children: AppMenu?
        var alternate: Alternate? = nil
        var action: (() -> Void)?
        var separator: Bool { title.isEmpty && action == nil && children == nil }
        func perform() { if enabled { action?() } }
    }
    var items: [Item] = []
    private mutating func append(_ item: Item) {
        // AppKit reserves image space for every row in a separator-delimited group.
        if let last = items.last, !last.separator, (last.symbol == nil) != (item.symbol == nil) {
            divider()
        }
        items.append(item)
    }
    mutating func command(
        _ title: String,
        symbol: String? = nil,
        enabled: Bool = true,
        checked: Bool? = nil,
        alternate: Item.Alternate? = nil,
        action: @escaping () -> Void
    ) {
        append(Item(
            title: title,
            symbol: symbol,
            enabled: enabled,
            checked: checked,
            alternate: alternate,
            action: action
        ))
    }
    mutating func divider() { items.append(Item(title:"")) }
    mutating func submenu(_ title: String, symbol: String? = nil, enabled: Bool = true, _ children: AppMenu) {
        append(Item(title:title,symbol:symbol,enabled:enabled,children:children))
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
    @Published private(set) var isInserted = false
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

@MainActor private final class AppMenuActionTarget: NSObject {
    private let perform: () -> Void
    init(_ perform: @escaping () -> Void) {
        self.perform = perform
    }
    @objc func invoke(_ sender: Any?) {
        perform()
    }
}

/// Presents `AppMenu` snapshots as native `NSMenu` context menus so
/// `NSMenuItem.isAlternate` responds live to Option-key presses while open.
@MainActor final class AppContextMenuPresenter {
    func makeMenu(_ menu: AppMenu, title: String = "") -> NSMenu {
        let nsMenu = NSMenu(title: title)
        nsMenu.autoenablesItems = false
        for item in menu.items {
            if item.separator {
                nsMenu.addItem(.separator())
                continue
            }
            if let children = item.children {
                let menuItem = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
                menuItem.keyEquivalentModifierMask = []
                menuItem.isEnabled = item.enabled
                applySymbol(item.symbol, to: menuItem)
                menuItem.submenu = makeMenu(children, title: item.title)
                nsMenu.addItem(menuItem)
                continue
            }
            let primaryPerform: (() -> Void)?
            if item.action != nil {
                primaryPerform = { item.perform() }
            } else {
                primaryPerform = nil
            }
            let menuItem = makeCommandItem(
                title: item.title,
                symbol: item.symbol,
                enabled: item.enabled,
                checked: item.checked == true,
                modifierMask: [],
                isAlternate: false,
                perform: primaryPerform
            )
            nsMenu.addItem(menuItem)
            if let alternate = item.alternate {
                let alternateItem = makeCommandItem(
                    title: alternate.title,
                    symbol: alternate.symbol,
                    enabled: alternate.enabled,
                    checked: false,
                    modifierMask: [.option],
                    isAlternate: true,
                    perform: { alternate.perform() }
                )
                nsMenu.addItem(alternateItem)
            }
        }
        return nsMenu
    }

    func popUp(_ menu: AppMenu, with event: NSEvent, for owner: NSView) {
        guard !menu.items.isEmpty, owner.window != nil else { return }
        NSMenu.popUpContextMenu(makeMenu(menu), with: event, for: owner)
    }

    func popUp(_ menu: AppMenu, at point: NSPoint, for owner: NSView) {
        guard !menu.items.isEmpty, owner.window != nil else { return }
        makeMenu(menu).popUp(positioning: nil, at: point, in: owner)
    }

    private func makeCommandItem(
        title: String,
        symbol: String?,
        enabled: Bool,
        checked: Bool,
        modifierMask: NSEvent.ModifierFlags,
        isAlternate: Bool,
        perform: (() -> Void)?
    ) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        menuItem.keyEquivalentModifierMask = modifierMask
        menuItem.isAlternate = isAlternate
        menuItem.isEnabled = enabled
        menuItem.state = checked ? .on : .off
        applySymbol(symbol, to: menuItem)
        if let perform {
            let target = AppMenuActionTarget(perform)
            menuItem.representedObject = target
            menuItem.target = target
            menuItem.action = #selector(AppMenuActionTarget.invoke(_:))
        }
        return menuItem
    }

    private func applySymbol(_ symbol: String?, to menuItem: NSMenuItem) {
        guard let symbol,
              let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) else { return }
        menuItem.image = image
        if #available(macOS 27.0, *) {
            menuItem.preferredImageVisibility = .visible
        }
    }
}
