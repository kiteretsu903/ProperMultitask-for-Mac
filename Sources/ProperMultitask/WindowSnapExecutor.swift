import AppKit
import ApplicationServices
import TaskbarCore

@MainActor final class WindowSnapExecutor {
    private let axQueue = DispatchQueue(label: "app.propermultitask.window-snap-executor", qos: .userInteractive)
    private lazy var menuCatalog: MacOSWindowMenuCatalog? = Self.loadMenuCatalog()
    var onMacOSTileDispatched: (@Sendable (WindowGestureTargeter.Target, CGRect?, @escaping @Sendable () -> Bool) -> Void)?

    func execute(
        _ action: WindowGestureAction,
        engine: WindowSnapResolvedEngine,
        target: WindowGestureTargeter.Target,
        isCurrent: @escaping @Sendable () -> Bool
    ) {
        guard isCurrent(), action.isExecutable(with: engine) else { return }
        if action == .minimize {
            minimize(target: target, isCurrent: isCurrent)
            return
        }
        activateAndRaise(target: target, isCurrent: isCurrent) { [weak self] in
            guard let self, isCurrent() else { return }
            self.confirmFocusedAndDispatch(action, engine: engine, target: target, isCurrent: isCurrent)
        }
    }

    private func minimize(target: WindowGestureTargeter.Target, isCurrent: @escaping @Sendable () -> Bool) {
        axQueue.async {
            guard isCurrent() else { return }
            AXUIElementSetMessagingTimeout(target.window, 0.15)
            guard !AX.bool(target.window, kAXMinimizedAttribute),
                  AX.isNativeFullscreen(target.window) == false,
                  PrivateWindowAPI.shared.id(target.window) == target.windowID,
                  isCurrent() else { return }
            _ = AXUIElementSetAttributeValue(target.window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        }
    }

    nonisolated private static func canContinue(after error: AXError) -> Bool {
        error != .cannotComplete && error != .invalidUIElement
    }

    private func activateAndRaise(
        target: WindowGestureTargeter.Target,
        isCurrent: @escaping @Sendable () -> Bool,
        onRaised: @escaping @MainActor () -> Void
    ) {
        let pid = target.pid

        func raiseOnAXQueue(completion: @escaping @MainActor (Bool) -> Void) {
            axQueue.async {
                guard isCurrent() else {
                    DispatchQueue.main.async { completion(false) }
                    return
                }
                AXUIElementSetMessagingTimeout(target.window, 0.1)
                let main = AXUIElementSetAttributeValue(target.window, kAXMainAttribute as CFString, kCFBooleanTrue)
                guard isCurrent(), Self.canContinue(after: main) else {
                    DispatchQueue.main.async { completion(false) }
                    return
                }
                let raised = AXUIElementPerformAction(target.window, kAXRaiseAction as CFString) == .success
                DispatchQueue.main.async { completion(raised) }
            }
        }

        func raiseSelected() {
            guard isCurrent(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            raiseOnAXQueue { raised in
                guard raised, isCurrent(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                onRaised()
            }
        }

        if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
            raiseSelected()
            return
        }

        axQueue.async { [weak self] in
            guard let self, isCurrent() else { return }
            AXUIElementSetMessagingTimeout(target.window, 0.1)
            let selectedMain = AXUIElementSetAttributeValue(target.window, kAXMainAttribute as CFString, kCFBooleanTrue)
            guard isCurrent(), Self.canContinue(after: selectedMain) else { return }
            let selectedRaise = AXUIElementPerformAction(target.window, kAXRaiseAction as CFString)
            guard isCurrent(), Self.canContinue(after: selectedRaise) else { return }

            DispatchQueue.main.async {
                guard isCurrent() else { return }
                let workspace = NSWorkspace.shared
                var observer: NSObjectProtocol?
                var timeout: DispatchWorkItem?
                var finished = false
                var activation = AXError.success
                let finish = {
                    guard !finished else { return }
                    finished = true
                    if let observer { workspace.notificationCenter.removeObserver(observer) }
                    observer = nil
                    timeout?.cancel()
                    timeout = nil
                    if Self.canContinue(after: activation) { raiseSelected() }
                }

                observer = workspace.notificationCenter.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification,
                    object: nil,
                    queue: .main
                ) { note in
                    guard (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier == pid else { return }
                    DispatchQueue.main.async(execute: finish)
                }
                let deadline = DispatchWorkItem(block: finish)
                timeout = deadline
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: deadline)

                if selectedMain == .success, selectedRaise == .success,
                   let app = NSRunningApplication(processIdentifier: pid), app.activate(options: []) {
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                        finish()
                    }
                    return
                }

                self.axQueue.async {
                    guard isCurrent() else {
                        DispatchQueue.main.async { finish() }
                        return
                    }
                    let application = AXUIElementCreateApplication(pid)
                    AXUIElementSetMessagingTimeout(application, 0.05)
                    let result = AXUIElementSetAttributeValue(application, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                    DispatchQueue.main.async {
                        activation = result
                        if result != .success || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                            finish()
                        }
                    }
                }
            }
        }
    }

    private func confirmFocusedAndDispatch(
        _ action: WindowGestureAction,
        engine: WindowSnapResolvedEngine,
        target: WindowGestureTargeter.Target,
        isCurrent: @escaping @Sendable () -> Bool
    ) {
        let displays = action.displayStep != nil
            ? DisplayState.read().map { ($0.geometry, $0.screen.localizedName) }
            : []
        let catalog = engine == .macOS ? menuCatalog : nil
        let onMacOSTileDispatched = self.onMacOSTileDispatched

        axQueue.async {
            guard isCurrent() else { return }
            let appElement = AXUIElementCreateApplication(target.pid)
            guard Self.confirmTargetFocused(appElement: appElement, target: target),
                  isCurrent() else { return }

            if engine == .macOS, action.requiresResizableWindow {
                var sizeSettable = DarwinBoolean(false)
                guard AXUIElementIsAttributeSettable(target.window, kAXSizeAttribute as CFString, &sizeSettable) == .success,
                      sizeSettable.boolValue else { return }
            }

            switch engine {
            case .rectangle:
                guard let urlName = action.rectangleURLName,
                      let url = URL(string: "rectangle://execute-action?name=\(urlName)") else { return }
                DispatchQueue.main.async {
                    guard isCurrent(),
                          NSRunningApplication.runningApplications(withBundleIdentifier: RectanglePreferences.domain)
                              .contains(where: { !$0.isTerminated }),
                          NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
                          Self.confirmTargetFocused(appElement: AXUIElementCreateApplication(target.pid), target: target, timeout: 0.03),
                          isCurrent(),
                          NSRunningApplication.runningApplications(withBundleIdentifier: RectanglePreferences.domain)
                              .contains(where: { !$0.isTerminated }),
                          NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else { return }
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = false
                    NSWorkspace.shared.open(url, configuration: config) { _, _ in }
                }
            case .macOS:
                guard #available(macOS 15.0, *), let catalog else { return }
                Self.dispatchMacOSMenuAction(
                    action,
                    appElement: appElement,
                    target: target,
                    displays: displays,
                    catalog: catalog,
                    isCurrent: isCurrent,
                    onDispatched: onMacOSTileDispatched
                )
            case .unavailable:
                return
            }
        }
    }

    nonisolated private static func confirmTargetFocused(
        appElement: AXUIElement,
        target: WindowGestureTargeter.Target,
        timeout: Float = 0.12
    ) -> Bool {
        AXUIElementSetMessagingTimeout(target.window, timeout)
        guard !AX.bool(target.window, kAXMinimizedAttribute),
              AX.isNativeFullscreen(target.window) == false,
              PrivateWindowAPI.shared.id(target.window) == target.windowID else { return false }

        AXUIElementSetMessagingTimeout(appElement, timeout)
        let focusedID = AX.element(appElement, kAXFocusedWindowAttribute, timeout: timeout)
            .flatMap { PrivateWindowAPI.shared.id($0) }
        let mainID = focusedID == nil
            ? AX.element(appElement, kAXMainWindowAttribute, timeout: timeout).flatMap { PrivateWindowAPI.shared.id($0) }
            : nil
        return (focusedID ?? mainID) == target.windowID
    }

    @available(macOS 15.0, *)
    nonisolated private static func dispatchMacOSMenuAction(
        _ action: WindowGestureAction,
        appElement: AXUIElement,
        target: WindowGestureTargeter.Target,
        displays: [(geometry: DisplayGeometry, name: String)],
        catalog: MacOSWindowMenuCatalog,
        isCurrent: @escaping @Sendable () -> Bool,
        onDispatched: (@Sendable (WindowGestureTargeter.Target, CGRect?, @escaping @Sendable () -> Bool) -> Void)?
    ) {
        guard isCurrent(),
              let menuBar = AX.element(appElement, kAXMenuBarAttribute, timeout: 0.15),
              let menuBarItems = axChildren(menuBar),
              let windowMenuBarItem = menuBarItems.first(where: { item in
                  (AX.value(item, kAXTitleAttribute) as? String).map { catalog.windowMenuTitles.contains($0) } ?? false
              }),
              let windowMenu = axChildren(windowMenuBarItem)?.first,
              isCurrent() else { return }

        if let step = action.displayStep {
            guard let frame = AX.frame(target.window),
                  let destination = MacOSWindowMenuCatalog.targetDisplay(for: frame, displays: displays, step: step),
                  isCurrent() else { return }
            let titles = catalog.moveToDisplayTitles(targetName: destination.name, duplicateOrdinal: destination.duplicateOrdinal)
            if let item = findDisplayMenuItem(in: windowMenu, matching: titles, catalog: catalog, isCurrent: isCurrent),
               isCurrent(),
               confirmTargetFocused(appElement: appElement, target: target),
               isCurrent() {
                if AXUIElementPerformAction(item, kAXPressAction as CFString) == .success,
                   action.mayOverlapTaskbarWhenTiled {
                    onDispatched?(target, frame, isCurrent)
                }
            }
            return
        }

        guard let key = action.macOSMenuKey else { return }
        let expectedTitles = catalog.titles(forKey: key)
        if let item = findTilingMenuItem(in: windowMenu, selector: action.macOSMenuSelector, titles: expectedTitles, catalog: catalog, isCurrent: isCurrent) {
            let initialFrame = action.mayOverlapTaskbarWhenTiled ? AX.frame(target.window) : nil
            if isCurrent(),
               confirmTargetFocused(appElement: appElement, target: target),
               isCurrent(),
               AXUIElementPerformAction(item, kAXPressAction as CFString) == .success,
               action.mayOverlapTaskbarWhenTiled {
                onDispatched?(target, initialFrame, isCurrent)
            }
        }
    }

    nonisolated private static func axChildren(_ element: AXUIElement) -> [AXUIElement]? {
        AXUIElementSetMessagingTimeout(element, 0.15)
        guard let values = AX.value(element, kAXChildrenAttribute) as? [AnyObject] else { return nil }
        return values.compactMap {
            guard CFGetTypeID($0) == AXUIElementGetTypeID() else { return nil }
            let child = unsafeBitCast($0, to: AXUIElement.self)
            AXUIElementSetMessagingTimeout(child, 0.15)
            return child
        }
    }

    nonisolated private static func isMenuItemEnabled(_ item: AXUIElement) -> Bool {
        (AX.value(item, kAXEnabledAttribute) as? NSNumber)?.boolValue != false
    }

    nonisolated private static func findTilingMenuItem(
        in windowMenu: AXUIElement,
        selector: String?,
        titles: Set<String>,
        catalog: MacOSWindowMenuCatalog,
        isCurrent: @Sendable () -> Bool
    ) -> AXUIElement? {
        guard isCurrent(), let topItems = axChildren(windowMenu) else { return nil }
        for item in topItems {
            guard isCurrent() else { return nil }
            guard let title = AX.value(item, kAXTitleAttribute) as? String,
                  catalog.moveResizeSubmenuTitles.contains(title),
                  let submenu = axChildren(item)?.first,
                  let subItems = axChildren(submenu) else { continue }
            if let match = matchItem(in: subItems, selector: selector, titles: titles) {
                return match
            }
        }
        return isCurrent() ? matchItem(in: topItems, selector: selector, titles: []) : nil
    }

    nonisolated private static func findDisplayMenuItem(
        in windowMenu: AXUIElement,
        matching titles: Set<String>,
        catalog: MacOSWindowMenuCatalog,
        isCurrent: @Sendable () -> Bool
    ) -> AXUIElement? {
        guard isCurrent(), let topItems = axChildren(windowMenu) else { return nil }
        if let direct = matchItem(in: topItems, selector: nil, titles: titles) {
            return direct
        }
        for item in topItems {
            guard isCurrent() else { return nil }
            guard let title = AX.value(item, kAXTitleAttribute) as? String,
                  catalog.moveToSubmenuTitles.contains(title),
                  let submenu = axChildren(item)?.first,
                  let subItems = axChildren(submenu),
                  let nested = matchItem(in: subItems, selector: nil, titles: titles) else { continue }
            return nested
        }
        return nil
    }

    nonisolated private static func matchItem(in items: [AXUIElement], selector: String?, titles: Set<String>) -> AXUIElement? {
        if let selector {
            for item in items {
                guard let identifier = AX.value(item, kAXIdentifierAttribute) as? String,
                      identifier == selector,
                      isMenuItemEnabled(item) else { continue }
                return item
            }
        }
        for item in items {
            guard let title = AX.value(item, kAXTitleAttribute) as? String,
                  titles.contains(title),
                  isMenuItemEnabled(item) else { continue }
            return item
        }
        return nil
    }

    nonisolated private static func loadMenuCatalog() -> MacOSWindowMenuCatalog? {
        let url = URL(fileURLWithPath: "/System/Library/Frameworks/AppKit.framework/Resources/MenuCommands.loctable")
        do {
            let data = try Data(contentsOf: url)
            let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            guard let dict = plist as? [String: Any] else { return nil }
            return MacOSWindowMenuCatalog(loctable: dict)
        } catch {
            return nil
        }
    }
}
