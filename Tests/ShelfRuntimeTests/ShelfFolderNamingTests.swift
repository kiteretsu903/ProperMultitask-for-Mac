import XCTest
@testable import MacTaskbar

final class ShelfFolderNamingTests: XCTestCase {
    func testSameDifferentMissingAndUnknownCategories() {
        let tools = "public.app-category.developer-tools", music = "public.app-category.music"
        XCTAssertEqual(ShelfFolderNaming.name(categories:[tools,tools]),"Developer Tools")
        XCTAssertEqual(ShelfFolderNaming.name(categories:[tools,music]),"Developer Tools")
        XCTAssertEqual(ShelfFolderNaming.name(categories:[nil,music]),"Music")
        XCTAssertEqual(ShelfFolderNaming.name(categories:["",nil]),"New Folder")
        XCTAssertEqual(ShelfFolderNaming.name(categories:["public.app-category.unknown",tools]),"Developer Tools")
        XCTAssertEqual(ShelfFolderNaming.name(categories:["public.app-category.action-games",tools]),"Games")
    }
    func testOldCatalogueWithoutCategoryStillDecodes() throws {
        let app = ShelfApplication(id:"test",name:"Test",url:URL(fileURLWithPath:"/Applications/Test.app"),alternatives:[],revision:"1",keys:[])
        let data = try JSONEncoder().encode(app)
        XCTAssertNil(try JSONDecoder().decode(ShelfApplication.self,from:data).category)
    }
}
