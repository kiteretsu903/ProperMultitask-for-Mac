import XCTest
@testable import TaskbarCore

final class WorkAreaActionTests: XCTestCase {
    let id = WindowIdentity(pid: 10,launched: 1,windowID: 2)
    let visible = CGRect(x: -1440,y: 929,width: 1440,height: 900)
    var small: CGRect { CGRect(x: -1340,y: 1100,width: 700,height: 450) }
    func testDragIsNeverCorrectedWhileHeldButSnapOnReleaseIs() {
        var a = WorkAreaActions()
        a.observe(id,frame: small,visible: visible,now: 0)
        a.pointerChanged(down: true)
        a.observe(id,frame: visible,visible: visible,now: 1)
        XCTAssertFalse(a.shouldCorrect(id,frame: visible,now: 1.1))
        XCTAssertTrue(a.pointerChanged(down: false))
        a.observe(id,frame: visible,visible: visible,now: 1.2)
        XCTAssertTrue(a.shouldCorrect(id,frame: visible,now: 1.6))
        a.pointerChanged(down: true)
        a.observe(id,frame: small,visible: visible,now: 2)
        a.pointerChanged(down: false)
        a.observe(id,frame: small,visible: visible,now: 2.1)
        XCTAssertFalse(a.shouldCorrect(id,frame: small,now: 2.5))
        a.pointerChanged(down: true)
        let moved = small.offsetBy(dx: 0,dy: 200)
        a.observe(id,frame: moved,visible: visible,now: 3)
        a.pointerChanged(down: false)
        a.observe(id,frame: moved,visible: visible,now: 3.1)
        XCTAssertFalse(a.shouldCorrect(id,frame: moved,now: 3.5))
    }
}

final class TaskbarSpacingTests: XCTestCase {
}
