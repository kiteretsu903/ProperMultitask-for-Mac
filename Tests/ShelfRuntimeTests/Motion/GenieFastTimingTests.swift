import AppKit
import XCTest
@testable import GenieWarpMesh

final class GenieFastTimingTests: XCTestCase {
    func testFastClockPreservesEndpointsSymmetryAndGentleEndpointSpeed() {
        let profile = GenieTimingProfile.gentleFast
        XCTAssertEqual(profile.value(0),0)
        XCTAssertEqual(profile.value(1),1)
        var previous = -1.0
        for step in 0...1000 {
            let t = Double(step)/1000, p = profile.value(t)
            XCTAssertGreaterThan(p,previous)
            XCTAssertEqual(p,1-profile.value(1-t),accuracy:1e-12)
            XCTAssertEqual(GenieTimingProfile.standard.value(t),t)
            previous = p
        }
        let epsilon = 0.00001
        let initialSpeed = profile.value(epsilon)/epsilon/0.4
        let finalSpeed = (1-profile.value(1-epsilon))/epsilon/0.4
        XCTAssertEqual(initialSpeed,1/0.5,accuracy:0.0001)
        XCTAssertEqual(finalSpeed,1/0.5,accuracy:0.0001)
        XCTAssertLessThan(profile.value(0.25),0.25,"Give the initial shaping phase more time")
        XCTAssertGreaterThan(profile.value(0.75),0.75,"Reach the settling phase earlier")
    }

    func testFastMeshAndBackdropRemainOnAcceptedGeometryInAllDirections() {
        let source = CGRect(x:100,y:120,width:800,height:600)
        for direction in [GenieDirection.bottom,.top,.left,.right] {
            let original = GenieLayerTrajectory(source:source,viewport:source.insetBy(dx:-100,dy:-100),
                target:CGRect(x:470,y:40,width:24,height:0.5),direction:direction,
                corrected:source.offsetBy(dx:12,dy:16),pixel:0.5,easing:.easeInOutQuart)
            var fast = original; fast.timing = .gentleFast
            for step in 0...20 {
                let t = Double(step)/20, expected = GenieTimingProfile.gentleFast.value(t)
                XCTAssertEqual(fast.points(at:t),original.points(at:expected),"Only clock timing may change; geometry must not")
                XCTAssertEqual(fast.materialOutline(at:t,inset:32,radius:18),original.materialOutline(at:expected,inset:32,radius:18),"Live backdrop must follow the same mesh clock")
            }
        }
    }
}
