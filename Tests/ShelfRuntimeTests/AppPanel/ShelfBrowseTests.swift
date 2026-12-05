import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfBrowseTests: XCTestCase {
    private func app(_ id:String,_ name:String,_ category:String? = nil) -> ShelfApplication {
        ShelfApplication(id:id,name:name,url:URL(fileURLWithPath:"/Applications/"+name+".app"),alternatives:[],revision:"1",keys:[ShelfSearch.normalize(name)],category:category)
    }
    func testCategoryProjectionIsStableCompleteAndMergesGameSubcategories() {
        let apps = [app("z","Zulu","public.app-category.music"),app("a","Alpha","public.app-category.music"),app("g","Game","public.app-category.action-games"),app("u","Unknown"),app("v","Vendor","invalid")]
        let tree = ShelfLibrary.categories(apps,size:.nine)
        XCTAssertEqual(tree.root,["category:Games","category:Music","category:Other"])
        XCTAssertEqual(tree.folders["category:Music"]?.apps,["a","z"])
        XCTAssertEqual(Set(tree.folders.values.flatMap(\.apps)),Set(apps.map(\.id)))
        XCTAssertTrue(tree.folders.values.allSatisfy { $0.size == .nine })
        XCTAssertTrue(ShelfLibrary.categories(apps,size:.four).folders.values.allSatisfy { $0.size == .four })
        XCTAssertNotEqual(apps.first?.hasSamePresentation(as:app("z","Zulu","public.app-category.video")),true)
    }
    func testAlphabetFoldsAccentsChineseNumbersAndSymbols() {
        XCTAssertEqual(ShelfLibrary.letter("Éclair"),"E")
        XCTAssertEqual(ShelfLibrary.letter(" 微信"),"W")
        XCTAssertEqual(ShelfLibrary.letter("中文"),"Z")
        XCTAssertEqual(ShelfLibrary.letter("33字幕"),"#")
        XCTAssertEqual(ShelfLibrary.letter("✦ Tool"),"#")
        let groups = ShelfLibrary.sections([app("z","Zoo"),app("e","Éclair"),app("n","123"),app("a","Alpha")])
        XCTAssertEqual(groups.map(\.letter),["A","E","Z","#"])
    }
    @MainActor func testCategorySlotsOnlyReserveAnEntranceWhenOverflowing() {
        _ = NSApplication.shared
        for size in [ShelfFolderSize.four,.nine] {
            let capacity = size.rawValue*size.rawValue
            for count in [0,1,capacity-1,capacity,capacity+1,capacity+3] {
                let tile = ShelfTile(frame:NSRect(x:0,y:0,width:238,height:182))
                let ids = (0..<count).map { "app:\($0)" }
                tile.content = ShelfTileContent(id:"category:Test",name:"Test",detail:"",folder:true,available:true,artwork:Array(repeating:ShelfTileContent.placeholder,count:count),size:size,previewIDs:ids,category:true)
                tile.rebuildVisual()
                XCTAssertEqual(tile.visual.previews.count,count,"No synthetic entrance glyph for a category")
                let direct = count <= capacity ? count : capacity-1
                for index in 0..<direct {
                    let frame = tile.previewFrame(index)
                    XCTAssertEqual(tile.target(at:NSPoint(x:frame.midX,y:frame.midY)),ids[index])
                    XCTAssertEqual(tile.visual.previews[index].frame.midX,frame.midX,accuracy:0.001)
                    XCTAssertEqual(tile.visual.previews[index].frame.width,frame.width/ShelfIconGeometry.bodyFraction,accuracy:0.001)
                }
                let last = tile.previewFrame(capacity-1)
                XCTAssertEqual(tile.target(at:NSPoint(x:last.midX,y:last.midY)),count == capacity ? ids.last : "category:Test")
                if count > capacity {
                    let mini = tile.entrancePreviewFrame(0)
                    XCTAssertEqual(tile.visual.previews[capacity-1].frame.width,mini.width/ShelfIconGeometry.bodyFraction,accuracy:0.001)
                }
                XCTAssertEqual(tile.target(at:NSPoint(x:tile.bounds.midX,y:tile.labelY+5)),"category:Test")
            }
        }
    }
    @MainActor func testCategoryDensityFitsFifteenSquareCardsAndAdaptsWithoutChangingCustomGrid() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let values = (0..<18).map { ShelfTileContent(id:"category:\($0)",name:"Category",detail:"",folder:true,available:true,size:.nine,category:true) }
        canvas.configureBrowse(mode:.categories,size:.nine,alphabet:false)
        canvas.project(values,scope:nil,title:"",searching:false,selection:nil)
        XCTAssertEqual(canvas.pageLayout.geometry.indices(on:0).count,15)
        XCTAssertEqual(canvas.pages,2)
        let frames = try (0..<15).map { try XCTUnwrap(canvas.pageLayout.frame(at:$0)) }
        XCTAssertEqual(Set(frames.map(\.minX)).count,5)
        XCTAssertEqual(Set(frames.map(\.minY)).count,3)
        let first = ShelfTile(frame:frames[0]); first.content = values[0]
        let last = ShelfTile(frame:frames[4]); last.content = values[4]
        XCTAssertEqual(canvas.search.frame.minX,first.frame.minX+first.artworkFrame.minX)
        XCTAssertEqual(canvas.modePicker.frame.maxX,last.frame.minX+last.artworkFrame.maxX,accuracy:0.01)
        for frame in frames {
            let tile = ShelfTile(frame:frame); tile.content = values[0]
            XCTAssertEqual(tile.artworkFrame.width,tile.artworkFrame.height)
            XCTAssertGreaterThanOrEqual(tile.bounds.height-tile.labelY,18)
            XCTAssertTrue(tile.bounds.contains(tile.artworkFrame))
        }
        canvas.frame.size = NSSize(width:700,height:580); canvas.layout()
        XCTAssertEqual(canvas.pageLayout.geometry.indices(on:0).count,6)
        XCTAssertEqual(canvas.pages,3)
        canvas.frame.size = NSSize(width:1340,height:720); canvas.layout()
        XCTAssertEqual(canvas.pageLayout.geometry.columns/2,7,"Wider panels fit more cards without stretching the gaps")
        XCTAssertEqual(canvas.pages,1)
        canvas.frame.size = NSSize(width:1000,height:720)
        canvas.configureBrowse(mode:.custom,size:.nine,alphabet:false)
        canvas.project((0..<80).map { ShelfTileContent(id:"app:\($0)",name:"App",detail:"",folder:false,available:true) },scope:nil,title:"",searching:false,selection:nil)
        XCTAssertEqual(canvas.pageLayout.geometry.columns,canvas.rootGridColumns)
        XCTAssertEqual(canvas.pageLayout.geometry.rows,canvas.rootGridRows)
    }
    @MainActor func testAllBrowseModesKeepTheSameHeaderGeometryAndSearchExpansion() throws {
        _ = NSApplication.shared
        for size in [NSSize(width:700,height:580),NSSize(width:1000,height:720),NSSize(width:1340,height:720)] {
            let canvas = ShelfCanvas(frame:NSRect(origin:.zero,size:size))
            var resting: [NSRect]?, expanded: [NSRect]?
            var opened = 0; canvas.openSettings = { opened += 1 }
            for mode in [ShelfBrowseMode.custom,.categories,.list,.custom] {
                canvas.configureBrowse(mode:mode,size:.nine,alphabet:false)
                let values = [ShelfTileContent(id:"app",name:"App",detail:"",folder:false,available:true)]
                canvas.project(values,scope:nil,title:"",searching:false,selection:nil)
                let search = try XCTUnwrap(canvas.search)
                let frames = [search.frame,canvas.settingsButton.frame,canvas.modePicker.frame]
                XCTAssertEqual(search.frame.midY,canvas.modePicker.frame.midY,accuracy:0.01)
                XCTAssertEqual(search.frame.height,canvas.modePicker.frame.height)
                XCTAssertLessThan(search.frame.maxX,canvas.settingsButton.frame.minX)
                XCTAssertTrue(canvas.bounds.contains(canvas.settingsButton.frame))
                XCTAssertEqual(canvas.settingsButton.frame.midY,search.frame.midY)
                canvas.settingsButton.activate()
                XCTAssertEqual(opened,1); opened = 0
                if let resting { XCTAssertEqual(frames,resting,"Mode changes must never shift or resize the header") }
                else { resting = frames }
                XCTAssertLessThan(canvas.settingsButton.frame.maxX,canvas.letterButton.frame.minX)
                XCTAssertLessThan(canvas.letterButton.frame.maxX,canvas.modePicker.frame.minX)
                canvas.project(values,scope:nil,title:"",searching:true,selection:nil)
                let searchFrames = [search.frame,canvas.settingsButton.frame]
                XCTAssertTrue(canvas.modePicker.isHidden); XCTAssertTrue(canvas.densityPicker.isHidden)
                XCTAssertGreaterThan(search.frame.width,frames[0].width)
                if let expanded { XCTAssertEqual(searchFrames,expanded,"Search expands from the same origin in every mode") }
                else { expanded = searchFrames }
                canvas.project(values,scope:nil,title:"",searching:false,selection:nil)
                XCTAssertEqual([search.frame,canvas.settingsButton.frame,canvas.modePicker.frame],frames)
                XCTAssertFalse(canvas.modePicker.isHidden)
            }
        }
    }
    @MainActor func testHeaderActionUsesCurrentEditingAndAvailabilityPolicy() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:1000,height:720))
        var settings = 0, management = 0
        canvas.openSettings = { settings += 1 }; canvas.manageCategories = { management += 1 }
        canvas.configureCategoryEditing(false,available:false)
        canvas.categoryManagerButton.activate()
        XCTAssertEqual(management,0,"A queued AX action must honor current readiness")
        canvas.configureCategoryEditing(false,available:true)
        canvas.categoryManagerButton.activate(); XCTAssertEqual(management,1)
        canvas.setEditingApps(true)
        canvas.settingsButton.activate()
        XCTAssertFalse(canvas.editingApps); XCTAssertEqual(settings,0,"Done exits editing rather than opening settings")
        canvas.settingsButton.activate(); XCTAssertEqual(settings,1)
    }
    @MainActor func testEditingHeaderHitsAreNotBlankClicks() async throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:1000,height:720))
        let panel = ShelfPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = canvas; panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil }
        canvas.configureBrowse(mode:.categories,size:.nine,alphabet:false)
        canvas.project((0..<100).map { .init(id:"a:\($0)",name:"App \($0)",detail:"",folder:false,available:true) },scope:nil,title:"",searching:false,selection:nil)
        canvas.layoutSubtreeIfNeeded(); panel.displayIfNeeded(); CATransaction.flush()
        try await Task.sleep(for:.milliseconds(60))
        canvas.showError("Save failed",retryable:true)
        let controls: [NSView] = [canvas.settingsButton,canvas.densityPicker,canvas.categoryManagerButton,canvas.modePicker,canvas.pageIndicators]
        for view in controls {
            canvas.setEditingApps(true)
            let point = view.convert(CGPoint(x:view.bounds.midX,y:view.bounds.midY),to:nil)
            XCTAssertFalse(canvas.exitEditingOnBlankClick(at:point),"Do not swallow input owned by \(type(of:view))")
            XCTAssertTrue(canvas.editingApps)
        }
        canvas.setEditingApps(true)
        let retry = canvas.status.retryFrame
        XCTAssertFalse(canvas.exitEditingOnBlankClick(at:canvas.convert(CGPoint(x:retry.midX,y:retry.midY),to:nil)))
        XCTAssertTrue(canvas.editingApps)
    }
    @MainActor func testDisabledHeaderActionVisiblyDimsItsGlyph() async throws {
        _ = NSApplication.shared
        let panel = NSPanel(contentRect:CGRect(x:0,y:0,width:100,height:100),styleMask:.borderless,backing:.buffered,defer:false)
        panel.appearance = NSAppearance(named:.aqua)
        let action = ShelfHeaderAction(.symbol("folder.badge.gearshape"),identifier:"test-header-manager",label:"Manage apps",help:"Manage apps")
        action.frame = CGRect(x:32,y:32,width:36,height:36)
        panel.contentView?.addSubview(action); panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil }
        let foreground = try XCTUnwrap(action.subviews.dropFirst().first)
        func glyphContrast() throws -> CGFloat {
            foreground.layoutSubtreeIfNeeded()
            let layer = try XCTUnwrap(foreground.layer)
            let scale = 2
            let width = max(1, Int(foreground.bounds.width) * scale)
            let height = max(1, Int(foreground.bounds.height) * scale)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ))
            let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            layer.render(in: context)
            func luma(_ x: Int, _ y: Int) -> CGFloat {
                let c = bitmap.colorAt(x: x, y: y)
                return (c?.redComponent ?? 0) * 0.2126 + (c?.greenComponent ?? 0) * 0.7152 + (c?.blueComponent ?? 0) * 0.0722
            }
            // Reference pill brightness near the top/inner edge (outside the 16x16 centered symbol).
            let ref = luma(width / 2, max(0, height / 6))
            var contrast: CGFloat = 0
            let x0 = width / 4, x1 = (width * 3) / 4
            let y0 = height / 4, y1 = (height * 3) / 4
            for y in y0..<y1 {
                for x in x0..<x1 {
                    contrast += max(0, ref - luma(x, y))
                }
            }
            return contrast
        }
        for mode in [SurfaceRenderingMode.normal,.liquidGlass] {
            action.style(mode); action.enabled = true
            panel.contentView?.layoutSubtreeIfNeeded(); panel.displayIfNeeded(); CATransaction.flush()
            try await Task.sleep(for:.milliseconds(60))
            let enabled = try glyphContrast(); XCTAssertGreaterThan(enabled,5,"Enabled glyph contrast must be visible in \(mode)")
            action.enabled = false
            panel.displayIfNeeded(); CATransaction.flush()
            try await Task.sleep(for:.milliseconds(60))
            let disabled = try glyphContrast()
            XCTAssertGreaterThan(disabled,enabled*0.15,"Disabled glyph must remain visible in \(mode)")
            XCTAssertLessThan(disabled,enabled*0.65,"Disabled glyph must differ visibly in \(mode)")
        }
    }
    func testCategoryOrderKeepsNewCategories() {
        let tree = ShelfLibrary.categories([app("m","Music","public.app-category.music"),app("u","Utility","public.app-category.utilities"),app("b","Business","public.app-category.business")],size:.nine,order:["category:Utilities","category:Missing","category:Utilities","category:Music"])
        XCTAssertEqual(tree.root,["category:Utilities","category:Music","category:Business"])
    }
    @MainActor func testVerticalProjectionVirtualizesAndKeepsOffsetAcrossLayout() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        canvas.configureBrowse(mode:.list,size:.nine,alphabet:false)
        let items = (0..<200).map { ShelfTileContent(id:"app:\($0)",name:"App \($0)",detail:"",folder:false,available:true,presentation:.list) }
        canvas.project(items,scope:nil,title:"",searching:false,selection:nil)
        XCTAssertTrue(canvas.pageLayout.geometry.verticalList); XCTAssertEqual(canvas.pages,1)
        XCTAssertGreaterThan(canvas.content.frame.height,canvas.scroll.frame.height)
        canvas.restoreListScroll(1800)
        canvas.content.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.listScrollY,1800,accuracy:1)
        let visible = canvas.pageLayout.indices(in:canvas.scroll.documentVisibleRect)
        XCTAssertLessThan(visible.count,36,"Only nearby list rows should be materialized")
        XCTAssertGreaterThan(visible.first ?? 0,0)
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:680,height:56))
        tile.configure(items[0],canvas:canvas)
        XCTAssertEqual(tile.artworkFrame.width,40)
        canvas.setEditingApps(true); canvas.removalKind = { _ in .ordinary }; tile.updateRemovalControl()
        XCTAssertGreaterThan(tile.removeButton.frame.minX,tile.artworkFrame.maxX)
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

    @MainActor func testHeaderHoverTrackingAndSearchCursorFeedback() async throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:CGRect(x:0,y:0,width:1000,height:720))
        let panel = ShelfPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.contentView = canvas
        canvas.style(.init(renderingMode:.liquidGlass),appearance:.light)
        canvas.configureBrowse(mode:.custom,size:.nine,alphabet:false)
        canvas.project([],scope:nil,title:"",searching:false,selection:nil)
        panel.orderFrontRegardless()
        canvas.layoutSubtreeIfNeeded(); panel.displayIfNeeded(); CATransaction.flush()
        try await Task.sleep(for:.milliseconds(60))
        defer { panel.orderOut(nil); panel.contentView = nil }

        func pointerEvent(_ type: NSEvent.EventType, in view: NSView, local: CGPoint) -> NSEvent {
            let windowPoint = view.convert(local,to:nil)
            if type == .mouseEntered || type == .mouseExited {
                return NSEvent.enterExitEvent(with:type,location:windowPoint,modifierFlags:[],timestamp:0,windowNumber:panel.windowNumber,context:nil,eventNumber:0,trackingNumber:0,userData:nil)!
            }
            return NSEvent.mouseEvent(with:type,location:windowPoint,modifierFlags:[],timestamp:0,windowNumber:panel.windowNumber,context:nil,eventNumber:0,clickCount:0,pressure:0)!
        }

        // 1. Header action hover highlight enters, clears on disable or Genie motion, and tracks activeAlways.
        let settings = canvas.settingsButton
        settings.updateTrackingAreas()
        XCTAssertTrue(settings.trackingAreas.contains { $0.options.contains(.activeAlways) })
        let center = CGPoint(x:settings.bounds.midX,y:settings.bounds.midY)
        settings.mouseEntered(with:pointerEvent(.mouseEntered,in:settings,local:center))
        XCTAssertEqual(settings.hoverOverlayOpacity,1)
        settings.enabled = false
        XCTAssertEqual(settings.hoverOverlayOpacity,0)
        settings.enabled = true
        settings.mouseEntered(with:pointerEvent(.mouseEntered,in:settings,local:center))
        XCTAssertEqual(settings.hoverOverlayOpacity,1)
        settings.setMotionPlate(true)
        XCTAssertEqual(settings.hoverOverlayOpacity,0)
        settings.mouseEntered(with:pointerEvent(.mouseEntered,in:settings,local:center))
        XCTAssertEqual(settings.hoverOverlayOpacity,0)
        settings.setMotionPlate(false)
        XCTAssertEqual(settings.hoverOverlayOpacity,1)
        settings.mouseExited(with:pointerEvent(.mouseExited,in:settings,local:CGPoint(x:-5,y:-5)))
        XCTAssertEqual(settings.hoverOverlayOpacity,0)

        // 2. ModePicker hover highlights unselected tabs only and clears on selection or Genie.
        let picker = canvas.modePicker
        picker.updateTrackingAreas()
        XCTAssertTrue(picker.trackingAreas.contains { $0.options.contains(.activeAlways) })
        let catFrame = picker.frame(for:.categories)
        let customFrame = picker.frame(for:.custom)
        XCTAssertEqual(catFrame.minX-customFrame.maxX,ShelfHeaderGeometry.modeSegmentSpacing,accuracy:0.001)
        picker.mouseMoved(with:pointerEvent(.mouseMoved,in:picker,local:CGPoint(x:catFrame.midX,y:catFrame.midY)))
        XCTAssertEqual(picker.hoveredMode,.categories)
        XCTAssertEqual(picker.hoverLayerOpacity,1)
        picker.mouseMoved(with:pointerEvent(.mouseMoved,in:picker,local:CGPoint(x:customFrame.midX,y:customFrame.midY)))
        XCTAssertNil(picker.hoveredMode)
        XCTAssertEqual(picker.hoverLayerOpacity,0)
        picker.mouseMoved(with:pointerEvent(.mouseMoved,in:picker,local:CGPoint(x:catFrame.midX,y:catFrame.midY)))
        picker.select(.categories)
        XCTAssertNil(picker.hoveredMode)
        XCTAssertEqual(picker.hoverLayerOpacity,0)
        picker.setMotionPlate(true)
        picker.mouseMoved(with:pointerEvent(.mouseMoved,in:picker,local:CGPoint(x:customFrame.midX,y:customFrame.midY)))
        XCTAssertEqual(picker.hoverLayerOpacity,0)
        picker.setMotionPlate(false)
        XCTAssertEqual(picker.hoveredMode,.custom)
        XCTAssertEqual(picker.hoverLayerOpacity,1)
        picker.mouseMoved(with:pointerEvent(.mouseMoved,in:picker,local:CGPoint(x:customFrame.minX+8,y:customFrame.midY)))
        XCTAssertEqual(picker.hoverLayerOpacity,1)
        picker.mouseExited(with:pointerEvent(.mouseExited,in:picker,local:CGPoint(x:-5,y:-5)))
        XCTAssertNil(picker.hoveredMode)
        XCTAssertEqual(picker.hoverLayerOpacity,0)

        // 3. Search control shows I-beam across bar, arrow + concentric circle hover on clear button.
        let search = canvas.search
        search.updateTrackingAreas()
        XCTAssertTrue(search.trackingAreas.contains { $0.options.contains(.activeAlways) && !$0.options.contains(.cursorUpdate) })
        XCTAssertTrue(search.trackingAreas.contains { $0.options.contains(.cursorUpdate) && !$0.options.contains(.activeAlways) })
        let bodyPoint = CGPoint(x:search.bounds.midX,y:search.bounds.midY)
        XCTAssertTrue(search.desiredCursor(at:bodyPoint) === NSCursor.iBeam)
        XCTAssertTrue(search.desiredCursor(at:CGPoint(x:-4,y:search.bounds.midY)) === NSCursor.arrow)
        search.mouseMoved(with:pointerEvent(.mouseMoved,in:search,local:bodyPoint))
        XCTAssertEqual(search.searchHoverOpacity,1)
        XCTAssertEqual(search.clearHoverOpacity,0)
        search.text = "Safari"
        let clearRect = search.clearButtonFrame
        XCTAssertEqual(clearRect.width,24)
        XCTAssertEqual(clearRect.midX,search.bounds.width-search.bounds.height/2,accuracy:0.001)
        let clearCenter = CGPoint(x:clearRect.midX,y:clearRect.midY)
        XCTAssertTrue(search.desiredCursor(at:clearCenter) === NSCursor.arrow)
        search.mouseMoved(with:pointerEvent(.mouseMoved,in:search,local:clearCenter))
        XCTAssertEqual(search.searchHoverOpacity,1)
        XCTAssertEqual(search.clearHoverOpacity,1)
        // Moving back from TextField padding still repairs cursor even while inside remains true.
        NSCursor.arrow.set()
        search.mouseMoved(with:pointerEvent(.mouseMoved,in:search,local:CGPoint(x:10,y:search.bounds.midY)))
        XCTAssertTrue(NSCursor.current === NSCursor.iBeam)
        search.mouseMoved(with:pointerEvent(.mouseMoved,in:search,local:clearCenter))
        search.text = ""
        XCTAssertEqual(search.clearHoverOpacity,0)
        XCTAssertTrue(search.desiredCursor(at:clearCenter) === NSCursor.iBeam)
        XCTAssertTrue(NSCursor.current === NSCursor.iBeam)
        search.setMotionPlate(true)
        XCTAssertEqual(search.searchHoverOpacity,0)
        search.mouseMoved(with:pointerEvent(.mouseMoved,in:search,local:bodyPoint))
        XCTAssertEqual(search.searchHoverOpacity,0)
        search.setMotionPlate(false)
        XCTAssertEqual(search.searchHoverOpacity,1)
        XCTAssertTrue(NSCursor.current === NSCursor.iBeam)
        search.mouseExited(with:pointerEvent(.mouseExited,in:search,local:CGPoint(x:-4,y:10)))
        XCTAssertEqual(search.searchHoverOpacity,0)
    }
}
