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
                XCTAssertEqual(tile.visual.icons.count,count,"No synthetic entrance glyph for a category")
                let direct = count <= capacity ? count : capacity-1
                for index in 0..<direct {
                    let frame = tile.previewFrame(index)
                    XCTAssertEqual(tile.target(at:NSPoint(x:frame.midX,y:frame.midY)),ids[index])
                    XCTAssertEqual(tile.visual.icons[index].frame.midX,frame.midX,accuracy:0.001)
                    XCTAssertEqual(tile.visual.icons[index].frame.width,frame.width/ShelfIconGeometry.bodyFraction,accuracy:0.001)
                }
                let last = tile.previewFrame(capacity-1)
                XCTAssertEqual(tile.target(at:NSPoint(x:last.midX,y:last.midY)),count == capacity ? ids.last : "category:Test")
                if count > capacity {
                    let mini = tile.entrancePreviewFrame(0)
                    XCTAssertEqual(tile.visual.icons[capacity-1].frame.width,mini.width/ShelfIconGeometry.bodyFraction,accuracy:0.001)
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
        XCTAssertEqual(canvas.pageLayout.indices(on:0).count,15)
        XCTAssertEqual(canvas.pages,2)
        let frames = try (0..<15).map { try XCTUnwrap(canvas.pageLayout.layoutAttributesForItem(at:IndexPath(item:$0,section:0))?.frame) }
        XCTAssertEqual(Set(frames.map(\.minX)).count,5)
        XCTAssertEqual(Set(frames.map(\.minY)).count,3)
        let first = ShelfTile(frame:frames[0]); first.content = values[0]
        let last = ShelfTile(frame:frames[4]); last.content = values[4]
        XCTAssertEqual(canvas.searchSurface?.frame.minX,first.frame.minX+first.artworkFrame.minX)
        XCTAssertEqual(canvas.modePicker.frame.maxX,last.frame.minX+last.artworkFrame.maxX,accuracy:0.01)
        for frame in frames {
            let tile = ShelfTile(frame:frame); tile.content = values[0]
            XCTAssertEqual(tile.artworkFrame.width,tile.artworkFrame.height)
            XCTAssertGreaterThanOrEqual(tile.bounds.height-tile.labelY,18)
            XCTAssertTrue(tile.bounds.contains(tile.artworkFrame))
        }
        canvas.frame.size = NSSize(width:700,height:580); canvas.layout()
        XCTAssertEqual(canvas.pageLayout.indices(on:0).count,6)
        XCTAssertEqual(canvas.pages,3)
        canvas.frame.size = NSSize(width:1340,height:720); canvas.layout()
        XCTAssertEqual(canvas.pageLayout.columns/2,7,"Wider panels fit more cards without stretching the gaps")
        XCTAssertEqual(canvas.pages,1)
        canvas.frame.size = NSSize(width:1000,height:720)
        canvas.configureBrowse(mode:.custom,size:.nine,alphabet:false)
        canvas.project((0..<80).map { ShelfTileContent(id:"app:\($0)",name:"App",detail:"",folder:false,available:true) },scope:nil,title:"",searching:false,selection:nil)
        XCTAssertEqual(canvas.pageLayout.columns,canvas.rootGridColumns)
        XCTAssertEqual(canvas.pageLayout.rows,canvas.rootGridRows)
    }
    @MainActor func testAllBrowseModesKeepTheSameHeaderGeometryAndSearchExpansion() throws {
        _ = NSApplication.shared
        for size in [NSSize(width:700,height:580),NSSize(width:1000,height:720),NSSize(width:1340,height:720)] {
            let canvas = ShelfCanvas(frame:NSRect(origin:.zero,size:size))
            var resting: [NSRect]?, expanded: [NSRect]?
            for mode in [ShelfBrowseMode.custom,.categories,.list,.custom] {
                canvas.configureBrowse(mode:mode,size:.nine,alphabet:false)
                let values = [ShelfTileContent(id:"app",name:"App",detail:"",folder:false,available:true)]
                canvas.project(values,scope:nil,title:"",searching:false,selection:nil)
                let search = try XCTUnwrap(canvas.searchSurface)
                let frames = [search.frame,canvas.settingsButton.frame,canvas.modePicker.frame]
                if let resting { XCTAssertEqual(frames,resting,"Mode changes must never shift or resize the header") }
                else { resting = frames }
                XCTAssertLessThan(canvas.settingsButton.frame.maxX,canvas.letterButton.frame.minX)
                XCTAssertLessThan(canvas.letterButton.frame.maxX,canvas.modePicker.frame.minX)
                canvas.project(values,scope:nil,title:"",searching:true,selection:nil)
                let searchFrames = [search.frame,canvas.settingsButton.frame]
                if let expanded { XCTAssertEqual(searchFrames,expanded,"Search expands from the same origin in every mode") }
                else { expanded = searchFrames }
                canvas.project(values,scope:nil,title:"",searching:false,selection:nil)
                XCTAssertEqual([search.frame,canvas.settingsButton.frame,canvas.modePicker.frame],frames)
            }
        }
    }
    @MainActor func testHeaderAlignmentSearchRestorationAndSparseFolderPreview() throws {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        let values = [ShelfTileContent(id:"app",name:"App",detail:"",folder:false,available:true)]
        canvas.configureBrowse(mode:.custom,size:.nine,alphabet:false)
        canvas.project(values,scope:nil,title:"",searching:false,selection:nil)
        let search = try XCTUnwrap(canvas.searchSurface)
        let resting = search.frame
        XCTAssertEqual(canvas.modePicker.buttons.first?.title,"Home")
        XCTAssertEqual(search.frame.midY,canvas.modePicker.frame.midY,accuracy:0.01)
        XCTAssertEqual(search.frame.height,canvas.modePicker.frame.height)
        XCTAssertLessThan(search.frame.maxX,canvas.modePicker.frame.minX)
        XCTAssertGreaterThanOrEqual(canvas.scroll.frame.minY-search.frame.maxY,16)
        XCTAssertLessThanOrEqual(canvas.scroll.frame.minY-search.frame.maxY,24,"A single header row must not retain the old second-row gap")
        canvas.project(values,scope:nil,title:"",searching:true,selection:nil)
        XCTAssertTrue(canvas.modePicker.isHidden)
        XCTAssertTrue(canvas.densityPicker.isHidden)
        XCTAssertGreaterThan(search.frame.width,resting.width)
        canvas.project(values,scope:nil,title:"",searching:false,selection:nil)
        XCTAssertFalse(canvas.modePicker.isHidden); XCTAssertEqual(search.frame,resting)
        let tile = ShelfTile(frame:NSRect(x:0,y:0,width:120,height:120))
        for size in [ShelfFolderSize.small,.four,.nine] {
            tile.content = ShelfTileContent(id:"folder",name:"F",detail:"",folder:true,available:true,size:size)
            let firstSlot = tile.previewFrame(0)
            tile.content?.previewIDs = ["app"]
            tile.content?.artwork = [ShelfTileContent.placeholder]
            let frame = tile.previewFrame(0)
            XCTAssertEqual(frame,firstSlot,"A single app stays in the first grid slot")
            XCTAssertLessThan(frame.midX,tile.artworkFrame.midX)
            XCTAssertLessThan(frame.midY,tile.artworkFrame.midY)
            XCTAssertLessThan(frame.width,tile.artworkFrame.width*0.5)
        }
    }
    func testCategoryOrderMigratesOldPreferencesAndKeepsNewCategories() throws {
        let prefs = try JSONDecoder().decode(ShelfBrowsePreferences.self,from:Data("{\"mode\":\"categories\",\"categorySize\":3}".utf8))
        XCTAssertEqual(prefs.mode,.categories); XCTAssertEqual(prefs.categorySize,.nine); XCTAssertTrue(prefs.categoryOrder.isEmpty)
        let tree = ShelfLibrary.categories([app("m","Music","public.app-category.music"),app("u","Utility","public.app-category.utilities"),app("b","Business","public.app-category.business")],size:.nine,order:["category:Utilities","category:Missing","category:Utilities","category:Music"])
        XCTAssertEqual(tree.root,["category:Utilities","category:Music","category:Business"])
    }
    @MainActor func testVerticalProjectionVirtualizesAndKeepsOffsetAcrossLayout() {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        canvas.configureBrowse(mode:.list,size:.nine,alphabet:false)
        let items = (0..<200).map { ShelfTileContent(id:"app:\($0)",name:"App \($0)",detail:"",folder:false,available:true,presentation:.list) }
        canvas.project(items,scope:nil,title:"",searching:false,selection:nil)
        XCTAssertTrue(canvas.pageLayout.verticalList); XCTAssertEqual(canvas.pages,1)
        XCTAssertGreaterThan(canvas.collection.frame.height,canvas.scroll.frame.height)
        canvas.restoreListScroll(1800)
        canvas.collection.layoutSubtreeIfNeeded()
        XCTAssertEqual(canvas.listScrollY,1800,accuracy:1)
        let visible = canvas.pageLayout.layoutAttributesForElements(in:canvas.scroll.documentVisibleRect)
        XCTAssertLessThan(visible.count,36,"Only nearby list rows should be materialized")
        XCTAssertGreaterThan(visible.first?.indexPath?.item ?? 0,0)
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
        let portal = ShelfPortal(directory:directory,usesGenie:false,catalogueProvider:ApplicationIndex(directory:directory,roots:[root]))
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
        let nonce = canvas.beginDrag?("category:Music")
        XCTAssertNotNil(nonce)
        let beforeMembers = Dictionary(uniqueKeysWithValues:canvas.items.map { ($0.id,$0.previewIDs) })
        let positions: [String:ShelfGrid.Position] = ["category:Utilities":.init(page:0,column:0,row:0),"category:Music":.init(page:0,column:2,row:0)]
        XCTAssertTrue(canvas.commitSpatialDrop?("category:Music",positions,canvas.pageLayout.columns,canvas.pageLayout.rows) == true)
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
        XCTAssertTrue(portal.reorderCategories(crossPage,columns:canvas.pageLayout.columns,rows:canvas.pageLayout.rows))
        XCTAssertEqual(canvas.pageLayout.page(for:1),1,"Cross-page placement must not be packed back into page zero")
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
        canvas.search.stringValue = "Alpha"; canvas.queryChanged?("Alpha")
        try await Task.sleep(nanoseconds:100_000_000)
        XCTAssertFalse(canvas.verticalList); XCTAssertTrue(canvas.items.allSatisfy { $0.name.hasPrefix("Alpha") })
        canvas.search.stringValue = ""; canvas.queryChanged?("")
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
        XCTAssertNil(preferences.categoryPlacement?.positions(for:["category:Music"],columns:4,rows:4))
    }
}
