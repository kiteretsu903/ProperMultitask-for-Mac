import AppKit
import ObjectiveC.runtime

/// Keep Apple's glass optics active without making a taskbar the key window.
/// This private AppKit hook is optional: unsupported signatures inherit AppKit.
@MainActor enum TaskbarGlassAppearance {
    static let isInstalled = install(on:BarPanel.self) { $0.background.prefersActiveGlass }
    static let isShelfInstalled = install(on:ShelfPanel.self) { $0.prefersActiveGlass }
    static let isStickiesInstalled = install(on:StickiesPanel.self) { $0.prefersActiveGlass }
    static let isRunningAppsInstalled = install(on:RunningAppsPanel.self) { $0.prefersActiveGlass }
    static let isPreviewInstalled = install(on:PreviewPanel.self) { $0.prefersActiveGlass }
    static let isAlertPopoverInstalled = install(on:ShelfAlertPopoverPanel.self) { $0.prefersActiveGlass }

    private static func install<Panel: NSPanel>(on panelClass: Panel.Type,
                                                 prefersActive: @escaping (Panel) -> Bool) -> Bool {
        guard #available(macOS 26.0, *) else { return false }
        let selector = NSSelectorFromString("_hasActiveAppearance")
        guard let method = class_getInstanceMethod(NSPanel.self,selector),
              method_getNumberOfArguments(method) == 2,
              let booleanMethod = class_getInstanceMethod(NSWindow.self,#selector(getter:NSWindow.isKeyWindow)),
              let encoding = method_getTypeEncoding(method) else { return false }
        let returnType = method_copyReturnType(method)
        let booleanType = method_copyReturnType(booleanMethod)
        defer { free(returnType); free(booleanType) }
        guard strcmp(returnType,booleanType) == 0 else { return false }
        typealias Appearance = @convention(c) (AnyObject,Selector) -> ObjCBool
        let inherited = unsafeBitCast(method_getImplementation(method),to:Appearance.self)
        let block: @convention(block) (NSPanel) -> ObjCBool = { panel in
            MainActor.assumeIsolated {
                prefersActive(panel as! Panel) ? ObjCBool(true) : inherited(panel,selector)
            }
        }
        let implementation = imp_implementationWithBlock(block)
        guard class_addMethod(panelClass,selector,implementation,encoding) else {
            imp_removeBlock(implementation)
            return false
        }
        return true
    }
}
