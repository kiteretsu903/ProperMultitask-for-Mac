import TaskbarCore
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
                canvas.pageLayout.invalidate(); canvas.content.layoutSubtreeIfNeeded()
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
                    XCTAssertEqual(canvas.scroll.contentView.bounds.minX,CGFloat(page)*canvas.pageLayout.geometry.width,accuracy:0.5)
                    let viewport = canvas.scroll.documentVisibleRect
                    for index in canvas.pageLayout.geometry.indices(on:page) {
                        let path = IndexPath(item:index,section:0)
                        let item = try XCTUnwrap(canvas.content.tile(at:path.item),"Missing cell at page \(page)")
                        let tile = item
                        let frame = tile.convert(tile.bounds,to:canvas.content)
                        let expected = try XCTUnwrap(canvas.pageLayout.frame(at:path.item))
                        XCTAssertFalse(tile.isHiddenOrHasHiddenAncestor)
                        XCTAssertEqual(frame.minX,expected.minX,accuracy:0.5,"Wrong x on Home page \(page), returning from \(mode)")
                        XCTAssertEqual(frame.minY,expected.minY,accuracy:0.5)
                        XCTAssertTrue(frame.intersects(viewport),"Home page \(page) cell outside viewport: \(frame); viewport \(viewport)")
                    }
                }
            }
        }
    }
    @MainActor func testHiddenModeChoiceHandsItsSelectionLayerOverWithoutAnOldClip() {
        _ = NSApplication.shared
        let picker = ShelfModePicker(frame:CGRect(x:0,y:0,width:300,height:36))
        picker.select(.list)
        XCTAssertNil(picker.window)
        XCTAssertNotNil(picker.plate.animation(forKey:"shelf-position"))
        _ = picker.beginOpticalPlayback()
        XCTAssertNil(picker.plate.animation(forKey:"shelf-position"),"Genie must be the sole position owner even before first presentation")
        picker.endOpticalPlayback()
    }
    @MainActor func testLayoutAndRepeatedStylePreservePendingModeChoice() async throws {
        _ = NSApplication.shared
        let picker = ShelfModePicker(frame:NSRect(x:0,y:0,width:300,height:36))
        picker.renderingMode = .liquidGlass
        var chosen: ShelfBrowseMode?
        picker.changed = { chosen = $0 }
        picker.choose(.categories)
        picker.layout(); picker.viewDidChangeEffectiveAppearance()
        picker.renderingMode = .liquidGlass; picker.select(.custom)
        XCTAssertNil(chosen)
        try await Task.sleep(nanoseconds:20_000_000)
        XCTAssertEqual(chosen,.categories)
        picker.select(.list)
        XCTAssertEqual(picker.mode,.list)
    }
    @MainActor func testRapidModeActionsCoalesceAndMaterialChangeCancelsPendingAction() async throws {
        _ = NSApplication.shared
        let picker = ShelfModePicker(frame:NSRect(x:0,y:0,width:300,height:36))
        picker.renderingMode = .liquidGlass
        var changes:[ShelfBrowseMode] = []
        picker.changed = { changes.append($0) }
        picker.choose(.categories); picker.choose(.list)
        XCTAssertTrue(changes.isEmpty)
        try await Task.sleep(nanoseconds:20_000_000)
        XCTAssertEqual(changes,[.list])
        picker.choose(.categories); picker.renderingMode = .normal
        try await Task.sleep(nanoseconds:20_000_000)
        XCTAssertEqual(changes,[.list],"A retired material action must not navigate later")
    }
    @MainActor func testOutgoingPageSceneIsReleasedAndReturnOwnsCurrentAdapters() async throws {
        let (panel,canvas) = scene(glass:true)
        defer { canvas.cancelContentMotion(); panel.orderOut(nil); panel.contentView = nil }
        project(canvas,mode:.categories)
        let old = canvas.content, oldHosts = canvas.content.hostingViewIdentities
        canvas.performBrowseChange(to:.list,reduced:false) { project(canvas,mode:.list) }
        XCTAssertTrue(old.isDescendant(of:canvas.browseTransition.retiring[0]))
        XCTAssertEqual(old.hostingViewIdentities,oldHosts,"Outgoing live optics keep their public hosts")
        try await Task.sleep(for:.milliseconds(300))
        XCTAssertNil(old.superview)
        canvas.performBrowseChange(to:.categories,reduced:false) { project(canvas,mode:.categories) }
        XCTAssertFalse(canvas.content === old)
        XCTAssertLessThanOrEqual(canvas.content.hostingViewCount,9)
        XCTAssertTrue(canvas.content.preparedTiles.allSatisfy { $0.superview === canvas.content })
    }
    @MainActor func testHeaderInterruptsCancelledPreviewFinishWithoutLeavingAnAttachedTarget() async throws {
        let (panel,canvas) = scene(glass:true)
        defer { canvas.cancelContentMotion(); panel.orderOut(nil); panel.contentView = nil }
        for _ in 0..<4 {
            let target = ShelfCanvas(frame:canvas.bounds)
            target.style(.init(renderingMode:.liquidGlass),appearance:.dark)
            project(target,mode:.list)
            let previewScroll = target.scroll
            canvas.browseTransition.beginPreview(target:target,reduced:false) { _ in XCTFail("Cancelled preview cannot commit") }
            canvas.browseTransition.display(progress:0.5)
            canvas.browseTransition.finishPreview(committing:false)
            canvas.performBrowseChange(to:.categories,reduced:false) { project(canvas,mode:.categories) }
            canvas.performBrowseChange(to:.custom,reduced:false) { project(canvas,mode:.custom) }
            try await Task.sleep(for:.milliseconds(300))
            XCTAssertNil(previewScroll.superview,"Interrupted target must stay owned until retirement")
            func scrolls(_ view:NSView) -> [ShelfScrollView] {
                (view as? ShelfScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls)
            }
            XCTAssertEqual(scrolls(canvas).map(ObjectIdentifier.init),[ObjectIdentifier(canvas.scroll)])
            XCTAssertFalse(canvas.browseTransition.active)
        }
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
        canvas.content.layoutSubtreeIfNeeded()
    }
    @MainActor func testCrossfadeRetainsRealOldCellsAndKeepsMaterialAndHeaderStill() async throws {
        for glass in [false,true] {
            let (panel,canvas) = scene(glass:glass)
            defer { canvas.cancelContentMotion(); panel.orderOut(nil); panel.contentView = nil }
            let old = canvas.content
            let oldTile = try XCTUnwrap(old.preparedTiles.first)
            let oldID = oldTile.content?.id
            let material = canvas.material.subviews, frame = panel.frame, header = canvas.modePicker.frame
            canvas.performBrowseChange(to:.categories,reduced:false) { project(canvas,mode:.categories) }
            XCTAssertEqual(canvas.browseTransition.retiring.count,1)
            XCTAssertTrue(old.isDescendant(of:canvas.browseTransition.retiring[0]))
            XCTAssertTrue(oldTile.isDescendant(of:canvas.browseTransition.retiring[0]))
            XCTAssertNotNil(canvas.scroll.layer?.animation(forKey:ShelfBrowseTransition.animationKey))
            try await Task.sleep(nanoseconds:60_000_000)
            panel.displayIfNeeded()
            XCTAssertEqual(oldTile.content?.id,oldID,"Retired cells must not read the new projection")
            XCTAssertEqual(canvas.modePicker.frame,header); XCTAssertEqual(panel.frame,frame)
            XCTAssertEqual(canvas.material.subviews,material)
            XCTAssertTrue(CATransform3DIsIdentity(canvas.material.layer!.transform))
            XCTAssertNil(canvas.material.layer?.animation(forKey:ShelfBrowseTransition.animationKey))
            XCTAssertTrue(canvas.rootBackdrop.layer!.masksToBounds)
            let focus = try XCTUnwrap(canvas.content.foregroundLayer.animation(forKey:ShelfBrowseTransition.animationKey))
            XCTAssertEqual(focus.duration,ShelfBrowseTransition.duration)
            XCTAssertEqual(canvas.scroll.layer?.presentation()?.transform.m11 ?? 1,1,accuracy:0.0001)
            XCTAssertEqual(canvas.scroll.layer?.presentation()?.transform.m42 ?? 0,0,accuracy:0.0001)
            XCTAssertGreaterThan(old.foregroundDefocus,0)
            XCTAssertGreaterThan(canvas.content.foregroundDefocus,0)
            XCTAssertLessThan(canvas.content.foregroundDefocus,6)
            XCTAssertLessThan(canvas.scroll.layer?.presentation()?.opacity ?? 1,1)
            XCTAssertGreaterThan(canvas.scroll.layer?.presentation()?.transform.m41 ?? 0,0)
            try await Task.sleep(nanoseconds:260_000_000)
            XCTAssertTrue(canvas.browseTransition.retiring.isEmpty)
            XCTAssertNil(canvas.scroll.layer?.animation(forKey:ShelfBrowseTransition.animationKey))
            XCTAssertEqual(canvas.scroll.layer?.opacity,1)
            XCTAssertEqual(canvas.content.foregroundDefocus,0)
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
        let fade = try XCTUnwrap(animation.animations?.first as? CAKeyframeAnimation)
        let slide = try XCTUnwrap(animation.animations?.compactMap { $0 as? CAKeyframeAnimation }.first { $0.keyPath == "transform.translation.x" })
        XCTAssertEqual((fade.values?.first as? NSNumber)?.floatValue ?? -1,alpha,accuracy:0.03)
        XCTAssertEqual((slide.values?.first as? NSNumber)?.doubleValue ?? -999,Double(x),accuracy:0.6)
        XCTAssertTrue(animation.animations!.compactMap { $0 as? CAPropertyAnimation }.allSatisfy {
            $0.keyPath == "opacity" || $0.keyPath == "transform.translation.x"
        })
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
        XCTAssertEqual(canvas.browseTransition.retiring.count,1,"Reduced Motion retains both scenes for an opacity-only crossfade")
        XCTAssertEqual(canvas.content.foregroundDefocus,0)
        let animation = try XCTUnwrap(canvas.scroll.layer?.animation(forKey:ShelfBrowseTransition.animationKey) as? CAAnimationGroup)
        XCTAssertEqual(animation.duration,0.10)
        let slide = try XCTUnwrap(animation.animations?.compactMap { $0 as? CAKeyframeAnimation }.first { $0.keyPath == "transform.translation.x" })
        XCTAssertTrue(slide.values!.allSatisfy { ($0 as? NSNumber)?.doubleValue == 0 })
        XCTAssertNil(canvas.content.foregroundLayer.animation(forKey:ShelfBrowseTransition.animationKey))
        XCTAssertFalse(animation.animations!.compactMap { $0 as? CAPropertyAnimation }.contains { $0.keyPath == "transform.scale" })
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
        let old = canvas.content
        let tile = try XCTUnwrap(old.preparedTiles.first)
        let oldID = tile.content?.id
        let hosts = old.hostingViewIdentities
        canvas.performBrowseChange(to:.list,reduced:false) { project(canvas,mode:.list) }
        try await Task.sleep(for:.milliseconds(50))
        XCTAssertEqual(old.hostingViewIdentities,hosts)
        XCTAssertTrue(old.isDescendant(of:canvas))
        XCTAssertEqual(tile.content?.id,oldID)
        let picker = ShelfModePicker(frame:NSRect(x:0,y:0,width:300,height:36))
        picker.select(.list)
        XCTAssertNotNil(picker.plate.animation(forKey:"shelf-position"))
        picker.layout()
        XCTAssertNotNil(picker.plate.animation(forKey:"shelf-position"),"Same-size layout must not cancel the selection glide")
    }
}
