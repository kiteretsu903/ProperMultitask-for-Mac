import AppKit
import ObjectiveC.runtime

/// Keep Apple's glass optics active without making a taskbar the key window.
/// This private AppKit hook is optional: unsupported signatures inherit AppKit.
@MainActor enum TaskbarGlassAppearance {
    static let isInstalled: Bool = {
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
        let block: @convention(block) (BarPanel) -> ObjCBool = { panel in
            MainActor.assumeIsolated {
                panel.background.prefersActiveGlass ? ObjCBool(true) : inherited(panel,selector)
            }
        }
        let implementation = imp_implementationWithBlock(block)
        guard class_addMethod(BarPanel.self,selector,implementation,encoding) else {
            imp_removeBlock(implementation)
            return false
        }
        return true
    }()
}
