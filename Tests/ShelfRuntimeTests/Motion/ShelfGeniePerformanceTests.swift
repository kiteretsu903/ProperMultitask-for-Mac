import AppKit
import XCTest
@testable import GenieWarpMesh

final class ShelfGeniePerformanceTests: XCTestCase {
    @MainActor func testFixedMeshStorageSurvivesFrameUpdatesAndRapidReversal() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let frame = NSRect(x:screen.visibleFrame.minX+80,y:screen.visibleFrame.minY+90,width:600,height:420)
        let panel = NSPanel(contentRect:frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        let effect = GenieEffect(); effect.passesThroughTarget = true
        effect.retreatEnd = 1; effect.retreatEasingType = effect.easingType
        defer { panel.orderOut(nil); effect.cancel() }
        effect.restore(window:panel,from:NSRect(x:frame.midX,y:frame.minY-30,width:32,height:1),direction:.bottom)
        XCTAssertEqual(effect.passageColumns,2); XCTAssertGreaterThan(effect.passageRows,1)
        let address = effect.passageMesh.withUnsafeBufferPointer { UInt(bitPattern:$0.baseAddress!) }
        try await Task.sleep(nanoseconds:120_000_000)
        XCTAssertEqual(effect.passageMesh.withUnsafeBufferPointer { UInt(bitPattern:$0.baseAddress!) },address)
        let pose = effect.currentProgress
        XCTAssertTrue(effect.reverse(opening:false,completion:nil))
        XCTAssertEqual(effect.currentProgress,pose)
        try await Task.sleep(nanoseconds:40_000_000)
        XCTAssertEqual(effect.passageMesh.withUnsafeBufferPointer { UInt(bitPattern:$0.baseAddress!) },address)
        XCTAssertEqual(effect.passageMesh.last?.local.x,600)
        XCTAssertEqual(effect.passageMesh.last?.local.y,420)
        XCTAssertEqual(effect.lastWarpError,.success)
    }

    @MainActor func testNewWindowSizeDisplayAndDirectionReplaceCachedUVsBeforeFirstFrame() throws {
        _ = NSApplication.shared
        let effect = GenieEffect(); effect.passesThroughTarget = true
        effect.retreatEnd = 1; effect.retreatEasingType = effect.easingType
        for screen in NSScreen.screens {
            for (index,direction) in [GenieDirection.bottom,.left,.top,.right].enumerated() {
                let width = CGFloat(480+index*30), height = CGFloat(300+index*20)
                let frame = NSRect(x:screen.visibleFrame.minX+80,y:screen.visibleFrame.minY+70,width:width,height:height)
                let panel = NSPanel(contentRect:frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
                defer { panel.orderOut(nil); effect.cancel() }
                let target: NSRect
                switch direction {
                case .bottom,.auto: target = NSRect(x:frame.midX,y:frame.minY-20,width:32,height:1)
                case .top: target = NSRect(x:frame.midX,y:frame.maxY+20,width:32,height:1)
                case .left: target = NSRect(x:frame.minX-20,y:frame.midY,width:1,height:32)
                case .right: target = NSRect(x:frame.maxX+20,y:frame.midY,width:1,height:32)
                }
                effect.restore(window:panel,from:target,direction:direction)
                let vertical = direction == .top || direction == .bottom
                XCTAssertEqual(vertical ? effect.passageColumns : effect.passageRows,2)
                XCTAssertGreaterThan(vertical ? effect.passageRows : effect.passageColumns,1)
                XCTAssertEqual(effect.passageMesh.count,effect.passageColumns*effect.passageRows)
                XCTAssertEqual(effect.passageMesh.first?.local.x,0)
                XCTAssertEqual(effect.passageMesh.first?.local.y,0)
                XCTAssertEqual(effect.passageMesh.last?.local.x,Float(width))
                XCTAssertEqual(effect.passageMesh.last?.local.y,Float(height))
                XCTAssertTrue(effect.passageMesh.allSatisfy { $0.global.x.isFinite && $0.global.y.isFinite })
                XCTAssertEqual(effect.lastWarpError,.success)
            }
        }
    }
}
