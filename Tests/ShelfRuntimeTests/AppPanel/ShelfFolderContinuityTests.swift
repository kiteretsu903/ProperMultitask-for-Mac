import AppKit
import TaskbarCore
import XCTest
@testable import MacTaskbar

final class ShelfFolderContinuityTests: XCTestCase {
    @MainActor func testSmallAndLargeSourceContoursMatchMotionAndRestoreAcrossMaterials() async throws {
        _ = NSApplication.shared
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            for size in [ShelfFolderSize.small,.nine] {
                let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
                let panel = NSPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
                panel.contentView = canvas; panel.orderFrontRegardless()
                defer { canvas.cancelContentMotion(); panel.orderOut(nil) }
                canvas.style(.init(renderingMode:mode),appearance:.dark)
                let folder = ShelfTileContent(id:"folder:f",name:"Folder",detail:"",folder:true,available:true,
                    artwork:[ShelfTileContent.placeholder],size:size,previewIDs:["app:0"])
                canvas.rootPositions = [folder.id:.init(page:4,column:4,row:size == .small ? 0 : 3)]
                canvas.project([folder],scope:nil,title:"",searching:false,selection:nil); canvas.setOffset(4)
                let deadline = CACurrentMediaTime()+0.8
                while canvas.collection.visibleItems().isEmpty && CACurrentMediaTime() < deadline {
                    canvas.collection.layoutSubtreeIfNeeded()
                    try await Task.sleep(for:.milliseconds(20))
                }
                let source = try XCTUnwrap(canvas.collection.visibleItems().first?.view as? ShelfTile)
                let originalBody = source.visibleArtworkFrame
                let reference = source.folderCornerReferenceSize
                let anchor = try XCTUnwrap(canvas.folderAnchor(folder.id))
                XCTAssertTrue(canvas.bounds.contains(anchor),"Source on page 5 must remain in the visible canvas")
                canvas.project([.init(id:"app:0",name:"Application",detail:"",folder:false,available:true,
                    artwork:[ShelfTileContent.placeholder])],scope:folder.id,title:"Folder",searching:false,selection:nil)
                canvas.setOffset(0); canvas.animateScopeChange(anchor:anchor)
                let live = canvas.folderSurface
                XCTAssertEqual(live.folderCornerReference!,reference,accuracy:0.000001)
                XCTAssertEqual(live.folderOutline,TemplateCapsule.path(in:live.bounds,cornerReferenceSize:reference))
                XCTAssertEqual(canvas.folderSurfaceMotion.radius,reference*0.365,accuracy:0.000001)
                let backend = live.subviews.first { $0 is FolderGlassSurface }
                if mode == .liquidGlass { XCTAssertNotNil(backend) }
                try await Task.sleep(for:.milliseconds(100))
                let displayedFrame = live.frame, displayedReference = live.folderCornerReference!
                canvas.animateFolderClose { canvas.project([folder],scope:nil,title:"",searching:false,selection:nil); canvas.setOffset(4) }
                XCTAssertEqual(live.frame,displayedFrame)
                XCTAssertEqual(live.folderCornerReference!,displayedReference,accuracy:0.000001)
                if let backend { XCTAssertTrue(live.subviews.contains { $0 === backend }) }
                try await Task.sleep(for:.milliseconds(450))
                XCTAssertNil(canvas.folderMorph)
                XCTAssertEqual(canvas.collection.alphaValue,1)
                XCTAssertFalse(canvas.collection.isHidden)
                let restored = try XCTUnwrap(canvas.collection.visibleItems().first?.view as? ShelfTile)
                XCTAssertEqual(restored.visibleArtworkFrame,originalBody,"Motion must not resize stationary folder artwork")
                XCTAssertEqual(restored.alphaValue,1)
            }
        }
    }

    @MainActor func testMultiPageMorphIncludesOnlyActivePageAndCaptionsFollowArtwork() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let panel = NSPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = canvas; panel.orderFrontRegardless()
        defer { canvas.cancelContentMotion(); panel.orderOut(nil) }
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.light)
        let apps = (0..<47).map { ShelfTileContent(id:"app:\($0)",name:"Application \($0)",detail:"",folder:false,available:true,artwork:[ShelfTileContent.placeholder]) }
        let folder = ShelfTileContent(id:"folder:f",name:"Other",detail:"",folder:true,available:true,
            artwork:Array(repeating:ShelfTileContent.placeholder,count:12),size:.nine,previewIDs:(0..<12).map { "app:\($0)" })
        canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
        let anchor = try XCTUnwrap(canvas.folderAnchor(folder.id))
        canvas.project(apps,scope:folder.id,title:"Other",searching:false,selection:nil)
        canvas.setOffset(0)
        let expanded = canvas.folderSurface.frame
        let morph = try XCTUnwrap(canvas.folderMorph)
        for page in 0..<canvas.pages {
            canvas.setOffset(Double(page)); morph.begin(in:canvas)
            XCTAssertEqual(canvas.collection.alphaValue,0,"Even newly materialized native cells must not draw behind the foreground")
            XCTAssertTrue(canvas.collection.isHidden,"Native cells must leave the compositor during the foreground bridge")
            let expected = Set(canvas.pageLayout.indices(on:page).map { apps[$0].id })
            XCTAssertEqual(Set(morph.flights.filter { !$0.sourceOnly }.map(\.id)),expected)
            let outline = NSRect(x:(anchor.minX+expanded.minX)/2,y:(anchor.minY+expanded.minY)/2,
                                 width:(anchor.width+expanded.width)/2,height:(anchor.height+expanded.height)/2)
            morph.update(outline:outline,expanded:expanded)
            XCTAssertEqual(morph.artwork.mask,morph.artworkMask)
            for flight in morph.flights where !flight.sourceOnly {
                let caption = try XCTUnwrap(flight.caption)
                XCTAssertNotNil(caption.contents)
                let scale = flight.layer.frame.width/flight.target.width
                XCTAssertEqual(caption.frame.width,flight.captionTarget.width*scale,accuracy:0.00001)
                XCTAssertEqual(caption.frame.midX-flight.layer.frame.midX,
                    (flight.captionTarget.midX-flight.target.midX)*scale,accuracy:0.00001)
                XCTAssertEqual(caption.frame.midY-flight.layer.frame.midY,
                    (flight.captionTarget.midY-flight.target.midY)*scale,accuracy:0.00001)
                if !flight.previewed {
                    XCTAssertEqual(flight.layer.frame,ShelfFolderGeometry.pose(flight.target,expanded:expanded,current:outline))
                }
            }
            morph.update(outline:expanded,expanded:expanded)
            for flight in morph.flights where !flight.sourceOnly {
                XCTAssertEqual(flight.layer.frame,flight.target)
                XCTAssertEqual(flight.caption?.frame,flight.captionTarget)
            }
            morph.endMotion(); XCTAssertEqual(canvas.collection.alphaValue,1); XCTAssertFalse(canvas.collection.isHidden)
            XCTAssertTrue(morph.artwork.sublayers?.isEmpty ?? true)
        }
    }
}
