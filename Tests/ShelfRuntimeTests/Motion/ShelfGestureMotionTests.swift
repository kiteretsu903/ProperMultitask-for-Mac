import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class ShelfGestureMotionTests: XCTestCase {
    @MainActor func testRealPortalReversalReleaseCancelAndExternalInterruption() async throws {
        _=NSApplication.shared
        let screen=try XCTUnwrap(NSScreen.main)
        for glass in [false,true] {
            let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:directory) }
            let portal=ShelfPortal(directory:directory,catalogueProvider:ApplicationIndex(directory:directory,roots:[]))
            let style=TaskbarStyle(renderingMode:glass ? .liquidGlass : .normal)
            portal.configure(.init(),alignment:.center,animation:.scale,style:style); portal.start()
            let anchor=NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.minY+5,width:36,height:32)
            func pose(_ token:UInt,_ direction:ShelfPinchDirection,_ amount:Double,_ phase:ShelfPinchSnapshot.Phase = .tracking, velocity:Double = 0) {
                portal.trackGesture(.init(token:token,direction:direction,ownsGesture:true,amount:amount,velocity:velocity,phase:phase),at:anchor,on:screen,style:style)
            }
            pose(1,.inward,0.35)
            var panel=try XCTUnwrap(portal.panel)
            let host=try XCTUnwrap(panel.contentView as? ShelfRevealHost)
            let frame=panel.frame
            XCTAssertTrue(portal.presentationAnimating); XCTAssertTrue(host.isTrackingGesture)
            XCTAssertLessThan(panel.alphaValue,0.35,"The first tracking sample cannot jump to its requested pose")
            XCTAssertNil(host.hitTest(NSPoint(x:200,y:200)))
            pose(1,.inward,0.75); pose(1,.inward,0.25)
            XCTAssertEqual(panel.frame,frame)
            pose(1,.inward,0.25,.ended); try await Task.sleep(for:.milliseconds(320))
            XCTAssertFalse(panel.isVisible); XCTAssertFalse(portal.intent.wantsVisible)
            XCTAssertFalse(host.isTrackingGesture); XCTAssertFalse(portal.presentationAnimating)
            pose(2,.inward,0.48); panel=try XCTUnwrap(portal.panel)
            pose(2,.inward,0.48,.ended,velocity:2.4); try await Task.sleep(for:.milliseconds(420))
            XCTAssertTrue(portal.intent.wantsVisible); XCTAssertTrue(panel.isVisible)
            XCTAssertFalse(host.isTrackingGesture); XCTAssertNil(host.glassDeparture)
            XCTAssertEqual(panel.alphaValue,1)
            XCTAssertEqual(portal.canvas?.layer?.opacity,1)
            XCTAssertTrue(portal.canvas?.search.activeEditor != nil,"Committed opening is ready to search")
            pose(3,.outward,0.8); pose(3,.outward,0.25); pose(3,.outward,0.25,.ended)
            try await Task.sleep(for:.milliseconds(320)); XCTAssertTrue(portal.intent.wantsVisible)
            pose(4,.outward,0.48); pose(4,.outward,0.48,.ended,velocity:2.4)
            try await Task.sleep(for:.milliseconds(420)); XCTAssertFalse(panel.isVisible)
            pose(5,.inward,0.55); portal.dismiss(.spaceChanged)
            XCTAssertFalse(portal.intent.wantsVisible); XCTAssertFalse(portal.presentationAnimating); XCTAssertFalse(host.isTrackingGesture)
            pose(6,.inward,0.55); try await Task.sleep(for:.milliseconds(100)); panel=try XCTUnwrap(portal.panel)
            portal.dismiss(.spaceSwitching); portal.cancelGesture(6); portal.dismiss(.spaceChanged)
            pose(6,.inward,0.9,.ended,velocity:2.4)
            XCTAssertTrue(portal.presentationAnimating,"A Space switch settles the live pinch pose hidden"); XCTAssertTrue(panel.isVisible)
            try await Task.sleep(for:.milliseconds(420))
            XCTAssertFalse(panel.isVisible); XCTAssertFalse(portal.intent.wantsVisible); XCTAssertFalse(portal.presentationAnimating)
            try await portal.stop()
        }
    }

}
