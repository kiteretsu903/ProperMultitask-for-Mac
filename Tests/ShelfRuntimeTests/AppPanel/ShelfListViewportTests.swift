import AppKit
import ScreenCaptureKit
import XCTest
@testable import MacTaskbar

final class ShelfListViewportTests: XCTestCase {
    @MainActor func testListEdgesAndEndRowsStayClearAcrossScrollingAndModeChanges() async throws {
        _ = NSApplication.shared
        let activation = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.accessory)
        defer { NSApp.setActivationPolicy(activation) }
        for glass in [false,true] {
            let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
            canvas.style(.init(renderingMode:glass ? .liquidGlass : .normal),appearance:.dark)
            canvas.retry.isHidden = true
            let panel = NSPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
            panel.isOpaque = false; panel.backgroundColor = .clear; panel.isReleasedWhenClosed = false
            panel.level = .screenSaver
            panel.center(); panel.contentView = canvas; panel.orderFrontRegardless()
            NSApp.activate(ignoringOtherApps:true)
            defer { panel.orderOut(nil); panel.contentView = nil }
            let paths = ["Calendar","Chess","Clock","Contacts","Notes"]
            let icons = try paths.map { name -> CGImage in
                let icon = NSWorkspace.shared.icon(forFile:"/System/Applications/"+name+".app")
                return try XCTUnwrap(icon.cgImage(forProposedRect:nil,context:nil,hints:nil))
            }
            let header = ShelfTileContent(id:"section:C",name:"C",detail:"",folder:false,available:true,presentation:.letterHeader)
            let rows: [ShelfTileContent] = (0..<100).map {
                .init(id:"app:\($0)",name:paths[$0%paths.count]+" \($0)",detail:"",folder:false,available:true,artwork:[icons[$0%icons.count]],presentation:.list)
            }
            func project(_ items:[ShelfTileContent], mode:ShelfBrowseMode = .list) {
                canvas.configureBrowse(mode:mode,size:.nine,alphabet:false)
                canvas.project(items,scope:nil,title:"",searching:false,selection:nil)
                canvas.collection.layoutSubtreeIfNeeded()
            }
            func edgeAlphas() throws -> (CGFloat,CGFloat) {
                let mask = try XCTUnwrap(canvas.scroll.layer?.mask as? CAGradientLayer)
                let colors = try XCTUnwrap(mask.colors as? [CGColor])
                return (try XCTUnwrap(colors.first).alpha,try XCTUnwrap(colors.last).alpha)
            }
            func capture(_ name:String) async throws {
                guard let output = ProcessInfo.processInfo.environment["TASKBAR_LIST_VISUAL"] else { return }
                let directory = URL(fileURLWithPath:output)
                try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                canvas.collection.layoutSubtreeIfNeeded(); panel.displayIfNeeded(); CATransaction.flush()
                try await Task.sleep(nanoseconds:100_000_000)
                let shareable = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
                let window = try XCTUnwrap(shareable.windows.first { $0.windowID == CGWindowID(panel.windowNumber) })
                let config = SCStreamConfiguration(); config.width = 2000; config.height = 1440; config.showsCursor = false
                if #available(macOS 15,*) { config.captureDynamicRange = .SDR }
                let image = try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(desktopIndependentWindow:window),configuration:config)
                try XCTUnwrap(NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]))
                    .write(to:directory.appendingPathComponent((glass ? "glass-" : "normal-")+name+".png"))
            }
            project([header]+rows)
            let headerFrame = canvas.modePicker.frame
            XCTAssertGreaterThanOrEqual(canvas.scroll.frame.minY,headerFrame.maxY)
            XCTAssertLessThanOrEqual(canvas.scroll.frame.minY-headerFrame.maxY,10)
            XCTAssertLessThanOrEqual(canvas.bounds.maxY-canvas.scroll.frame.maxY,8)
            canvas.restoreListScroll(0)
            var alpha = try edgeAlphas(); XCTAssertEqual(alpha.0,1); XCTAssertEqual(alpha.1,0)
            let first = try XCTUnwrap(canvas.pageLayout.layoutAttributesForItem(at:IndexPath(item:0,section:0))).frame
            XCTAssertGreaterThan(first.minY,0,"Initial breathing room scrolls with the document")
            try await capture("top")
            canvas.restoreListScroll(423)
            alpha = try edgeAlphas(); XCTAssertEqual(alpha.0,0); XCTAssertEqual(alpha.1,0)
            XCTAssertEqual(canvas.modePicker.frame,headerFrame)
            try await capture("middle")
            canvas.restoreListScroll(.greatestFiniteMagnitude)
            alpha = try edgeAlphas(); XCTAssertEqual(alpha.0,0); XCTAssertEqual(alpha.1,1)
            let last = try XCTUnwrap(canvas.pageLayout.layoutAttributesForItem(at:IndexPath(item:rows.count,section:0))).frame
            XCTAssertTrue(canvas.scroll.documentVisibleRect.contains(last),"Last row is fully visible at the bottom")
            XCTAssertGreaterThan(canvas.scroll.documentVisibleRect.maxY-last.maxY,0)
            try await capture("bottom")
            project([header]+Array(rows.prefix(2)))
            canvas.restoreListScroll(0)
            XCTAssertNil(canvas.scroll.layer?.mask,"A short list needs no faded edges")
            try await capture("short")
            project([header]+rows)
            canvas.restoreListScroll(423)
            project([],mode:.custom)
            XCTAssertNil(canvas.scroll.layer?.mask,"The List mask must not affect Home or Categories")
        }
    }
}
