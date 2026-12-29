import AppKit
import ObjectiveC.runtime

/// Keep Apple's glass optics active without making a taskbar the key window.
/// Unsupported private signatures leave native behavior intact.
@MainActor enum TaskbarGlassAppearance {
    // Tahoe can flip the glass independently of the taskbar's separate foreground.
    @available(macOS 26, *)
    static let makeTahoeButtonGlass: (@MainActor () -> NSGlassEffectView)? = {
        guard #unavailable(macOS 27) else { return nil }
        let selector = NSSelectorFromString("set_adaptiveAppearance:")
        guard let method = class_getInstanceMethod(NSGlassEffectView.self,selector),
              let integerSetter = class_getInstanceMethod(NSControl.self,#selector(setter: NSControl.integerValue)),
              let encoding = method_getTypeEncoding(method),
              let expected = method_getTypeEncoding(integerSetter),
              strcmp(encoding,expected) == 0 else { return nil }
        typealias Setter = @convention(c) (NSGlassEffectView,Selector,Int) -> Void
        let setAdaptation = unsafeBitCast(method_getImplementation(method),to:Setter.self)
        return {
            let glass = NSGlassEffectView()
            glass.style = .regular
            setAdaptation(glass,selector,1) // Tahoe's adaptiveAppearance.off
            return glass
        }
    }()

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
