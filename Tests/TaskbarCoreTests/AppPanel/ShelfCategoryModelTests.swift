import TaskbarCore
import XCTest

final class ShelfCategoryModelTests: XCTestCase {
    func testDragTransferAndInsertionCommitOneMembershipAndOrderChange() throws {
        let apps = [app("a"),app("b"),app("c","Utilities")]
        var layout = ShelfCategoryLayout.baseline(apps)
        try layout.apply(.sortApps("category:Music",.custom),installed:apps)
        try layout.apply(.insertApps(["c"],to:"category:Music",index:1),installed:apps)
        XCTAssertEqual(layout.assignments["c"],"category:Music")
        XCTAssertEqual(layout.projection(apps,size:.nine).folders["category:Music"]?.apps,["a","c","b"])
        try layout.apply(.insertApps(["a"],to:"category:Music",index:3),installed:apps)
        XCTAssertEqual(layout.projection(apps,size:.nine).folders["category:Music"]?.apps,["c","b","a"])
        let accepted = layout
        XCTAssertThrowsError(try layout.apply(.insertApps(["a"],to:"category:Utilities",index:0),installed:apps))
        XCTAssertEqual(layout,accepted,"Name ordered targets reject manual insertion without moving membership")
        XCTAssertThrowsError(try layout.apply(.insertApps(["a"],to:"category:Music",index:99),installed:apps))
        XCTAssertEqual(layout,accepted)
        try layout.apply(.insertApps(["a"],to:"category:Utilities",index:nil),installed:apps)
        XCTAssertEqual(layout.assignments["a"],"category:Utilities")
        XCTAssertEqual(layout.groups.first { $0.id == "category:Music" }?.appOrder,["c","b"])
    }
    func testCustomAppOrderSurvivesNameModeAbsenceAndNewMembers() throws {
        let apps = [app("a"),app("b"),app("c","Utilities")]
        var layout = ShelfCategoryLayout.baseline(apps)
        try layout.apply(.sortApps("category:Music",.custom),installed:apps)
        try layout.apply(.reorderApps("category:Music",["b","a"]),installed:apps)
        XCTAssertEqual(layout.projection(apps,size:.nine).folders["category:Music"]?.apps,["b","a"])
        try layout.apply(.sortApps("category:Music",.name),installed:apps)
        XCTAssertEqual(layout.projection(apps,size:.nine).folders["category:Music"]?.apps,["a","b"])
        layout.reconcile(apps+[app("new")],policy:.metadata)
        try layout.apply(.moveApps(["c"],to:"category:Music"),installed:apps)
        try layout.apply(.sortApps("category:Music",.custom),installed:apps)
        XCTAssertEqual(layout.groups.first { $0.id == "category:Music" }?.appOrder,["b","a","new","c"])
        let available = [app("a"),app("new"),app("c")]
        try layout.apply(.reorderApps("category:Music",["c","a","new"]),installed:available)
        XCTAssertEqual(layout.groups.first { $0.id == "category:Music" }?.appOrder,["b","c","a","new"],"Missing b retains its slot")
        XCTAssertEqual(layout.projection(available+[app("b")],size:.four).folders["category:Music"]?.apps,["b","c","a","new"])
        try layout.apply(.moveApps(["c"],to:"category:Utilities"),installed:available)
        try layout.apply(.moveApps(["c"],to:"category:Music"),installed:available)
        XCTAssertEqual(layout.groups.first { $0.id == "category:Music" }?.appOrder,["b","a","new","c"])
        try layout.validate()
    }
    func testCustomReorderRejectsStaleOrDuplicateEntries() throws {
        let apps = [app("a"),app("b")]
        var layout = ShelfCategoryLayout.baseline(apps)
        try layout.apply(.sortApps("category:Music",.custom),installed:apps)
        let accepted = layout
        for order in [["a","a"],["b"],["b","missing"]] {
            XCTAssertThrowsError(try layout.apply(.reorderApps("category:Music",order),installed:apps))
            XCTAssertEqual(layout,accepted)
        }
        var corrupt = layout; corrupt.groups[0].appOrder = ["missing"]
        XCTAssertThrowsError(try corrupt.validate())
    }
    func testDeletingOrderedGroupAppendsMembersToOrderedOther() throws {
        let apps = [app("a"),app("b"),app("c","Other")]
        var layout = ShelfCategoryLayout.baseline(apps)
        try layout.apply(.sortApps("category:Music",.custom),installed:apps)
        try layout.apply(.sortApps(ShelfCategoryLayout.otherID,.custom),installed:apps)
        try layout.apply(.delete("category:Music"),installed:apps)
        XCTAssertEqual(layout.projection(apps,size:.nine).folders[ShelfCategoryLayout.otherID]?.apps,["c","a","b"])
        try layout.validate()
    }
    func testDeletingAnEarlierGroupPreservesSparseLaterPagePositions() throws {
        let apps = [app("a","Music"),app("b","Utilities"),app("c","Other")]
        var layout = ShelfCategoryLayout.baseline(apps)
        layout.placement = .init(columns:10,rows:6,size:.nine,positions:[
            "category:Music":.init(page:0,column:0,row:0),
            "category:Utilities":.init(page:0,column:2,row:0),
            ShelfCategoryLayout.otherID:.init(page:2,column:0,row:0)
        ])
        try layout.apply(.delete("category:Music"),installed:apps)
        XCTAssertEqual(layout.placement?.positions[ShelfCategoryLayout.otherID]?.page,2)
        XCTAssertEqual(layout.assignments["a"],ShelfCategoryLayout.otherID)
        try layout.validate()
    }
    func testDensityContextRestoresAnchorsUntilARealManualReorder() throws {
        let apps = [app("a","Music"),app("b","Utilities"),app("c","Travel")]
        var custom = ShelfCategoryLayout.baseline(apps)
        let ids = custom.projection(apps,size:.nine).root
        let ninePositions = Dictionary(uniqueKeysWithValues:zip(ids,[ShelfGrid.Position(page:0,column:4,row:2),.init(page:1,column:6,row:0),.init(page:0,column:0,row:0)]))
        let nine = ShelfCategoryGridPlacement(columns:10,rows:6,size:.nine,positions:ninePositions)
        try custom.apply(.place(nine),installed:apps)
        XCTAssertNil(custom.placement?.positions(for:ids,columns:10,rows:6,size:.eighteen))
        XCTAssertEqual(custom.placement?.positions(for:ids,columns:10,rows:6,size:.four),ninePositions)
        let decoded = try JSONDecoder().decode(ShelfCategoryLayout.self,from:JSONEncoder().encode(custom))
        XCTAssertEqual(decoded.placement?.positions(for:ids,columns:10,rows:6,size:.nine),ninePositions)
        let widePositions = Dictionary(uniqueKeysWithValues:zip(ids,[ShelfGrid.Position(page:0,column:0,row:0),.init(page:0,column:4,row:0),.init(page:0,column:0,row:2)]))
        try custom.apply(.place(.init(columns:10,rows:6,size:.eighteen,positions:widePositions)),installed:apps)
        XCTAssertNil(custom.placement?.positions(for:ids,columns:10,rows:6,size:.nine))
        XCTAssertEqual(custom.placement?.positions(for:ids,columns:10,rows:6,size:.eighteen),widePositions)
        var overlap = widePositions; overlap[ids[1]] = .init(page:0,column:2,row:0)
        XCTAssertThrowsError(try custom.apply(.place(.init(columns:10,rows:6,size:.eighteen,positions:overlap)),installed:apps))
    }
    private func app(_ id: String, _ category: String = "Music") -> ShelfCategoryApplication {
        .init(id:id,categoryID:"category:"+category,categoryName:category)
    }
    func testInitialCopyPreservesMembershipOrderAndGridWithoutAddingAnEmptyOtherCard() throws {
        let apps = [app("a"),app("b","Utilities"),app("c")]
        let placement = ShelfCategoryGridPlacement(columns:10,rows:6,size:.nine,positions:[
            "category:Utilities":.init(page:0,column:0,row:0),
            "category:Music":.init(page:1,column:2,row:0)])
        let custom = ShelfCategoryLayout.baseline(apps,order:["category:Utilities","category:Missing","category:Music"],placement:placement)
        try custom.validate()
        let tree = custom.projection(apps,size:.four)
        XCTAssertEqual(tree.root,["category:Utilities","category:Music"])
        XCTAssertEqual(tree.folders["category:Music"]?.apps,["a","c"])
        XCTAssertEqual(custom.placement,placement)
        XCTAssertEqual(custom.groups.last?.id,ShelfCategoryLayout.otherID)
    }
    func testManualMovesAndRenamesSurviveUpdatesAndNewAppsUseTheSourceIdentity() throws {
        var custom = ShelfCategoryLayout.baseline([app("a"),app("b","Utilities")])
        try custom.apply(.rename("category:Music","Leisure"),installed:[app("a"),app("b","Utilities")])
        try custom.apply(.moveApps(["a"],to:"category:Utilities"),installed:[app("a"),app("b","Utilities")])
        custom.reconcile([app("a","Video"),app("b","Utilities"),app("new")],policy:.metadata)
        XCTAssertEqual(custom.assignments["a"],"category:Utilities")
        XCTAssertEqual(custom.assignments["new"],"category:Music")
        XCTAssertEqual(custom.groups.first { $0.id == "category:Music" }?.name,"Leisure")
        XCTAssertFalse(custom.groups.contains { $0.id == "category:Video" })
        try custom.validate()
    }
    func testDeletedSourceStaysDeletedAndAppsGoToOther() throws {
        let apps = [app("a"),app("b","Utilities")]
        var custom = ShelfCategoryLayout.baseline(apps)
        try custom.apply(.delete("category:Music"),installed:apps)
        custom.reconcile(apps+[app("new")],policy:.metadata)
        XCTAssertEqual(custom.assignments["a"],ShelfCategoryLayout.otherID)
        XCTAssertEqual(custom.assignments["new"],ShelfCategoryLayout.otherID)
        XCTAssertFalse(custom.groups.contains { $0.sourceCategoryID == "category:Music" })
        XCTAssertTrue(custom.deletedSources.contains("category:Music"))
        XCTAssertThrowsError(try custom.apply(.delete(ShelfCategoryLayout.otherID),installed:apps))
        XCTAssertThrowsError(try custom.apply(.rename(ShelfCategoryLayout.otherID,"Elsewhere"),installed:apps))
    }
    func testOtherPolicyDoesNotReadCategoryForUnseenAppsOrChangeExistingAssignments() throws {
        var custom = ShelfCategoryLayout.baseline([app("a")])
        custom.reconcile([app("a","Utilities"),app("new","Business")],policy:.other)
        XCTAssertEqual(custom.assignments["a"],"category:Music")
        XCTAssertEqual(custom.assignments["new"],ShelfCategoryLayout.otherID)
        XCTAssertFalse(custom.groups.contains { $0.id == "category:Business" })
        custom.reconcile([app("new","Business")],policy:.metadata)
        XCTAssertEqual(custom.assignments["new"],ShelfCategoryLayout.otherID)
        let missing = custom.projection([],size:.nine)
        XCTAssertFalse(missing.root.contains(ShelfCategoryLayout.otherID))
        custom.reconcile([app("a")],policy:.other)
        XCTAssertEqual(custom.assignments["a"],"category:Music","Reinstall keeps its previous assignment")
        try custom.validate()
    }
    func testEmptyCustomGroupsRemainVisibleAndDuplicateNamesAreRejected() throws {
        var custom = ShelfCategoryLayout.baseline([app("a")])
        try custom.apply(.create("Work",id:"category:custom:work"),installed:[app("a")])
        XCTAssertTrue(custom.projection([app("a")],size:.nine).root.contains("category:custom:work"))
        XCTAssertThrowsError(try custom.apply(.create("  wOrK  ",id:"category:custom:duplicate"),installed:[app("a")]))
        XCTAssertThrowsError(try custom.apply(.create("Other",id:"category:custom:other"),installed:[app("a")]))
        XCTAssertThrowsError(try custom.apply(.rename("category:Music","\n"),installed:[app("a")]))
        try custom.apply(.moveApps(["a"],to:"category:custom:work"),installed:[app("a")])
        XCTAssertEqual(custom.groups.filter { $0.id == "category:Music" }.count,1,"Moving the last app keeps its group")
        let copy = try JSONDecoder().decode(ShelfCategoryLayout.self,from:JSONEncoder().encode(custom))
        XCTAssertEqual(custom,copy)
    }
    func testNewMetadataGroupDoesNotReuseAnUnrelatedCustomNamesake() throws {
        var custom = ShelfCategoryLayout.baseline([app("a")])
        try custom.apply(.create("Business",id:"category:custom:business"),installed:[app("a")])
        custom.reconcile([app("a"),app("new","Business")],policy:.metadata)
        XCTAssertEqual(custom.assignments["new"],"category:Business")
        XCTAssertEqual(custom.groups.first { $0.id == "category:Business" }?.name,"Business (2)")
        try custom.validate()
    }
    func testReorderingAndMovingAppsCannotDuplicateOrLoseMembership() throws {
        let apps = [app("a"),app("b","Utilities")]
        var custom = ShelfCategoryLayout.baseline(apps)
        let original = custom
        XCTAssertThrowsError(try custom.apply(.moveApps(["missing"],to:"category:Music"),installed:apps))
        XCTAssertEqual(custom,original)
        try custom.apply(.moveApps(["a","b"],to:ShelfCategoryLayout.otherID),installed:apps)
        XCTAssertEqual(Set(custom.assignments.keys),Set(apps.map(\.id)))
        XCTAssertEqual(custom.projection(apps,size:.nine).folders[ShelfCategoryLayout.otherID]?.apps,["a","b"])
        let placement = ShelfCategoryGridPlacement(columns:10,rows:6,size:.nine,positions:[
            ShelfCategoryLayout.otherID:.init(page:0,column:0,row:0),
            "category:Utilities":.init(page:0,column:2,row:0),
            "category:Music":.init(page:1,column:0,row:0)])
        try custom.apply(.place(placement),installed:apps)
        XCTAssertEqual(custom.groups.map(\.id),[ShelfCategoryLayout.otherID,"category:Utilities","category:Music"])
        XCTAssertEqual(custom.placement,placement)
        let accepted = custom
        XCTAssertThrowsError(try custom.apply(.place(.init(columns:10,rows:6,size:.nine,positions:[
            ShelfCategoryLayout.otherID:.init(page:0,column:0,row:0),
            "category:Utilities":.init(page:0,column:0,row:0),
            "category:Music":.init(page:1,column:0,row:0)])),installed:apps))
        XCTAssertEqual(custom,accepted)
        try custom.apply(.moveGroup("category:Music",offset:-1),installed:apps)
        XCTAssertNil(custom.placement)
    }
}
