import XCTest
import AppKit
@testable import MacTaskbar
@testable import TaskbarCore

final class WindowEligibilityTests: XCTestCase {
    let id = WindowIdentity(pid: 42,launched: 1,windowID: 7)
    var popup: WindowEligibilityFacts {
        .init(layer: 101,main: false,modal: false,fullscreen: false,
              closeAbsent: true,minimizeAbsent: true,zoomAbsent: true,movable: true,resizable: false)
    }
    func testAuxiliaryLayersUseOneRuleWithoutAppTitleOrSize() {
        for layer in [3,101,1000] {
            var f = popup; f.layer = layer
            XCTAssertEqual(WindowEligibility.resolve(f,identity:id),.auxiliary)
        }
    }
    func testRealWindowPositiveEvidenceOverridesLayerPrior() {
        for change: (inout WindowEligibilityFacts) -> Void in [
            { $0.main = true }, { $0.modal = true }, { $0.fullscreen = true },
            { $0.closeAbsent = false }, { $0.minimizeAbsent = false },
            { $0.zoomAbsent = false }, { $0.resizable = true }, { $0.layer = 0 }
        ] {
            var f = popup; change(&f)
            XCTAssertEqual(WindowEligibility.resolve(f,identity:id),.independent)
        }
    }
    func testUnknownAttributesAreNotFalseOrAbsent() {
        for change: (inout WindowEligibilityFacts) -> Void in [
            { $0.main = nil }, { $0.modal = nil }, { $0.layer = nil },
            { $0.closeAbsent = nil }, { $0.minimizeAbsent = nil },
            { $0.zoomAbsent = nil }, { $0.resizable = nil }
        ] {
            var f = popup; change(&f)
            XCTAssertEqual(WindowEligibility.resolve(f,identity:id),.unresolved)
        }
    }
    func testNormalWindowNeedsNeitherMainNorControlsNorTitle() {
        XCTAssertEqual(WindowEligibility.resolve(.init(layer:0),identity:id),.independent)
    }
    func testOnlyVerifiedSameGenerationParentSuppressesIndependentCapsule() {
        var f = WindowEligibilityFacts(layer:0)
        let parent = WindowIdentity(pid:42,launched:1,windowID:8)
        f.parent = parent
        XCTAssertEqual(WindowEligibility.resolve(f,identity:id),.attached(parent))
        for bad in [id,.init(pid:43,launched:1,windowID:8),.init(pid:42,launched:2,windowID:8)] {
            f.parent = bad
            XCTAssertEqual(WindowEligibility.resolve(f,identity:id),.independent)
        }
    }
    func testUnknownCannotReviveButPositiveEvidenceCan() {
        var history = WindowEligibilityHistory()
        XCTAssertEqual(history.resolve(.auxiliary,identity:id),.auxiliary)
        XCTAssertEqual(history.resolve(.unresolved,identity:id),.auxiliary)
        XCTAssertEqual(history.resolve(.independent,identity:id),.independent)
        XCTAssertEqual(history.resolve(.unresolved,identity:id),.unresolved)
        _ = history.resolve(.auxiliary,identity:id); history.retain([])
        XCTAssertEqual(history.resolve(.unresolved,identity:id),.unresolved)
    }
    func testTransientNormalLayerCannotPublishFreshPopup() {
        var history = WindowEligibilityHistory()
        var facts = popup
        facts.layer = 0; facts.initialObservation = history.needsInitialEvidence(id)
        let first = history.resolve(WindowEligibility.resolve(facts,identity:id),identity:id)
        XCTAssertEqual(first,.unresolved)
        XCTAssertFalse(history.includes(first,identity:id,now:0))
        facts.layer = 101
        let next = history.resolve(WindowEligibility.resolve(facts,identity:id),identity:id)
        XCTAssertEqual(next,.auxiliary)
        XCTAssertFalse(history.includes(next,identity:id,now:0.15))
        facts.layer = 0; facts.closeAbsent = false
        XCTAssertEqual(WindowEligibility.resolve(facts,identity:id),.independent)
    }
    func testNewUnknownWaitsForLateServerEvidenceWithoutFlashing() {
        var history = WindowEligibilityHistory()
        XCTAssertFalse(history.includes(history.resolve(.unresolved,identity:id),identity:id,now:0))
        let resolved = history.resolve(.auxiliary,identity:id)
        XCTAssertFalse(history.includes(resolved,identity:id,now:0.1))
        XCTAssertTrue(history.isExcluded(id))
        XCTAssertFalse(history.includes(history.resolve(.unresolved,identity:id),identity:id,now:1))
        XCTAssertTrue(history.includes(history.resolve(.independent,identity:id),identity:id,now:2))
        XCTAssertFalse(history.isExcluded(id))
        XCTAssertTrue(history.includes(.unresolved,identity:id,now:3))
    }
    func testPersistentUnknownIsBoundedAndIdentityCleanupResetsIt() {
        var history = WindowEligibilityHistory()
        XCTAssertFalse(history.includes(.unresolved,identity:id,now:0))
        XCTAssertFalse(history.includes(.unresolved,identity:id,now:0.39))
        XCTAssertTrue(history.includes(.unresolved,identity:id,now:0.41))
        history.retain([])
        XCTAssertFalse(history.includes(.unresolved,identity:id,now:1))
    }
    func testContentCompletionCannotReviveExcludedWindow() throws {
        var gate = ContentWindowAdmission()
        let token = try XCTUnwrap(gate.includes(id,suspect:true,onScreen:true,hidden:false,minimized:false,now:0).request)
        gate.invalidate(id)
        XCTAssertFalse(gate.complete(id,token:token,evidence:.visible,now:1))
        XCTAssertFalse(gate.isCurrent(id,token:token))
        XCTAssertNil(gate.retryAt(id))
        XCTAssertNil(gate.includes(id,suspect:true,onScreen:true,hidden:false,minimized:false,now:2).request)
        gate.allow(id)
        XCTAssertNotNil(gate.includes(id,suspect:true,onScreen:true,hidden:false,minimized:false,now:3).request)
    }
}
