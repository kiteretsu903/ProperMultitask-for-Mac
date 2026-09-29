import XCTest
import AppKit
@testable import MacTaskbar

private final class RecipeIcon: NSImage {
    override func cgImage(forProposedRect proposedDestRect: UnsafeMutablePointer<NSRect>?,
                          context referenceContext: NSGraphicsContext?, hints: [NSImageRep.HintKey:Any]?) -> CGImage? { nil }
}

final class TaskbarIconCacheTests: XCTestCase {
    @MainActor func testIconRecipeWithoutDirectBitmapIsStillRendered() throws {
        _ = NSApplication.shared
        // Deterministic reproduction of the native icon's unavailable-bitmap
        // state, which otherwise depends on IconServices and main-loop timing.
        let icon = RecipeIcon(size: NSSize(width: 16,height: 16),flipped: false) { rect in
            NSColor.red.setFill(); rect.fill(); return true
        }
        let image = try XCTUnwrap(TaskbarIconCache.prepare(icon))
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(image.cgImage(forProposedRect: nil,context: nil,hints: nil)))
        XCTAssertEqual(bitmap.pixelsWide,128)
        XCTAssertTrue((16..<112).contains { y in
            (16..<112).contains { x in (bitmap.colorAt(x: x,y: y)?.alphaComponent ?? 0) > 0.5 }
        },"Native icon recipes must not become transparent cached images")
    }

    @MainActor func testPreparedIconKeepsColorsAndOrientation() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try XCTUnwrap(CGContext(data: nil,width: 16,height: 16,bitsPerComponent: 8,bytesPerRow: 0,
                                             space: space,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for (rect,components) in [(CGRect(x: 0,y: 8,width: 8,height: 8),[CGFloat(1),0,0,1]),
                                  (CGRect(x: 8,y: 8,width: 8,height: 8),[0,1,0,1]),
                                  (CGRect(x: 0,y: 0,width: 8,height: 8),[0,0,1,1]),
                                  (CGRect(x: 8,y: 0,width: 8,height: 8),[1,1,0,1])] {
            context.setFillColor(try XCTUnwrap(CGColor(colorSpace: space,components: components))); context.fill(rect)
        }
        let source = NSImage(cgImage: try XCTUnwrap(context.makeImage()),size: NSSize(width: 16,height: 16))
        let prepared = try XCTUnwrap(TaskbarIconCache.prepare(source))
        let original = NSBitmapImageRep(cgImage: try XCTUnwrap(source.cgImage(forProposedRect: nil,context: nil,hints: nil)))
        let result = NSBitmapImageRep(cgImage: try XCTUnwrap(prepared.cgImage(forProposedRect: nil,context: nil,hints: nil)))
        XCTAssertEqual(result.pixelsWide,128); XCTAssertEqual(result.pixelsHigh,128)
        for (x,y) in [(0.25,0.25),(0.75,0.25),(0.25,0.75),(0.75,0.75)] {
            let expected = try XCTUnwrap(original.colorAt(x: Int(Double(original.pixelsWide)*x),y: Int(Double(original.pixelsHigh)*y))?.usingColorSpace(.sRGB))
            let actual = try XCTUnwrap(result.colorAt(x: Int(128*x),y: Int(128*y))?.usingColorSpace(.sRGB))
            XCTAssertEqual(actual.redComponent,expected.redComponent,accuracy: 0.01)
            XCTAssertEqual(actual.greenComponent,expected.greenComponent,accuracy: 0.01)
            XCTAssertEqual(actual.blueComponent,expected.blueComponent,accuracy: 0.01)
        }
    }

    func testRepeatedRendersReuseImageAndPIDReuseGetsNewArtwork() {
        let cache = TaskbarIconCache()
        let first = TaskbarAppIdentity(pid: 42,launched: 1)
        let second = TaskbarAppIdentity(pid: 42,launched: 2)
        let old = NSImage(size: NSSize(width: 16,height: 16))
        let new = NSImage(size: NSSize(width: 32,height: 32))
        var loads = 0
        for time in [0.0,1,10,59] {
            XCTAssertTrue(cache.image(for: first,now: time) { loads += 1; return old } === old)
        }
        XCTAssertEqual(loads,1)
        cache.retain([second])
        XCTAssertTrue(cache.image(for: second,now: 59) { loads += 1; return new } === new)
        XCTAssertEqual(loads,2)
    }

    func testRefreshFailureKeepsVisibleIconAndSuccessfulRefreshReplacesIt() {
        let cache = TaskbarIconCache(), key = TaskbarAppIdentity(pid: 42,launched: 1)
        let old = NSImage(size: NSSize(width: 16,height: 16))
        let new = NSImage(size: NSSize(width: 32,height: 32))
        XCTAssertTrue(cache.image(for: key,now: 0) { old } === old)
        XCTAssertTrue(cache.image(for: key,now: 61) { nil } === old)
        XCTAssertTrue(cache.image(for: key,now: 62) { XCTFail("A failed refresh must not retry during every scan"); return nil } === old)
        XCTAssertTrue(cache.image(for: key,now: 122) { new } === new)
    }

    @MainActor func testReusedSurfaceStillUpdatesContentSelectionAndSize() throws {
        _ = NSApplication.shared
        let button = TaskButton()
        button.frame = NSRect(x: 0,y: 0,width: 200,height: 32)
        button.text = "First"; button.icon = NSImage(size: NSSize(width: 16,height: 16))
        let style = TaskbarStyle(layout: .floating)
        button.applyStyle(style)
        let surface = try XCTUnwrap(button.subviews.compactMap { $0 as? ControlSurface }.first)
        button.applyStyle(style)
        XCTAssertEqual(surface.label.stringValue,"First")
        XCTAssertFalse(surface.interactionFillVisible)
        button.setSelectionFeedback(true)
        XCTAssertFalse(surface.interactionFillVisible)
        XCTAssertTrue(surface.focusDotVisible)
        XCTAssertFalse(surface.minimizedIndicatorVisible)
        XCTAssertEqual(surface.label.font,NSFont.systemFont(ofSize: 15,weight: .medium))
        XCTAssertEqual(surface.label.textColor,.labelColor)
        button.setSelectionFeedback(false)
        XCTAssertFalse(surface.focusDotVisible)
        XCTAssertFalse(surface.interactionFillVisible)
        XCTAssertEqual(surface.label.font,NSFont.systemFont(ofSize: 15,weight: .medium))
        let icon = NSImage(size: NSSize(width: 32,height: 32))
        button.text = "Second"; button.icon = icon; button.count = 2
        button.selected = true; button.parked = true
        button.frame.size.width = 260
        button.applyStyle(style)
        XCTAssertEqual(surface.label.stringValue,"Second")
        XCTAssertTrue(surface.iconView.image === icon)
        // S uses a 40-point logical surface at 0.8 scale; artwork fills 80%.
        XCTAssertEqual(surface.iconView.frame.width,32)
        XCTAssertEqual(surface.iconView.frame.width*style.size.scale,25.6,accuracy:0.001)
        XCTAssertEqual(surface.frame.width,260)
        XCTAssertEqual(surface.label.font,NSFont.systemFont(ofSize: 15,weight: .medium))
        let count = try XCTUnwrap(surface.subviews.compactMap { $0 as? WindowCountView }.first)
        XCTAssertEqual(count.frame.maxX,surface.bounds.width-10,accuracy:0.001)
        XCTAssertFalse(surface.focusDotVisible)
        XCTAssertFalse(surface.minimizedIndicatorVisible,"Group window states belong on individual preview cards")
        button.parked = false; button.applyStyle(style)
        XCTAssertTrue(surface.focusDotVisible)
        XCTAssertFalse(surface.minimizedIndicatorVisible)
        XCTAssertGreaterThanOrEqual(count.frame.minX-surface.focusDotFrame.maxX,7)
        button.count = 1; button.parked = true; button.applyStyle(style)
        XCTAssertFalse(surface.focusDotVisible)
        XCTAssertTrue(surface.minimizedIndicatorVisible)
        XCTAssertEqual(surface.minimizedIndicatorFrame.width,8)
        button.compactContent = true; button.count = 2; button.parked = false
        button.frame.size.width = 64; button.applyStyle(style)
        XCTAssertTrue(surface.label.isHidden)
        XCTAssertTrue(surface.focusDotVisible)
        XCTAssertGreaterThanOrEqual(surface.focusDotFrame.minX-surface.iconView.frame.maxX,0)
        XCTAssertGreaterThanOrEqual(count.frame.minX-surface.focusDotFrame.maxX,7)
    }
}
