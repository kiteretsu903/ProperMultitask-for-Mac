import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfBrowseTests: XCTestCase {
    @MainActor func testFolderCornersFollowEveryRootFootprintThroughOpenResizeAndClose() async throws {
        _ = NSApplication.shared
        let context = try XCTUnwrap(CGContext(data:nil,width:2,height:2,bitsPerComponent:8,bytesPerRow:8,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.systemBlue.cgColor); context.fill(CGRect(x:0,y:0,width:2,height:2))
        let decoded = try XCTUnwrap(context.makeImage())
        let cases: [(ShelfFolderSize,Bool)] = [(.small,false),(.four,false),(.nine,false),(.eighteen,false),(.four,true),(.nine,true),(.eighteen,true),(.twentySeven,true)]
        for (size,category) in cases {
            let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
            let window = NSWindow(contentRect:canvas.frame,styleMask:[.borderless],backing:.buffered,defer:false)
            window.isReleasedWhenClosed = false; window.contentView = canvas
            defer { window.contentView = nil; window.close() }
            canvas.style(.init())
            let restingOpacity = try XCTUnwrap(canvas.folderSurface.layer).opacity
            canvas.configureBrowse(mode:category ? .categories : .custom,size:size == .twentySeven ? .eighteen : size,alphabet:false)
            let folder = ShelfTileContent(id:"folder:test",name:"Tools",detail:"",folder:true,available:true,artwork:[ShelfTileContent.placeholder],size:size,category:category)
            let apps = (0..<20).map { ShelfTileContent(id:"app:\($0)",name:"App \($0)",detail:"",folder:false,available:true) }
            canvas.rootPositions = [folder.id:.init(page:1,column:0,row:0)]
            canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
            canvas.setOffset(1)
            let tile = try XCTUnwrap(canvas.content.tile(at:0))
            canvas.applyArtwork([0:[decoded]])
            XCTAssertTrue(tile.content?.artwork.first === decoded)
            _ = try XCTUnwrap(canvas.folderAnchor(folder.id))
            let root = canvas.content
            canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
            XCTAssertTrue(root.tile(at:0)?.content?.artwork.first === decoded,"Retaining the root must not restore placeholder artwork")
            canvas.animateScopeChange()
            window.layoutIfNeeded(); canvas.displayIfNeeded(); CATransaction.flush()
            XCTAssertTrue(canvas.folderForegroundClip.layer?.contentsAreFlipped() == true,"The foreground must remain Y-down in its mounted layer hierarchy")
            XCTAssertFalse(try XCTUnwrap(canvas.folderSurface.layer).contentsAreFlipped())
            if !ShelfInteractionMotion.reduced {
                let morph = try XCTUnwrap(canvas.folderMorph)
                XCTAssertTrue(morph.overlay.layer?.contentsAreFlipped() == true)
                XCTAssertTrue(canvas.folderSurface.masksOutlineExternally)
                XCTAssertEqual(canvas.folderSurface.frame,canvas.bounds)
                let mask = try XCTUnwrap(canvas.folderSurface.layer?.mask)
                let animation = try XCTUnwrap(mask.animation(forKey:"shelf-folder-path") as? CAKeyframeAnimation)
                let paths = try XCTUnwrap(animation.values as? [CGPath])
                let first = try XCTUnwrap(paths.first).boundingBoxOfPath
                let expanded = canvas.folderSurface.frame
                let anchorRectInSurface = morph.anchor.offsetBy(dx:-expanded.minX,dy:-expanded.minY)
                XCTAssertEqual(first.minY,expanded.height-anchorRectInSurface.maxY,accuracy:0.01,"Normal material masks must convert the canvas anchor into Y-up surface bounds")
                XCTAssertGreaterThan(abs(first.minY-anchorRectInSurface.minY),1,"The fixture must distinguish Y-up from an uninverted top-left mask")
            }
            try await Task.sleep(for:.milliseconds(440))
            window.layoutIfNeeded(); canvas.displayIfNeeded(); CATransaction.flush()
            XCTAssertFalse(canvas.contentMotionActive)
            XCTAssertFalse(canvas.folderSurface.masksOutlineExternally)
            XCTAssertEqual(canvas.folderSurface.frame,canvas.folderFrame)
            XCTAssertTrue(canvas.folderForegroundClip.layer?.contentsAreFlipped() == true)
            XCTAssertNil(canvas.folderSurface.layer?.mask)
            XCTAssertEqual(try XCTUnwrap(canvas.folderSurface.layer).opacity,restingOpacity)
            XCTAssertEqual(try XCTUnwrap(canvas.folderSurface.folderCornerReference),tile.folderCornerReferenceSize,accuracy:0.01)
            XCTAssertEqual(canvas.content.alphaValue,1)
            XCTAssertFalse(canvas.content.isHidden)
            window.setContentSize(NSSize(width:760,height:600))
            window.layoutIfNeeded()
            canvas.needsLayout = true; canvas.layoutSubtreeIfNeeded()
            XCTAssertEqual(try XCTUnwrap(root.enclosingScrollView).contentView.bounds.minX,760,accuracy:0.01,"The retained root keeps its page across resize")
            let resizedTile = try XCTUnwrap(root.tile(at:0))
            XCTAssertTrue(resizedTile.content?.artwork.first === decoded,"Retained-root relayout must preserve decoded artwork")
            XCTAssertEqual(try XCTUnwrap(canvas.folderSurface.folderCornerReference),resizedTile.folderCornerReferenceSize,accuracy:0.01)
            let point = NSPoint(x:canvas.heading.frame.midX,y:canvas.heading.frame.midY)
            let headingHit = try XCTUnwrap(canvas.hitTest(canvas.convert(point,to:canvas.superview)))
            XCTAssertTrue(headingHit === canvas.heading || headingHit.isDescendant(of:canvas.heading),"The reparented heading retains input routing")
            func hit(at point: NSPoint) -> NSView? {
                canvas.hitTest(canvas.convert(point,to:canvas.superview))
            }
            let member = try XCTUnwrap(canvas.content.tile(at:0))
            let memberPoint = canvas.convert(NSPoint(x:member.bounds.midX,y:member.bounds.midY),from:member)
            XCTAssertTrue(hit(at:memberPoint) === member,"Populated cells retain geometry-based tile routing")
            let emptyPoint = NSPoint(x:canvas.scroll.frame.minX+2,y:canvas.scroll.frame.midY)
            let emptyHit = try XCTUnwrap(hit(at:emptyPoint))
            XCTAssertTrue(emptyHit === canvas.content || emptyHit.isDescendant(of:canvas.content),"Empty folder space must reach the content")
            var destination: NSView? = emptyHit
            while let view = destination, !view.registeredDraggedTypes.contains(ShelfCanvas.dragType) { destination = view.superview }
            XCTAssertTrue(destination === canvas.content,"Empty folder space must reach the registered content drag destination")
            let outsidePoint = NSPoint(x:canvas.folderSurface.frame.minX/2,y:canvas.folderSurface.frame.midY)
            XCTAssertTrue(hit(at:outsidePoint) === canvas,"Empty space outside the folder must close it through the canvas")
            var cancelledCloseCompleted = false
            if category {
                let backPoint = NSPoint(x:canvas.allCategoriesButton.frame.midX,y:canvas.allCategoriesButton.frame.midY)
                let backHit = try XCTUnwrap(hit(at:backPoint))
                XCTAssertTrue(backHit === canvas.allCategoriesButton || backHit.isDescendant(of:canvas.allCategoriesButton))
                canvas.animateFolderClose { cancelledCloseCompleted = true }
                XCTAssertTrue(canvas.allCategoriesButton.isHidden)
                canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
                let backLayer = try XCTUnwrap(canvas.allCategoriesButton.layer)
                XCTAssertNil(backLayer.animation(forKey:"shelf-folder-opacity"),"Reprojection must clear animations even from controls hidden by closing")
                XCTAssertNil(backLayer.animation(forKey:"shelf-folder-transform"))
                XCTAssertTrue(CATransform3DIsIdentity(backLayer.transform))
            } else {
                canvas.setEditingApps(true)
                XCTAssertTrue(hit(at:emptyPoint) === canvas,"Empty editing space must still exit editing")
                canvas.setEditingApps(false)
                canvas.configuration.columns -= 1
                canvas.layoutSubtreeIfNeeded()
                let source = try XCTUnwrap(root.tile(at:0))
                XCTAssertEqual(try XCTUnwrap(canvas.folderMorph).anchor,canvas.convert(source.visibleArtworkFrame,from:source),"A grid-only change must refresh the closing anchor")
            }
            // Drag cancellation can restore the scope directly, without another anchor request.
            let restoredFolder = try XCTUnwrap(root.tile(at:0)?.content)
            canvas.project([restoredFolder],scope:nil,title:"",searching:false,selection:nil)
            canvas.setOffset(1)
            XCTAssertNil(canvas.folderMorph)
            canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
            XCTAssertNotNil(canvas.folderMorph,"Restoring a scope must recreate its closing morph")
            XCTAssertEqual(try XCTUnwrap(root.tile(at:0)).morphArtworkHidden,!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            canvas.animateFolderClose {
                canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
                canvas.setOffset(1)
            }
            if !ShelfInteractionMotion.reduced { XCTAssertNotNil(canvas.folderMorph?.overlay.superview,"Restored scopes must animate their close") }
            try await Task.sleep(for:.milliseconds(380))
            XCTAssertFalse(cancelledCloseCompleted,"Reprojection must cancel the previous close completion")
            XCTAssertFalse(canvas.contentMotionActive)
            XCTAssertNil(canvas.folderMorph)
            XCTAssertNil(canvas.folderSurface.layer?.mask)
            XCTAssertFalse(canvas.rootBackdrop.isHidden)
            XCTAssertEqual(canvas.rootBackdrop.alphaValue,1)
            XCTAssertFalse(canvas.rootBackdrop.layer?.shouldRasterize ?? true)
            XCTAssertFalse(try XCTUnwrap(canvas.content.tile(at:0)).morphArtworkHidden)
            if size == .small && !category {
                canvas.style(.init())
                canvas.rootPositions = [folder.id:.init(page:0,column:0,row:4)]
                canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
                canvas.setOffset(0)
                let bottomAnchor = try XCTUnwrap(canvas.folderAnchor(folder.id))
                canvas.project(Array(apps.prefix(4)),scope:folder.id,title:folder.name,searching:false,selection:nil)
                XCTAssertGreaterThan(bottomAnchor.minY,canvas.folderFrame.maxY)
                canvas.animateScopeChange()
                if !ShelfInteractionMotion.reduced {
                    XCTAssertTrue(canvas.folderSurface.masksOutlineExternally)
                    XCTAssertTrue(canvas.folderSurface.frame.contains(bottomAnchor))
                    XCTAssertTrue(canvas.folderSurface.frame.contains(canvas.folderFrame))
                }
                canvas.cancelContentMotion()
                XCTAssertFalse(canvas.folderSurface.masksOutlineExternally)
                XCTAssertEqual(canvas.folderSurface.frame,canvas.folderFrame)
            }
            if size == .nine && !category {
                canvas.style(.init())
                canvas.rootPositions = [folder.id:.init(page:3,column:0,row:0)]
                canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
                canvas.setOffset(0)
                XCTAssertNil(canvas.content.tile(at:0))
                _ = try XCTUnwrap(canvas.folderAnchor(folder.id))
                canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
                canvas.animateScopeChange()
                if !ShelfInteractionMotion.reduced {
                    let fallbackMorph = try XCTUnwrap(canvas.folderMorph)
                    XCTAssertNotNil(fallbackMorph.sourcePreviewLayer.contents,"Unprepared Normal fallback must retain its preview across animate's endMotion")
                    let fillAlpha = fallbackMorph.sourcePlate.fillColor?.alpha ?? 0
                    XCTAssertGreaterThan(fillAlpha,0,"Unprepared Normal fallback must retain a non-clear plate fill")
                }
                canvas.cancelContentMotion()
                canvas.style(.init(renderingMode:.liquidGlass))
                canvas.project([folder],scope:nil,title:"",searching:false,selection:nil)
                canvas.setOffset(0)
                XCTAssertNil(canvas.content.tile(at:0))
                let anchor = try XCTUnwrap(canvas.folderAnchor(folder.id))
                XCTAssertGreaterThan(anchor.minX,canvas.bounds.width)
                XCTAssertNotNil(canvas.folderMorph,"Unprepared off-page tiles must retain a fallback folder morph")
                canvas.project(apps,scope:folder.id,title:folder.name,searching:false,selection:nil)
                canvas.animateScopeChange()
                if !ShelfInteractionMotion.reduced {
                    if canvas.rendersLiquidGlass {
                        XCTAssertTrue(canvas.folderSurface.isHidden)
                        XCTAssertEqual(canvas.folderSurface.frame,canvas.folderFrame)
                        XCTAssertFalse(canvas.folderSurface.masksOutlineExternally)
                        let morph = try XCTUnwrap(canvas.folderMorph)
                        XCTAssertTrue(morph.overlay.superview === canvas)
                        XCTAssertNotNil(morph.glassPlate.animation(forKey:"shelf-folder-bounds"))
                        XCTAssertNotNil(morph.glassPlate.animation(forKey:"shelf-folder-position"))
                    } else {
                        XCTAssertNotNil(canvas.folderSurface.layer?.mask)
                    }
                }
                canvas.cancelContentMotion()
            }
        }
    }

    private func app(_ id:String,_ name:String,_ category:String? = nil) -> ShelfApplication {
        ShelfApplication(id:id,name:name,url:URL(fileURLWithPath:"/Applications/"+name+".app"),alternatives:[],revision:"1",keys:[ShelfSearch.normalize(name)],category:category)
    }
    @MainActor func testModeSearchAlphabetAndCategoryNavigationPreserveCustomLayout() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let root = directory.appendingPathComponent("Apps")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let values = (0..<32).map { i in app("test.app.\(i)",i < 16 ? "Alpha \(i)" : "Zulu \(i)",i%2 == 0 ? "public.app-category.music" : "public.app-category.utilities") }
        for value in values {
            let contents = root.appendingPathComponent(value.name+".app/Contents")
            try FileManager.default.createDirectory(at:contents,withIntermediateDirectories:true)
            let plist = ["CFBundleIdentifier":value.id,"CFBundleName":value.name,"CFBundlePackageType":"APPL","CFBundleExecutable":"fixture","LSApplicationCategoryType":value.category!]
            try PropertyListSerialization.data(fromPropertyList:plist,format:.xml,options:0).write(to:contents.appendingPathComponent("Info.plist"))
            try FileManager.default.createDirectory(at:contents.appendingPathComponent("MacOS"),withIntermediateDirectories:true)
            let executable = contents.appendingPathComponent("MacOS/fixture")
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to:executable)
            try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:executable.path)
        }
        var tree = ShelfArrangement(root:["folder:owned"]+values.dropFirst(3).map(\.id),folders:["folder:owned":ShelfFolder(name:"My order",apps:Array(values.prefix(3).map(\.id)),size:.four)])
        tree.applePresetVersion = 1
        let layoutURL = directory.appendingPathComponent("launcher-layout.json")
        let original = try JSONEncoder().encode(tree); try original.write(to:layoutURL)
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[root]))
        portal.configure(.init(),alignment:.center,animation:.scale)
        portal.start(); try await Task.sleep(nanoseconds:350_000_000)
        let screen = try XCTUnwrap(NSScreen.main)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:.init())
        try await Task.sleep(nanoseconds:500_000_000)
        let canvas = try XCTUnwrap(portal.canvas)
        let initial = portal.persistenceState.layout
        let accepted = portal.persistenceState.accepted
        portal.switchBrowseMode(.categories)
        XCTAssertEqual(canvas.items.count,2)
        XCTAssertTrue(canvas.items.allSatisfy { $0.folder && $0.size == .nine })
        XCTAssertNil(canvas.beginDrag?("category:Music"),"Body input is blocked until the mode transition settles")
        let transitionDeadline = CACurrentMediaTime()+2
        while canvas.browseTransition.active && CACurrentMediaTime() < transitionDeadline { try await Task.sleep(for:.milliseconds(5)) }
        XCTAssertFalse(canvas.browseTransition.active)
        let nonce = canvas.beginDrag?("category:Music")
        XCTAssertNotNil(nonce)
        let beforeMembers = Dictionary(uniqueKeysWithValues:canvas.items.map { ($0.id,$0.previewIDs) })
        let positions: [String:ShelfGrid.Position] = ["category:Utilities":.init(page:0,column:0,row:0),"category:Music":.init(page:0,column:2,row:0)]
        XCTAssertTrue(canvas.commitSpatialDrop?("category:Music",positions,canvas.pageLayout.geometry.columns,canvas.pageLayout.geometry.rows) == true)
        canvas.endDrag?()
        XCTAssertEqual(canvas.items.map(\.id),["category:Utilities","category:Music"])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues:canvas.items.map { ($0.id,$0.previewIDs) }),beforeMembers)
        XCTAssertFalse(portal.reorderCategories(["category:Music":.init(page:0,column:0,row:0)],columns:10,rows:6))
        XCTAssertFalse(portal.reorderCategories(["category:Music":.init(page:0,column:0,row:0),"category:Utilities":.init(page:0,column:0,row:0)],columns:10,rows:6))
        XCTAssertFalse(portal.change(.dissolve("category:Music")))
        XCTAssertFalse(canvas.contextMenuForItem?("category:Music").items.contains(where:{$0.title == "Rename Folder…"}) ?? true)
        portal.setCategorySize(.four)
        XCTAssertTrue(canvas.items.allSatisfy { $0.size == .four })
        let crossPage: [String:ShelfGrid.Position] = ["category:Utilities":.init(page:0,column:0,row:0),"category:Music":.init(page:1,column:0,row:0)]
        XCTAssertTrue(portal.reorderCategories(crossPage,columns:canvas.pageLayout.geometry.columns,rows:canvas.pageLayout.geometry.rows))
        XCTAssertEqual(canvas.pageLayout.geometry.page(for:1),1,"Cross-page placement must not be packed back into page zero")
        canvas.activate?("category:Music")
        XCTAssertEqual(portal.intent.folder,"category:Music")
        XCTAssertEqual(canvas.items.count,16)
        XCTAssertNil(canvas.beginDrag?(canvas.items[0].id))
        XCTAssertFalse(canvas.editingApps)
        // Switch directly out of an expanded category, including an active transition.
        portal.switchBrowseMode(.list)
        XCTAssertNil(portal.intent.folder); XCTAssertTrue(canvas.verticalList)
        XCTAssertEqual(canvas.items.filter { $0.presentation == .list }.count,32)
        canvas.scrollToListItem("section:Z")
        let savedY = canvas.listScrollY; XCTAssertGreaterThan(savedY,0)
        portal.toggleAlphabet()
        XCTAssertTrue(portal.alphabetPresented); XCTAssertEqual(canvas.items.count,27)
        XCTAssertFalse(canvas.items.first(where:{$0.id == "letter:B"})!.available)
        canvas.activate?("letter:B"); XCTAssertTrue(portal.alphabetPresented)
        canvas.activate?("letter:A"); XCTAssertFalse(portal.alphabetPresented); XCTAssertEqual(canvas.listScrollY,0,accuracy:1)
        canvas.scrollToListItem("section:Z")
        canvas.search.text = "Alpha"; canvas.queryChanged?("Alpha")
        try await Task.sleep(nanoseconds:100_000_000)
        XCTAssertFalse(canvas.verticalList); XCTAssertTrue(canvas.items.allSatisfy { $0.name.hasPrefix("Alpha") })
        canvas.search.text = ""; canvas.queryChanged?("")
        try await Task.sleep(nanoseconds:100_000_000)
        XCTAssertTrue(canvas.verticalList); XCTAssertEqual(canvas.listScrollY,savedY,accuracy:1)
        for mode in [ShelfBrowseMode.custom,.categories] {
            portal.switchBrowseMode(mode)
            try await Task.sleep(nanoseconds:300_000_000)
            portal.switchBrowseMode(.list)
            try await Task.sleep(nanoseconds:300_000_000)
            XCTAssertEqual(canvas.listScrollY,savedY,accuracy:1,"Switching views within one opening retains List position")
        }
        let anchor = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32)
        // Test both a settled close and a reversal before the close finishes.
        for closeDelay: UInt64 in [600_000_000,0] {
            canvas.restoreListScroll(savedY)
            portal.toggle(at:anchor,on:screen,style:.init())
            if closeDelay > 0 { try await Task.sleep(nanoseconds:closeDelay) }
            portal.toggle(at:anchor,on:screen,style:.init())
            try await Task.sleep(nanoseconds:600_000_000)
            XCTAssertEqual(canvas.listScrollY,0,accuracy:1,"A fresh opening starts List at the top")
        }
        canvas.restoreListScroll(savedY)
        portal.switchBrowseMode(.custom)
        XCTAssertEqual(canvas.items.first?.id,"folder:owned")
        XCTAssertEqual(portal.persistenceState.layout,initial)
        XCTAssertEqual(portal.persistenceState.accepted,accepted)
        XCTAssertEqual(try Data(contentsOf:layoutURL),original)
        portal.dismiss(.settings)
        portal.toggle(at:anchor,on:screen,style:.init())
        try await Task.sleep(nanoseconds:600_000_000)
        portal.switchBrowseMode(.list)
        try await Task.sleep(nanoseconds:300_000_000)
        XCTAssertEqual(canvas.listScrollY,0,accuracy:1,"Reopening in Home also clears the previous List position")
        portal.switchBrowseMode(.categories)
        try await portal.stop()
        let preferences = ShelfBrowsePreferences.load(from:directory.appendingPathComponent("shelf-browse.json"))
        XCTAssertEqual(preferences.mode,.categories); XCTAssertEqual(preferences.categorySize,.four)
        XCTAssertEqual(preferences.categoryOrder,["category:Utilities","category:Music"])
        XCTAssertEqual(preferences.categoryPlacement?.positions["category:Music"]?.page,1)
        XCTAssertNil(preferences.categoryPlacement?.positions(for:["category:Music"],columns:4,rows:4,size:.four))
    }

    @MainActor func testCategoriesMixedEighteenLayoutNarrowFallbackShadowBleedAndPopupMenu() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let root = directory.appendingPathComponent("Apps")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let categorySpecs: [(String,Int)] = [
            ("public.app-category.business",4),
            ("public.app-category.developer-tools",11),
            ("public.app-category.education",2),
            ("public.app-category.entertainment",6),
            ("public.app-category.finance",1),
            ("public.app-category.music",12)
        ]
        var index = 0
        for (category,count) in categorySpecs {
            for _ in 0..<count {
                let name = "App \(String(format:"%02d",index))"
                let id = "test.mix.\(index)"
                index += 1
                let contents = root.appendingPathComponent(name+".app/Contents")
                try FileManager.default.createDirectory(at:contents.appendingPathComponent("MacOS"),withIntermediateDirectories:true)
                let plist = ["CFBundleIdentifier":id,"CFBundleName":name,"CFBundlePackageType":"APPL","CFBundleExecutable":"fixture","LSApplicationCategoryType":category]
                try PropertyListSerialization.data(fromPropertyList:plist,format:.xml,options:0).write(to:contents.appendingPathComponent("Info.plist"))
                let executable = contents.appendingPathComponent("MacOS/fixture")
                try Data("#!/bin/sh\nexit 0\n".utf8).write(to:executable)
                try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:executable.path)
            }
        }
        let portal = ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[root]))
        portal.configure(.init(columns:8,rows:5,width:1000,height:720),alignment:.center,animation:.scale)
        portal.start(); try await Task.sleep(nanoseconds:350_000_000)
        let screen = try XCTUnwrap(NSScreen.main)
        portal.toggle(at:NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY,width:32,height:32),on:screen,style:.init(renderingMode:.liquidGlass))
        try await Task.sleep(nanoseconds:500_000_000)
        let canvas = try XCTUnwrap(portal.canvas)
        portal.switchBrowseMode(.categories)
        let deadline = CACurrentMediaTime()+2
        while canvas.browseTransition.active && CACurrentMediaTime() < deadline { try await Task.sleep(for:.milliseconds(5)) }

        // Root grid scroll view bleeds 36pt vertically for exterior shadows without shifting tiles or stealing header hits.
        XCTAssertEqual(canvas.scroll.frame.minY,48,accuracy:0.01)
        XCTAssertEqual(canvas.scroll.frame.maxY,canvas.bounds.height-12,accuracy:0.01)
        let firstFrame = try XCTUnwrap(canvas.pageLayout.frame(at:0))
        XCTAssertEqual(canvas.convert(firstFrame,from:canvas.content).minY,84,accuracy:0.01)
        let densityPoint = canvas.convert(NSPoint(x:canvas.densityPicker.frame.midX,y:canvas.densityPicker.frame.midY),to:canvas.superview)
        let densityHit = try XCTUnwrap(canvas.hitTest(densityPoint))
        XCTAssertTrue(densityHit === canvas.densityPicker || densityHit.isDescendant(of:canvas.densityPicker))

        // Save manual 9-grid placement, switch to 18-grid via popup menu, verify 5-column mixed rows, then restore 9-grid.
        let ninePlacement: [String:ShelfGrid.Position] = [
            "category:Music":.init(page:0,column:0,row:0),
            "category:Business":.init(page:0,column:2,row:0),
            "category:Developer Tools":.init(page:0,column:4,row:0),
            "category:Education":.init(page:0,column:6,row:0),
            "category:Entertainment":.init(page:0,column:8,row:0),
            "category:Finance":.init(page:0,column:0,row:2)
        ]
        XCTAssertTrue(portal.reorderCategories(ninePlacement,columns:10,rows:6))

        let menu = try XCTUnwrap(canvas.densityPicker.popupMenu)
        XCTAssertEqual(menu.items.map(\.title),["Four-grid","Nine-grid","Adaptive Eighteen-grid"])
        XCTAssertEqual(menu.items.map(\.checked),[false,true,false])
        let eighteenItem = try XCTUnwrap(menu.items.last)
        XCTAssertTrue(eighteenItem.enabled)
        eighteenItem.perform()

        // 9 -> Adaptive 18 starts the pure-CA per-card morph overlay and hides resting scroll until settlement.
        XCTAssertTrue(canvas.categoryDensityMotionActive)
        XCTAssertEqual(canvas.scroll.layer?.opacity ?? 1,0,accuracy:0.001)
        let bodyCenterPoint = canvas.convert(NSPoint(x:canvas.scroll.frame.midX,y:canvas.scroll.frame.midY),to:canvas.superview)
        XCTAssertTrue(canvas.hitTest(bodyCenterPoint) === canvas)
        let densityDuringMorph = try XCTUnwrap(canvas.hitTest(densityPoint))
        XCTAssertTrue(densityDuringMorph === canvas.densityPicker || densityDuringMorph.isDescendant(of:canvas.densityPicker))
        let densityWindowPoint = canvas.densityPicker.convert(NSPoint(x:canvas.densityPicker.bounds.midX,y:canvas.densityPicker.bounds.midY),to:nil)
        XCTAssertFalse(canvas.handlePointerDownDuringCategoryDensityMotion(at:densityWindowPoint))
        XCTAssertTrue(canvas.categoryDensityMotionActive)

        XCTAssertEqual(canvas.categoryGridMetrics.squareColumns,5)
        // Strictly <= 9 apps -> 9-grid, > 9 apps -> 18-grid (Music=12, Developer Tools=11).
        XCTAssertEqual(canvas.items.map(\.size),[.eighteen,.nine,.eighteen,.nine,.nine,.nine])
        let updatedMenu = try XCTUnwrap(canvas.densityPicker.popupMenu)
        XCTAssertEqual(updatedMenu.items.map(\.checked),[false,false,true])

        // Rapid mid-flight interruption (Adaptive 18 -> Four-grid -> Nine-grid) preserves morph across beforePointerHit and settles cleanly.
        try XCTUnwrap(updatedMenu.items[0]).perform()
        XCTAssertTrue(canvas.categoryDensityMotionActive)
        canvas.beforePointerHit?()
        XCTAssertTrue(canvas.categoryDensityMotionActive)
        let interruptedSnapshot = try XCTUnwrap(canvas.captureCategoryDensitySnapshot())
        XCTAssertTrue(interruptedSnapshot.fromInterruptedMorph)
        XCTAssertFalse(interruptedSnapshot.cards.isEmpty)
        XCTAssertTrue(interruptedSnapshot.cards.contains { $0.id == "category:Business" && $0.previewCrossfading })
        try XCTUnwrap(canvas.densityPicker.popupMenu?.items[1]).perform()
        XCTAssertTrue(canvas.categoryDensityMotionActive)

        // Clicking the grid body during an active morph cancels and consumes the click instead of hitting a settled tile.
        let settledFirstTilePoint = canvas.convert(NSPoint(x:firstFrame.midX,y:firstFrame.midY),from:canvas.content)
        let bodyWindowPoint = canvas.convert(settledFirstTilePoint,to:nil)
        XCTAssertTrue(canvas.handlePointerDownDuringCategoryDensityMotion(at:bodyWindowPoint))
        XCTAssertFalse(canvas.categoryDensityMotionActive)
        XCTAssertFalse(canvas.folderPresented)
        XCTAssertEqual(canvas.scroll.layer?.opacity ?? 0,1,accuracy:0.001)
        XCTAssertEqual(canvas.rootPositions,ninePlacement,"Returning to Nine-grid without dragging preserves manual 9-grid positions")

        // Four -> Adaptive 18 interrupted by Nine keeps morph active rather than short-circuiting matching <=9 geometry.
        try XCTUnwrap(canvas.densityPicker.popupMenu?.items[0]).perform()
        try XCTUnwrap(canvas.densityPicker.popupMenu?.items[2]).perform()
        XCTAssertTrue(canvas.categoryDensityMotionActive)
        let fourToEighteenSnap = try XCTUnwrap(canvas.captureCategoryDensitySnapshot())
        XCTAssertTrue(fourToEighteenSnap.cards.contains { $0.id == "category:Business" && $0.size == .nine && $0.previewCrossfading })
        try XCTUnwrap(canvas.densityPicker.popupMenu?.items[1]).perform()
        XCTAssertTrue(canvas.categoryDensityMotionActive)
        try await Task.sleep(for:.milliseconds(420))
        XCTAssertFalse(canvas.categoryDensityMotionActive)
        XCTAssertEqual(canvas.scroll.layer?.opacity ?? 0,1,accuracy:0.001)

        try XCTUnwrap(canvas.densityPicker.popupMenu?.items[2]).perform()
        try await Task.sleep(for:.milliseconds(420))
        XCTAssertFalse(canvas.categoryDensityMotionActive)

        // Reordering commits the new order and packs with first-fit backfill when a >9 card wraps at row end.
        // Order: Business(4->2), Education(2->2), Music(12->4), Developer Tools(11->4, wraps), Entertainment(6->2, backfills col 8), Finance(1->2).
        let reorderedPositions: [String:ShelfGrid.Position] = [
            "category:Business":.init(page:0,column:0,row:0),
            "category:Education":.init(page:0,column:2,row:0),
            "category:Music":.init(page:0,column:4,row:0),
            "category:Developer Tools":.init(page:0,column:0,row:2),
            "category:Entertainment":.init(page:0,column:8,row:0),
            "category:Finance":.init(page:0,column:4,row:2)
        ]
        XCTAssertTrue(portal.reorderCategories(reorderedPositions,columns:10,rows:6))
        XCTAssertEqual(canvas.items.map(\.id),["category:Business","category:Education","category:Music","category:Entertainment","category:Developer Tools","category:Finance"])
        XCTAssertEqual(canvas.items.map(\.size),[.nine,.nine,.eighteen,.nine,.eighteen,.nine])
        let entertainmentIndex = try XCTUnwrap(canvas.items.firstIndex { $0.id == "category:Entertainment" })
        let developerIndex = try XCTUnwrap(canvas.items.firstIndex { $0.id == "category:Developer Tools" })
        XCTAssertEqual(canvas.pageLayout.geometry.grid.placements[entertainmentIndex].position,ShelfGrid.Position(page:0,column:8,row:0))
        XCTAssertEqual(canvas.pageLayout.geometry.grid.placements[developerIndex].position,ShelfGrid.Position(page:0,column:0,row:2))

        // Even column width (e.g. 900x720 -> 4 square columns) uses the same <=9 / >9 adaptive rule.
        canvas.frame = NSRect(x:0,y:0,width:900,height:720)
        canvas.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.categoryGridMetrics.squareColumns,4)
        XCTAssertEqual(canvas.items.map(\.size),[.nine,.nine,.eighteen,.nine,.eighteen,.nine])

        // Narrow width (<2 wide columns) falls back to 9-grid and disables Adaptive Eighteen-grid without losing the saved preference.
        canvas.frame = NSRect(x:0,y:0,width:320,height:720)
        canvas.layoutSubtreeIfNeeded()
        XCTAssertFalse(canvas.categoryEighteenAvailable)
        XCTAssertEqual(canvas.categoryGridMetrics.squareColumns,1)
        XCTAssertTrue(canvas.items.allSatisfy { $0.size == .nine })
        let narrowMenu = try XCTUnwrap(canvas.densityPicker.popupMenu)
        XCTAssertFalse(narrowMenu.items[2].enabled)
        XCTAssertEqual(narrowMenu.items.map(\.checked),[false,true,false])

        // Widening back restores Adaptive Eighteen-grid automatically.
        canvas.frame = NSRect(x:0,y:0,width:1000,height:720)
        canvas.layoutSubtreeIfNeeded()
        XCTAssertTrue(canvas.categoryEighteenAvailable)
        XCTAssertEqual(canvas.items.map(\.size),[.nine,.nine,.eighteen,.nine,.eighteen,.nine])

        // Placing four <=9 cards on Row 0 (4/5) keeps Row 0 unexpanded, while Row 1 (Music=12, Developer Tools=11) promotes Music to 3-col 27-grid (5/5).
        let rowFillPositions: [String:ShelfGrid.Position] = [
            "category:Business":.init(page:0,column:0,row:0),
            "category:Education":.init(page:0,column:2,row:0),
            "category:Entertainment":.init(page:0,column:4,row:0),
            "category:Finance":.init(page:0,column:6,row:0),
            "category:Music":.init(page:0,column:0,row:2),
            "category:Developer Tools":.init(page:0,column:4,row:2)
        ]
        XCTAssertTrue(portal.reorderCategories(rowFillPositions,columns:10,rows:6))
        XCTAssertEqual(canvas.items.map(\.id),["category:Business","category:Education","category:Entertainment","category:Finance","category:Music","category:Developer Tools"])
        XCTAssertEqual(canvas.items.map(\.size),[.nine,.nine,.nine,.nine,.twentySeven,.eighteen])
        XCTAssertEqual(canvas.pageLayout.geometry.grid.placements[4].position,ShelfGrid.Position(page:0,column:0,row:2))
        XCTAssertEqual(canvas.pageLayout.geometry.grid.placements[5].position,ShelfGrid.Position(page:0,column:6,row:2))
        let promotedTile = try XCTUnwrap(canvas.content.tile(at:4))
        XCTAssertEqual(promotedTile.previewFrame(0).width,try XCTUnwrap(canvas.content.tile(at:5)).previewFrame(0).width,accuracy:0.5)
        XCTAssertLessThanOrEqual(promotedTile.previewFrame(8).maxX,promotedTile.artworkFrame.maxX+0.01)

        try XCTUnwrap(canvas.densityPicker.popupMenu?.items[1]).perform()
        try await Task.sleep(for:.milliseconds(420))
        XCTAssertFalse(canvas.categoryDensityMotionActive)
        XCTAssertTrue(canvas.items.allSatisfy { $0.size == .nine })
        XCTAssertEqual(portal.browsePreferences.categorySize,.nine)

        try await portal.stop()
        let saved = ShelfBrowsePreferences.load(from:directory.appendingPathComponent("shelf-browse.json"))
        XCTAssertEqual(saved.categorySize,.nine)
        XCTAssertEqual(saved.categoryOrder,["category:Business","category:Education","category:Entertainment","category:Finance","category:Music","category:Developer Tools"])
    }

}
