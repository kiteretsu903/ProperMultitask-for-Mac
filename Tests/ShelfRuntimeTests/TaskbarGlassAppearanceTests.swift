import AppKit
import ObjectiveC.runtime
import XCTest
@testable import MacTaskbar

@MainActor final class TaskbarGlassAppearanceTests: XCTestCase {
    func testModeSwitchPreservesPanelAndFocusAndForwardsNormalAppearance() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass requires macOS 26") }
        _ = NSApplication.shared
        let display = try XCTUnwrap(DisplayState.read().first)
        let panel = BarPanel(display:display,readPresentationSpace:{ nil },
                             attachFullscreenSpace:{ _,_ in },attachDesktopSpace:{ _,_ in },
                             readDesktopMembership:{ _ in [] },readOrdinaryDesktopSpaces:{ [] })
        defer { panel.orderOut(nil) }
        let selector = NSSelectorFromString("_hasActiveAppearance")
        guard let inheritedMethod = class_getInstanceMethod(NSPanel.self,selector) else {
            throw XCTSkip("AppKit appearance hook unavailable")
        }
        let booleanMethod = try XCTUnwrap(class_getInstanceMethod(NSWindow.self,#selector(getter:NSWindow.isKeyWindow)))
        let inheritedType = method_copyReturnType(inheritedMethod)
        let booleanType = method_copyReturnType(booleanMethod)
        defer { free(inheritedType); free(booleanType) }
        guard method_getNumberOfArguments(inheritedMethod) == 2,
              strcmp(inheritedType,booleanType) == 0 else { throw XCTSkip("AppKit appearance ABI changed") }
        XCTAssertTrue(TaskbarGlassAppearance.isInstalled,"Compatible AppKit must install the override")
        typealias Appearance = @convention(c) (AnyObject,Selector) -> ObjCBool
        let original = unsafeBitCast(try XCTUnwrap(class_getMethodImplementation(NSPanel.self,selector)),to:Appearance.self)
        let actual = unsafeBitCast(try XCTUnwrap(class_getMethodImplementation(BarPanel.self,selector)),to:Appearance.self)
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        for layout in TaskbarLayout.allCases {
            for mode in [SurfaceRenderingMode.normal,.liquidGlass,.normal,.liquidGlass] {
                let style = TaskbarStyle(layout:layout,size:.xs,renderingMode:mode)
                panel.background.configure(style)
                panel.shelfButton.applyStyle(style)
                XCTAssertEqual(actual(panel,selector).boolValue,mode == .liquidGlass || original(panel,selector).boolValue)
                XCTAssertFalse(panel.canBecomeKey); XCTAssertFalse(panel.canBecomeMain)
                XCTAssertFalse(panel.isKeyWindow); XCTAssertFalse(panel.isMainWindow)
                XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier,frontmost)
                XCTAssertEqual(panel.shelfButton.style.metrics.controlHeight,22.4,accuracy:0.001)
            }
        }
    }
}
