import AppKit
import XCTest
@testable import MacTaskbar

final class ShelfRevealTests: XCTestCase {
    func testExpansionKeepsAspectAndLandsExactlyAcrossMonitorCoordinates() {
        for destination in [NSRect(x: 200,y: 70,width: 1000,height: 720),NSRect(x: -1500,y: -750,width: 1100,height: 650)] {
            let anchor = NSRect(x: destination.minX+30,y: destination.minY-42,width: 32,height: 32)
            let seed = ShelfReveal.frame(progress: 0,anchor: anchor,destination: destination)
            XCTAssertEqual(seed.midX,anchor.midX,accuracy: 0.0001)
            XCTAssertEqual(seed.midY,anchor.midY,accuracy: 0.0001)
            XCTAssertEqual(seed.width,anchor.width,accuracy: 0.0001)
            var prior = 0.0
            for fraction in stride(from: 0.0,through: 1.0,by: 0.01) {
                let p = fraction
                XCTAssertGreaterThanOrEqual(p,prior); XCTAssertLessThanOrEqual(p,1)
                let frame = ShelfReveal.frame(progress: p,anchor: anchor,destination: destination)
                XCTAssertEqual(frame.width/frame.height,destination.width/destination.height,accuracy: 0.0001)
                prior = p
            }
            XCTAssertEqual(ShelfReveal.frame(progress: 1,anchor: anchor,destination: destination),destination)
        }
    }
    func testSmoothMotionIsMonotonicAndIndependentOfRefreshRate() {
        for target in [0.0,1.0] {
            var endpoints: [Double] = []
            for hz in [60.0,120.0] {
                var motion = ShelfReveal.Motion(position: 1-target,target: target)
                var previous = motion.position
                for _ in 0..<Int(hz/2) {
                    motion.advance(seconds: 1/hz)
                    XCTAssertTrue((0...1).contains(motion.position))
                    XCTAssertGreaterThanOrEqual((motion.position-previous)*(2*target-1),0)
                    previous = motion.position
                }
                XCTAssertTrue(motion.settled)
                endpoints.append(motion.position)
            }
            XCTAssertEqual(endpoints[0],endpoints[1],accuracy: 0.0000001)
        }
    }
    func testInterruptedMotionCarriesVelocityAndSettlesWithoutOvershoot() {
        var motion = ShelfReveal.Motion(position: 0,target: 1)
        motion.advance(seconds: 0.06)
        let before = motion
        motion = ShelfReveal.Motion(position: motion.position,velocity: motion.velocity,target: 0)
        XCTAssertEqual(motion.position,before.position)
        XCTAssertEqual(motion.velocity,before.velocity)
        motion.advance(seconds: 0.001)
        XCTAssertGreaterThan(motion.position,before.position,"Reversal first brakes the existing motion")
        for _ in 0..<60 { motion.advance(seconds: 1.0/120) }
        XCTAssertTrue(motion.settled)
        XCTAssertGreaterThanOrEqual(motion.position,0)
        XCTAssertEqual(ShelfReveal.opacity(progress: 0),0)
        XCTAssertEqual(ShelfReveal.opacity(progress: 1),1)
    }
    @MainActor func testScalingPreservesGridCapacityAndNativeControlGeometry() {
        _ = NSApplication.shared
        let size = NSSize(width: 1000,height: 720)
        let canvas = ShelfCanvas(frame: NSRect(origin: .zero,size: size))
        let host = ShelfRevealHost(canvas: canvas)
        canvas.project((0..<80).map { ShelfTileContent(id: "app:\($0)",name: "App \($0)",detail: "",folder: false,available: true) },scope: nil,title: "",searching: false,selection: nil)
        canvas.layoutSubtreeIfNeeded()
        let capacity = canvas.capacity, tile = canvas.pageLayout.layoutAttributesForItem(at: IndexPath(item: 4,section: 0))!.frame
        for scale in [0.04,0.2,0.7,1.0,0.5,0.8,1.0] {
            host.setFrameSize(NSSize(width: size.width*scale,height: size.height*scale))
            host.present(NSRect(origin: .zero,size: host.frame.size))
            canvas.layoutSubtreeIfNeeded()
            XCTAssertEqual(canvas.bounds.width,size.width,accuracy: 0.001)
            XCTAssertEqual(canvas.bounds.height,size.height,accuracy: 0.001)
            XCTAssertEqual(canvas.capacity,capacity)
            XCTAssertEqual(canvas.pageLayout.layoutAttributesForItem(at: IndexPath(item: 4,section: 0))!.frame,tile)
            XCTAssertEqual(canvas.frame.size,size)
            XCTAssertEqual(canvas.layer!.affineTransform().a,scale,accuracy: 0.001)
            XCTAssertEqual(canvas.layer!.position,.zero)
        }
    }
    @MainActor func testReversalAndImmediateDismissalInvalidateOldCompletion() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.screens.first else { throw XCTSkip("Requires a native display") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let portal = ShelfPortal(directory: directory,catalogueProvider: ApplicationIndex(directory: directory,roots: []))
        defer { try? FileManager.default.removeItem(at: directory) }
        portal.start()
        let anchor = NSRect(x: screen.visibleFrame.midX,y: screen.visibleFrame.minY+6,width: 32,height: 32)
        portal.toggle(at: anchor,on: screen,style: .init())
        try await Task.sleep(nanoseconds: 100_000_000)
        let click = NSEvent.mouseEvent(with: .leftMouseDown,location: portal.panel!.convertPoint(fromScreen: NSPoint(x: anchor.midX,y: anchor.midY)),modifierFlags: [],timestamp: ProcessInfo.processInfo.systemUptime,windowNumber: portal.panel!.windowNumber,context: nil,eventNumber: 1,clickCount: 1,pressure: 1)!
        XCTAssertTrue(portal.handleCoveredOpener(click))
        XCTAssertFalse(portal.intent.wantsVisible)
        let before = portal.panel!.frame, progress = portal.revealProgress
        XCTAssertTrue(portal.handleCoveredOpener(click))
        XCTAssertEqual(portal.panel!.frame,before)
        XCTAssertEqual(portal.revealProgress,progress)
        try await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertTrue(portal.occupied); XCTAssertTrue(portal.intent.wantsVisible)
        XCTAssertEqual(portal.revealProgress,1)
        XCTAssertEqual(portal.panel!.alphaValue,1)
        portal.dismiss(.escape)
        portal.dismiss(.spaceChanged)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(portal.occupied); XCTAssertFalse(portal.panel!.isVisible)
        XCTAssertEqual(portal.revealProgress,0)
        try await portal.stop()
    }
}
