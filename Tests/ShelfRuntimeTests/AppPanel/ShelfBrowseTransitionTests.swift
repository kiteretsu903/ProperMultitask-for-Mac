import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfBrowseTransitionTests: XCTestCase {
    @MainActor func testReturningToLaterHomePagesRestoresVisibleTileGeometry() async throws {
        for glass in [false,true] {
            let (panel,canvas) = scene(glass:glass)
            defer { canvas.cancelContentMotion(); panel.orderOut(nil); panel.contentView = nil }
            let home: [ShelfTileContent] = (0..<120).map {
                .init(id:"home\($0)",name:"Home \($0)",detail:"",folder:false,available:true)
            }
            func showHome(page: Int) {
                canvas.configureBrowse(mode:.custom,size:.nine,alphabet:false)
                canvas.project(home,scope:nil,title:"",searching:false,selection:home.first?.id)
                canvas.targetPage = page; canvas.settledPage = page; canvas.setOffset(Double(page)); canvas.updatePages()
                canvas.pageLayout.invalidateLayout(); canvas.collection.layoutSubtreeIfNeeded()
            }
            for page in [0,1,2] {
                showHome(page:page)
                XCTAssertGreaterThan(canvas.pages,page)
                for mode in [ShelfBrowseMode.categories,.list] {
                    canvas.performBrowseChange(to:mode,reduced:false) { project(canvas,mode:mode) }
                    try await Task.sleep(nanoseconds:300_000_000)
                    canvas.performBrowseChange(to:.custom,reduced:false) { showHome(page:page) }
                    try await Task.sleep(nanoseconds:300_000_000)
                    panel.displayIfNeeded()
                    XCTAssertEqual(canvas.scroll.contentView.bounds.minX,CGFloat(page)*canvas.pageLayout.width,accuracy:0.5)
                    let viewport = canvas.scroll.documentVisibleRect
                    for index in canvas.pageLayout.indices(on:page) {
                        let path = IndexPath(item:index,section:0)
                        let item = try XCTUnwrap(canvas.collection.item(at:path),"Missing cell at page \(page)")
                        let tile = try XCTUnwrap(item.view as? ShelfTile)
                        let frame = tile.convert(tile.bounds,to:canvas.collection)
                        let expected = try XCTUnwrap(canvas.pageLayout.layoutAttributesForItem(at:path)).frame
                        XCTAssertFalse(tile.isHiddenOrHasHiddenAncestor)
                        XCTAssertEqual(frame.minX,expected.minX,accuracy:0.5,"Wrong x on Home page \(page), returning from \(mode)")
                        XCTAssertEqual(frame.minY,expected.minY,accuracy:0.5)
                        XCTAssertTrue(frame.intersects(viewport),"Home page \(page) cell outside viewport: \(frame); viewport \(viewport)")
                    }
                }
            }
        }
    }
    @MainActor func testLayoutAndRepeatedStyleDoNotResetNativeInteractiveSelection() throws {
        guard #available(macOS 26,*) else { throw XCTSkip("Native Glass requires macOS 26") }
        _ = NSApplication.shared
        let picker = ShelfModePicker(frame:NSRect(x:0,y:0,width:300,height:36))
        picker.renderingMode = .liquidGlass
        picker.nativeTabs.selectedSegment = 1
        picker.layout()
        picker.viewDidChangeEffectiveAppearance()
        picker.renderingMode = .liquidGlass
        picker.select(.custom)
        XCTAssertEqual(picker.nativeTabs.selectedSegment,1,"Native tracking owns the pending selection until an explicit model change")
        picker.select(.list)
        XCTAssertEqual(picker.nativeTabs.selectedSegment,2,"External navigation must still synchronize the control")
    }
    @MainActor func testRapidNativeActionsCoalesceAndModeChangeCancelsPendingAction() async throws {
        guard #available(macOS 26,*) else { throw XCTSkip("Native Glass requires macOS 26") }
        _ = NSApplication.shared
        let picker = ShelfModePicker(frame:NSRect(x:0,y:0,width:300,height:36))
        picker.renderingMode = .liquidGlass
        var changes:[ShelfBrowseMode] = []
        picker.changed = { changes.append($0) }
        for index in [1,2] {
            picker.nativeTabs.selectedSegment = index
            picker.nativeTabs.sendAction(picker.nativeTabs.action,to:picker.nativeTabs.target)
        }
        XCTAssertTrue(changes.isEmpty)
        try await Task.sleep(nanoseconds:20_000_000)
        XCTAssertEqual(changes,[.list])
        picker.nativeTabs.selectedSegment = 1
        picker.nativeTabs.sendAction(picker.nativeTabs.action,to:picker.nativeTabs.target)
        picker.renderingMode = .normal
        try await Task.sleep(nanoseconds:20_000_000)
        XCTAssertEqual(changes,[.list],"A retired control must not navigate after the rendering mode changes")
    }
    @MainActor func testSettledModeReturnReusesTheSameNativeFolderHost() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native Glass requires macOS 26") }
        let (panel,canvas) = scene(glass:true)
        defer { canvas.cancelContentMotion(); panel.orderOut(nil); panel.contentView = nil }
        project(canvas,mode:.categories)
        let tile = try XCTUnwrap(canvas.collection.visibleItems().first?.view as? ShelfTile)
        let id = try XCTUnwrap(tile.content?.id)
        let material = try XCTUnwrap(tile.folderMaterial)
        let native = try XCTUnwrap(material.subviews.first)
        canvas.performBrowseChange(to:.list,reduced:false) { project(canvas,mode:.list) }
        try await Task.sleep(nanoseconds:300_000_000)
        XCTAssertGreaterThan(canvas.cachedBrowseTileCount,0)
        canvas.performBrowseChange(to:.categories,reduced:false) { project(canvas,mode:.categories) }
        let restored = try XCTUnwrap(canvas.collection.visibleItems().compactMap { $0.view as? ShelfTile }.first { $0.content?.id == id })
        XCTAssertTrue(restored === tile)
        XCTAssertTrue(restored.folderMaterial === material)
        XCTAssertTrue(material.subviews.contains { $0 === native })
        XCTAssertFalse(restored.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(restored.isAccessibilityElement())
        XCTAssertFalse(restored.isAccessibilityHidden())
        XCTAssertTrue(canvas.collection.visibleItems().first { $0.view === restored }?.collectionView === canvas.collection)
    }
    @MainActor func testBrowseReuseIsBoundedAndAppearanceChangesDiscardOldMaterials() throws {
        let (panel,canvas) = scene(glass:true)
        defer { canvas.cancelContentMotion(); panel.orderOut(nil); panel.contentView = nil }
        let first = ShelfTile(frame:.zero)
        first.content = .init(id:"old",name:"Old",detail:"",folder:false,available:true)
        canvas.cacheBrowseTile(first)
        for i in 0..<110 {
            let tile = ShelfTile(frame:.zero)
            tile.content = .init(id:"cached\(i)",name:"Cached",detail:"",folder:false,available:true)
            canvas.cacheBrowseTile(tile)
        }
        XCTAssertEqual(canvas.cachedBrowseTileCount,96)
        XCTAssertNil(first.superview)
        canvas.style(.init(renderingMode:.normal),appearance:.light)
        XCTAssertEqual(canvas.cachedBrowseTileCount,0)
    }
    @MainActor private func scene(glass: Bool) -> (NSPanel,ShelfCanvas) {
        _ = NSApplication.shared
        let canvas = ShelfCanvas(frame:NSRect(x:0,y:0,width:1000,height:720))
        canvas.style(.init(renderingMode:glass ? .liquidGlass : .normal),appearance:.dark)
        let panel = NSPanel(contentRect:canvas.frame,styleMask:.borderless,backing:.buffered,defer:false)
        panel.isOpaque = false; panel.backgroundColor = .clear
        panel.contentView = canvas; panel.orderFrontRegardless()
        project(canvas,mode:.custom)
        return (panel,canvas)
    }
    @MainActor private func project(_ canvas: ShelfCanvas, mode: ShelfBrowseMode) {
        canvas.configureBrowse(mode:mode,size:.nine,alphabet:false)
        let items: [ShelfTileContent]
        switch mode {
        case .custom:
            items = (0..<40).map { .init(id:"app\($0)",name:"App \($0)",detail:"",folder:false,available:true) }
        case .categories:
            items = (0..<4).map { .init(id:"folder\($0)",name:"Category \($0)",detail:"",folder:true,available:true,size:.nine,category:true) }
        case .list:
            items = (0..<80).map { .init(id:"row\($0)",name:"List \($0)",detail:"",folder:false,available:true,presentation:.list) }
        }
        canvas.project(items,scope:nil,title:"",searching:false,selection:items.first?.id)
        canvas.collection.layoutSubtreeIfNeeded()
    }
    @MainActor func testCrossfadeRetainsRealOldCellsAndKeepsMaterialAndHeaderStill() async throws {
        for glass in [false,true] {
            let (panel,canvas) = scene(glass:glass)
            defer { canvas.cancelContentMotion(); panel.orderOut(nil); panel.contentView = nil }
            let old = canvas.collection
            let oldTile = try XCTUnwrap(old.visibleItems().first?.view as? ShelfTile)
            let oldID = oldTile.content?.id
            let material = canvas.material.subviews, frame = panel.frame, header = canvas.modePicker.frame
            canvas.performBrowseChange(to:.categories,reduced:false) { project(canvas,mode:.categories) }
            XCTAssertEqual(canvas.browseTransition.retiring.count,1)
            XCTAssertNil(old.superview)
            XCTAssertTrue(oldTile.isDescendant(of:canvas.browseTransition.retiring[0]))
            XCTAssertNotNil(canvas.scroll.layer?.animation(forKey:ShelfBrowseTransition.animationKey))
            try await Task.sleep(nanoseconds:60_000_000)
            panel.displayIfNeeded()
            XCTAssertEqual(oldTile.content?.id,oldID,"Retired cells must not read the new projection")
            XCTAssertEqual(canvas.modePicker.frame,header); XCTAssertEqual(panel.frame,frame)
            XCTAssertEqual(canvas.material.subviews,material)
            XCTAssertTrue(CATransform3DIsIdentity(canvas.material.layer!.transform))
            XCTAssertNil(canvas.material.layer?.animation(forKey:ShelfBrowseTransition.animationKey))
            XCTAssertLessThan(canvas.scroll.layer?.presentation()?.opacity ?? 1,1)
            XCTAssertGreaterThan(canvas.scroll.layer?.presentation()?.transform.m41 ?? 0,0)
            try await Task.sleep(nanoseconds:260_000_000)
            XCTAssertTrue(canvas.browseTransition.retiring.isEmpty)
            XCTAssertNil(canvas.scroll.layer?.animation(forKey:ShelfBrowseTransition.animationKey))
            XCTAssertEqual(canvas.scroll.layer?.opacity,1)
            XCTAssertEqual(oldTile.content?.id,oldID)
        }
    }
    @MainActor func testRapidReversalStartsFromDisplayedPoseAndKeepsRetiredViewsBounded() async throws {
        let (panel,canvas) = scene(glass:true)
        defer { canvas.cancelContentMotion(); panel.orderOut(nil); panel.contentView = nil }
        canvas.performBrowseChange(to:.categories,reduced:false) { project(canvas,mode:.categories) }
        try await Task.sleep(nanoseconds:45_000_000)
        let original = try XCTUnwrap(canvas.browseTransition.retiring.first)
        let pose = try XCTUnwrap(original.layer?.presentation())
        let alpha = pose.opacity, x = pose.transform.m41
        canvas.performBrowseChange(to:.custom,reduced:false) { project(canvas,mode:.custom) }
        let animation = try XCTUnwrap(original.layer?.animation(forKey:ShelfBrowseTransition.animationKey) as? CAAnimationGroup)
        let fade = try XCTUnwrap(animation.animations?.first as? CABasicAnimation)
        let slide = try XCTUnwrap(animation.animations?.last as? CABasicAnimation)
        XCTAssertEqual((fade.fromValue as? NSNumber)?.floatValue ?? -1,alpha,accuracy:0.03)
        XCTAssertEqual((slide.fromValue as? NSNumber)?.doubleValue ?? -999,Double(x),accuracy:0.6)
        for i in 0..<16 {
            let mode: ShelfBrowseMode = i%2 == 0 ? .list : .categories
            canvas.performBrowseChange(to:mode,reduced:false) { project(canvas,mode:mode) }
            XCTAssertLessThanOrEqual(canvas.browseTransition.retiring.count,3)
        }
        try await Task.sleep(nanoseconds:300_000_000)
        XCTAssertTrue(canvas.browseTransition.retiring.isEmpty)
        XCTAssertTrue(CATransform3DIsIdentity(canvas.scroll.layer!.transform))
    }
    @MainActor func testReducedMotionOnlyFadesAndSearchCancelsRetiredContent() throws {
        let (panel,canvas) = scene(glass:true)
        defer { canvas.cancelContentMotion(); panel.orderOut(nil); panel.contentView = nil }
        canvas.performBrowseChange(to:.list,reduced:true) { project(canvas,mode:.list) }
        XCTAssertTrue(canvas.browseTransition.retiring.isEmpty)
        let animation = try XCTUnwrap(canvas.scroll.layer?.animation(forKey:ShelfBrowseTransition.animationKey) as? CAAnimationGroup)
        XCTAssertEqual(animation.duration,0.10)
        let slide = try XCTUnwrap(animation.animations?.last as? CABasicAnimation)
        XCTAssertEqual((slide.fromValue as? NSNumber)?.doubleValue,0)
        XCTAssertEqual((slide.toValue as? NSNumber)?.doubleValue,0)
        canvas.performBrowseChange(to:.custom,reduced:false) { project(canvas,mode:.custom) }
        XCTAssertFalse(canvas.browseTransition.retiring.isEmpty)
        canvas.project([],scope:nil,title:"",searching:true,selection:nil)
        XCTAssertTrue(canvas.browseTransition.retiring.isEmpty)
        XCTAssertNil(canvas.scroll.layer?.animation(forKey:ShelfBrowseTransition.animationKey))
        project(canvas,mode:.categories)
        canvas.performBrowseChange(to:.list,reduced:false) { project(canvas,mode:.list) }
        XCTAssertFalse(canvas.browseTransition.retiring.isEmpty)
        canvas.style(.init(renderingMode:.normal),appearance:.dark)
        XCTAssertTrue(canvas.browseTransition.retiring.isEmpty,"Normal must not retain outgoing native Glass")
        XCTAssertNil(canvas.scroll.layer?.animation(forKey:ShelfBrowseTransition.animationKey))
    }
    @MainActor func testNativeFolderSurvivesOutgoingTransitionAndNormalPickerMotionSurvivesLayout() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Native Glass requires macOS 26") }
        let (panel,canvas) = scene(glass:true)
        defer { canvas.cancelContentMotion(); panel.orderOut(nil); panel.contentView = nil }
        project(canvas,mode:.categories)
        let old = canvas.collection
        let tile = try XCTUnwrap(old.visibleItems().first?.view as? ShelfTile)
        let oldID = tile.content?.id
        func descendants(_ view: NSView) -> [NSView] { [view]+view.subviews.flatMap(descendants) }
        let glass = try XCTUnwrap(descendants(tile).first { $0 is FolderGlassSurface })
        let nativeHost = try XCTUnwrap(glass.subviews.first)
        canvas.performBrowseChange(to:.list,reduced:false) { project(canvas,mode:.list) }
        try await Task.sleep(nanoseconds:50_000_000)
        XCTAssertTrue(descendants(tile).contains { $0 === glass })
        XCTAssertTrue(descendants(canvas).contains { $0 === glass })
        XCTAssertTrue(glass.subviews.contains { $0 === nativeHost })
        XCTAssertEqual(tile.content?.id,oldID)
        let picker = ShelfModePicker(frame:NSRect(x:0,y:0,width:300,height:36))
        picker.select(.list)
        XCTAssertNotNil(picker.plate.animation(forKey:"shelf-position"))
        picker.layout()
        XCTAssertNotNil(picker.plate.animation(forKey:"shelf-position"),"Same-size layout must not cancel the selection glide")
    }
}
