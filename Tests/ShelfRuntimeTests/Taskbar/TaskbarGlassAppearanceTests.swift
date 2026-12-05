import AppKit
import ObjectiveC.runtime
import XCTest
@testable import MacTaskbar

@MainActor final class TaskbarGlassAppearanceTests: XCTestCase {
    func testShelfKeepsActiveGlassAcrossTheGenieWrapper() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native glass requires macOS 26") }
        _ = NSApplication.shared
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
        XCTAssertTrue(TaskbarGlassAppearance.isShelfInstalled)
        let panel = ShelfPanel(contentRect:CGRect(x:0,y:0,width:1000,height:800),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:800,height:540))
        let host = ShelfRevealHost(canvas:canvas,shadowInset:32)
        panel.contentView = host
        typealias Appearance = @convention(c) (AnyObject,Selector) -> ObjCBool
        let original = unsafeBitCast(try XCTUnwrap(class_getMethodImplementation(NSPanel.self,selector)),to:Appearance.self)
        let actual = unsafeBitCast(try XCTUnwrap(class_getMethodImplementation(ShelfPanel.self,selector)),to:Appearance.self)
        XCTAssertEqual(actual(panel,selector).boolValue,original(panel,selector).boolValue)
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.light)
        XCTAssertTrue(actual(panel,selector).boolValue)
        let surface = ShelfGenieSurface(frame:panel.contentLayoutRect)
        panel.contentView = surface
        surface.prepare(host:host,source:CGRect(x:50,y:60,width:864,height:604),viewport:surface.bounds,scale:2)
        XCTAssertTrue(actual(panel,selector).boolValue)
        XCTAssertFalse(panel.isKeyWindow)
        surface.restoreForMaterialChange()
        canvas.style(.init(),appearance:.light)
        XCTAssertEqual(actual(panel,selector).boolValue,original(panel,selector).boolValue)
        surface.detach()
    }
}
