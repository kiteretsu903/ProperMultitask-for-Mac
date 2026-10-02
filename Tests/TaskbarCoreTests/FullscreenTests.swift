import XCTest
@testable import TaskbarCore

final class FullscreenTests: XCTestCase {
    let primary = DisplayGeometry(id: 1, frame: CGRect(x: 0,y: 0,width: 1440,height: 932))
    let external = DisplayGeometry(id: 3, frame: CGRect(x: -178,y: -1080,width: 1920,height: 1080))
    let id = WindowIdentity(pid: 42,launched: 1,windowID: 100)
    var detector = FullscreenDetector()
    func window(native: Bool? = false, custom: Bool = true, frame: CGRect? = nil, eligible: Bool = true) -> FullscreenWindow {
        FullscreenWindow(identity: id,frame: frame ?? primary.frame,native: native,customStructure: custom,eligible: eligible)
    }
    func surface(_ w: FullscreenWindow) -> FullscreenSurface {
        FullscreenSurface(id: w.identity.windowID,pid: w.identity.pid,frame: w.frame,ordinary: true)
    }
    func observe(_ windows: [FullscreenWindow], time: Double, front: Int32? = 42, presenting: Int32? = 42,
                 surfaces: [FullscreenSurface]? = [], failedAX: Bool = false, running: Set<Int32> = [42], displays: [DisplayGeometry]? = nil) {
        detector.observe(windows: windows,surfaces: surfaces == nil ? nil : (surfaces!.isEmpty ? windows.map(surface) : surfaces),
            displays: displays ?? [primary,external],runningPIDs: running,successfulPIDs: failedAX ? [] : [42],
            presentingPID: presenting,frontPID: front,now: time)
    }
    func confirm(_ w: FullscreenWindow? = nil) {
        observe([w ?? window()],time: 0); observe([w ?? window()],time: 0.31)
    }
    func observeOtherApplication(time: Double, surfaces: [FullscreenSurface]? = nil,
                                 processLaunches: [Int32:TimeInterval] = [:]) {
        detector.observe(windows: [],surfaces: surfaces ?? [surface(window())],
            displays: [primary,external],runningPIDs: [42,99],successfulPIDs: [99],
            scannedPIDs: [99],processLaunches: processLaunches,
            presentingPID: nil,frontPID: 99,now: time)
    }
    func testNativeBypassesGeometryAndPresentation() {
        observe([window(native: true,custom: false,frame: CGRect(x: 0,y: 29,width: 1440,height: 903))],time: 0,presenting: nil)
        XCTAssertEqual(detector.hiddenDisplays,[1])
    }
    func testCustomConfirmationAndExternalOwnership() {
        let w = window(frame: external.frame)
        observe([w],time: 0); XCTAssertTrue(detector.hiddenDisplays.isEmpty)
        observe([w],time: 0.2); XCTAssertTrue(detector.hiddenDisplays.isEmpty)
        observe([w],time: 0.31); XCTAssertEqual(detector.hiddenDisplays,[3])
    }
    func testMaximizedAndTitledLookalikesStayVisible() {
        for w in [window(custom: false),window(frame: CGRect(x: 0,y: 29,width: 1440,height: 903)),window(frame: CGRect(x: 0,y: 0,width: 1440,height: 1872))] {
            detector.reset(); confirm(w); XCTAssertTrue(detector.hiddenDisplays.isEmpty)
        }
    }
    func testAmbiguousBorderlessDoesNotConfirm() {
        observe([window()],time: 0,presenting: nil); observe([window()],time: 1,presenting: nil)
        XCTAssertTrue(detector.hiddenDisplays.isEmpty)
    }
    func testConfirmationSurvivesFocusOnOtherDisplay() {
        confirm()
        let peer = FullscreenSurface(id: 200,pid: 99,frame: external.frame,ordinary: true)
        observe([window()],time: 1,front: 99,presenting: nil,surfaces: [peer,surface(window())])
        XCTAssertEqual(detector.hiddenDisplays,[1])
    }
    func testSameDisplayOcclusionAndPlaybackOverlay() {
        confirm()
        let peer = FullscreenSurface(id: 200,pid: 99,frame: CGRect(x: 100,y: 100,width: 600,height: 400),ordinary: true)
        observe([window()],time: 1,front: 99,presenting: nil,surfaces: [peer,surface(window())])
        XCTAssertTrue(detector.hiddenDisplays.isEmpty)
        let overlay = FullscreenSurface(id: 201,pid: 42,frame: peer.frame,ordinary: false)
        observe([window()],time: 2,front: 99,presenting: nil,surfaces: [overlay,surface(window())])
        XCTAssertEqual(detector.hiddenDisplays,[1])
    }
    func testInactiveStartupDoesNotGuess() {
        observe([window()],time: 0,front: 99,presenting: nil)
        observe([window()],time: 1,front: 99,presenting: nil)
        XCTAssertTrue(detector.hiddenDisplays.isEmpty)
        observe([window()],time: 2); observe([window()],time: 2.31)
        XCTAssertEqual(detector.hiddenDisplays,[1])
    }
    func testMissingAXExpiresWithoutRefreshingGrace() {
        confirm()
        observe([],time: 0.5,surfaces: [surface(window())],failedAX: true)
        XCTAssertEqual(detector.hiddenDisplays,[1])
        observe([],time: 1.4,surfaces: [surface(window())],failedAX: true)
        XCTAssertTrue(detector.hiddenDisplays.isEmpty)
    }
    func testScopedScansPreserveOtherAppsConfirmedFullscreenWithoutRefreshingAXGrace() {
        confirm()
        for time in [0.5,1.4,2.5] {
            observeOtherApplication(time: time)
            XCTAssertEqual(detector.hiddenDisplays,[1])
            XCTAssertTrue(detector.needsFollowup)
        }
        observe([],time: 2.6,front: 99,presenting: nil,surfaces: [surface(window())],failedAX: true)
        XCTAssertTrue(detector.hiddenDisplays.isEmpty,"A later full scan failure still uses the original evidence age")
    }
    func testScopedScanKeepsUnconfirmedFullscreenUnconfirmed() {
        observe([window()],time: 0)
        observeOtherApplication(time: 2)
        XCTAssertTrue(detector.hiddenDisplays.isEmpty)
        XCTAssertEqual(detector.unconfirmedDisplays,[1])
        XCTAssertTrue(detector.needsFollowup)
    }
    func testScopedScansStillApplyFreshOcclusionAndServerAbsence() {
        confirm()
        let peer = FullscreenSurface(id: 200,pid: 99,frame: primary.frame,ordinary: true)
        observeOtherApplication(time: 2,surfaces: [peer,surface(window())])
        XCTAssertTrue(detector.hiddenDisplays.isEmpty)
        XCTAssertEqual(detector.fullscreenWindows,[id])
        observeOtherApplication(time: 3)
        XCTAssertEqual(detector.hiddenDisplays,[1])
        observeOtherApplication(time: 4,surfaces: [])
        XCTAssertTrue(detector.fullscreenWindows.isEmpty)
    }
    func testScopedScanCannotRetainResizedCustomFullscreenOrReusedProcess() {
        confirm()
        var resized = surface(window()); resized.frame.size.width -= 100
        observeOtherApplication(time: 2,surfaces: [resized])
        XCTAssertTrue(detector.fullscreenWindows.isEmpty)
        detector.reset(); confirm()
        observeOtherApplication(time: 2,processLaunches: [42:2,99:1])
        XCTAssertTrue(detector.fullscreenWindows.isEmpty)
    }
    func testFailedAttributeIsNotFalseAndNeverConfirms() {
        confirm(window(native: true))
        observe([window(native: nil)],time: 0.5); XCTAssertEqual(detector.hiddenDisplays,[1])
        observe([window(native: nil)],time: 1.4); XCTAssertTrue(detector.hiddenDisplays.isEmpty)
        observe([window(native: nil)],time: 2); XCTAssertTrue(detector.hiddenDisplays.isEmpty)
    }
    func testUnknownCustomStructureUsesUncertaintyGraceAndCannotConfirm() {
        confirm()
        var unknown = window(); unknown.customStructure = nil
        observe([unknown],time: 0.5)
        XCTAssertEqual(detector.hiddenDisplays,[1],"A failed structure read is not an ordinary-window result")
        observe([unknown],time: 1.4)
        XCTAssertTrue(detector.hiddenDisplays.isEmpty,"Existing uncertainty grace remains bounded")
        detector.reset(); observe([unknown],time: 2); observe([unknown],time: 3)
        XCTAssertTrue(detector.hiddenDisplays.isEmpty,"Missing structure must not establish new fullscreen evidence")
    }
    func testServerFailureExpiresAndDoesNotNewlyHideBlockedWindow() {
        confirm()
        observe([window()],time: 0.6,surfaces: nil); XCTAssertEqual(detector.hiddenDisplays,[1])
        observe([window()],time: 1.4,surfaces: nil); XCTAssertTrue(detector.hiddenDisplays.isEmpty)
        detector.reset(); confirm()
        let peer = FullscreenSurface(id: 201,pid: 99,frame: primary.frame,ordinary: true)
        observe([window()],time: 0.4,front: 99,presenting: nil,surfaces: [peer,surface(window())])
        observe([window()],time: 0.5,front: 99,presenting: nil,surfaces: nil)
        XCTAssertTrue(detector.hiddenDisplays.isEmpty)
    }
    func testExitCloseHideMinimizeAndSpaceChangeClear() {
        for next in [[],[window(custom: false)],[window(eligible: false)]] {
            detector.reset(); confirm(); observe(next,time: 0.5)
            XCTAssertTrue(detector.hiddenDisplays.isEmpty)
        }
        detector.reset(); confirm(); observe([window()],time: 0.5,running: [])
        XCTAssertTrue(detector.hiddenDisplays.isEmpty)
    }
    func testWindowServerAbsenceOverridesFailedAX() {
        confirm()
        observe([],time: 0.5,failedAX: true)
        XCTAssertTrue(detector.hiddenDisplays.isEmpty)
    }
    func testDisplayRemovalAndMoveRequireNewConfirmation() {
        confirm(); observe([window()],time: 0.4,displays: [external])
        XCTAssertTrue(detector.hiddenDisplays.isEmpty)
        observe([window(frame: external.frame)],time: 0.5)
        XCTAssertTrue(detector.hiddenDisplays.isEmpty)
        observe([window(frame: external.frame)],time: 0.81)
        XCTAssertEqual(detector.hiddenDisplays,[3])
    }
    func testPIDReuseDoesNotInheritConfirmation() {
        confirm(); var w = window()
        w.identity = WindowIdentity(pid: 42,launched: 2,windowID: 100)
        observe([w],time: 0.4); XCTAssertTrue(detector.hiddenDisplays.isEmpty)
    }
    func testTwoDisplaysCanHideIndependently() {
        var other = window(frame: external.frame)
        other.identity = WindowIdentity(pid: 42,launched: 1,windowID: 101)
        observe([window(),other],time: 0); observe([window(),other],time: 0.31)
        XCTAssertEqual(detector.hiddenDisplays,[1,3])
        observe([other],time: 0.5); XCTAssertEqual(detector.hiddenDisplays,[3])
    }
    func testForegroundLosingPresentationClearsAndRapidReentryWaits() {
        confirm(); observe([window()],time: 0.4,presenting: nil)
        XCTAssertTrue(detector.hiddenDisplays.isEmpty)
        observe([window()],time: 0.5); XCTAssertTrue(detector.hiddenDisplays.isEmpty)
        observe([window()],time: 0.81); XCTAssertEqual(detector.hiddenDisplays,[1])
    }
}
