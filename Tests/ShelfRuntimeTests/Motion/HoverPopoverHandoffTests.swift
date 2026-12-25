import AppKit
import TaskbarCore
import XCTest
@testable import MacTaskbar

@MainActor final class HoverPopoverHandoffTests: XCTestCase {
    private func displayID(for screen: NSScreen) throws -> UInt32 {
        let number = try XCTUnwrap(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
        return number.uint32Value
    }

    func testPlateFrameConversionsRoundTripAcrossUniformAndAsymmetricInsets() {
        let sourcePlate = NSRect(x: 120, y: 52, width: 240, height: 180)
        let pose = HoverPopoverPose(plateFrame: sourcePlate, alpha: 0.85)
        XCTAssertEqual(pose.windowFrame(shadowInset: 32), NSRect(x: 88, y: 20, width: 304, height: 244))

        // Uniform inset (Preview / Running Apps) scaling from small to large plate.
        let targetUniformWindow = NSRect(x: 368, y: 20, width: 664, height: 424)
        let uniformSource = pose.motionSourceWindowFrame(forTargetWindowFrame: targetUniformWindow, shadowInset: 32)
        let recoveredUniform = HoverPopoverPose.livePlateFrame(
            visualWindowFrame: uniformSource,
            restingWindowFrame: targetUniformWindow,
            shadowInset: 32
        )
        XCTAssertEqual(recoveredUniform.minX, sourcePlate.minX, accuracy: 0.001)
        XCTAssertEqual(recoveredUniform.minY, sourcePlate.minY, accuracy: 0.001)
        XCTAssertEqual(recoveredUniform.width, sourcePlate.width, accuracy: 0.001)
        XCTAssertEqual(recoveredUniform.height, sourcePlate.height, accuracy: 0.001)

        // Asymmetric bottom slack inset (Stickies) scaling from Preview to Stickies and back.
        let stickiesInsets = NSEdgeInsets(
            top: PreviewChrome.shadowInset,
            left: PreviewChrome.shadowInset,
            bottom: PreviewChrome.shadowInset + StickiesChrome.motionBottomSlack,
            right: PreviewChrome.shadowInset
        )
        let targetStickiesWindow = NSRect(x: 368, y: 10, width: 664, height: 434)
        let stickiesSource = pose.motionSourceWindowFrame(
            forTargetWindowFrame: targetStickiesWindow,
            plateInsets: stickiesInsets
        )
        let recoveredStickies = HoverPopoverPose.livePlateFrame(
            visualWindowFrame: stickiesSource,
            restingWindowFrame: targetStickiesWindow,
            plateInsets: stickiesInsets
        )
        XCTAssertEqual(recoveredStickies.minX, sourcePlate.minX, accuracy: 0.001)
        XCTAssertEqual(recoveredStickies.minY, sourcePlate.minY, accuracy: 0.001)
        XCTAssertEqual(recoveredStickies.width, sourcePlate.width, accuracy: 0.001)
        XCTAssertEqual(recoveredStickies.height, sourcePlate.height, accuracy: 0.001)
    }

    func testPreviewAndStickiesBidirectionalHandoffAlignmentAndTeardown() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let screenID = try displayID(for: screen)
        let previewAnchor = NSRect(x: screen.frame.minX + 180, y: screen.frame.minY + 40, width: 64, height: 32)
        let stickiesAnchor = NSRect(x: screen.frame.minX + 60, y: screen.frame.minY + 40, width: 32, height: 32)
        let style = TaskbarStyle(layout: .floating)

        let item = TrackedWindow(
            identity: .init(pid: 77, launched: 1, windowID: 7),
            appName: "Fixture",
            bundleID: "test.hover-handoff",
            title: "Main",
            frame: NSRect(x: 100, y: 100, width: 480, height: 320),
            spaces: [],
            minimized: false,
            appHidden: false,
            focused: false
        )
        let image = NSImage(size: item.frame.size)
        let snapshots = SnapshotService(captureImage: { _, _ in image }, permission: { true }, stageManagerEnabled: { false })
        _ = await snapshots.capture(item.identity)

        let preview = PreviewController()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("handoff-test-" + UUID().uuidString)
        defer {
            preview.hide(animated: false)
            try? FileManager.default.removeItem(at: dir)
        }
        let stickies = StickiesController(url: dir.appendingPathComponent("stickies.json"))
        defer { stickies.hide(animated: false) }
        await stickies.loadNow()

        // Open Preview and wait for settlement.
        preview.show(
            windows: [item],
            anchor: previewAnchor,
            screen: screen,
            snapshots: snapshots,
            style: style,
            previewHeight: 180,
            isStillValid: { true },
            canCreateWindow: { _ in false },
            choose: { _ in },
            perform: { _, _ in }
        )
        for _ in 0..<60 where preview.isPresenting || preview.isSwitching {
            try await Task.sleep(for: .milliseconds(20))
        }

        let previewPose = try XCTUnwrap(preview.visiblePlatePose(on: screenID))
        XCTAssertEqual(previewPose.alpha, 1, accuracy: 0.01)
        XCTAssertEqual(previewPose.plateFrame.minY, previewAnchor.maxY + HoverPopoverMotion.anchorGap, accuracy: 1)
        XCTAssertNil(preview.visiblePlatePose(on: screenID &+ 1))

        // Hand off Preview -> Stickies.
        preview.dismissForHandoff()
        XCTAssertNil(preview.panel)
        XCTAssertNil(preview.visiblePlatePose(on: screenID))

        stickies.scheduleHover(
            anchor: stickiesAnchor,
            screen: screen,
            style: style,
            cardSize: .standard,
            showDelay: 0.5,
            handoffFrom: previewPose
        )
        XCTAssertEqual(stickies.mode, .hover)
        XCTAssertTrue(stickies.isVisible)

        let stickiesPanel = try XCTUnwrap(stickies.panel)
        XCTAssertFalse(stickiesPanel.collectionBehavior.contains(.canJoinAllSpaces))

        // Unchanged anchor update (e.g. from render() during onPresentationChanged) must not cancel the handoff spring.
        stickies.updateAnchor(stickiesAnchor, on: screenID)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertFalse(stickiesPanel.contentView is StickiesChrome,
                           "Unchanged anchor update must keep active PanelMotion running")
        }

        // Mid-handoff pose is immediately available; interrupting with promoteToLockedOpen settles cleanly.
        let midStickiesPose = try XCTUnwrap(stickies.visiblePlatePose(on: screenID))
        XCTAssertGreaterThan(midStickiesPose.plateFrame.width, 0)
        XCTAssertGreaterThan(midStickiesPose.plateFrame.height, 0)

        stickies.promoteToLockedOpen()
        XCTAssertEqual(stickies.mode, .locked)
        XCTAssertTrue(stickiesPanel.contentView is StickiesChrome)

        let settledStickiesPose = try XCTUnwrap(stickies.visiblePlatePose(on: screenID))
        XCTAssertEqual(settledStickiesPose.plateFrame.minY, stickiesAnchor.maxY + HoverPopoverMotion.anchorGap, accuracy: 1)
        XCTAssertEqual(settledStickiesPose.plateFrame.minY, previewPose.plateFrame.minY, accuracy: 1)

        // Closing mid-handoff preserves the fixed chrome size without relayouting, then orders out cleanly.
        stickies.dismissForHandoff()
        stickies.scheduleHover(
            anchor: stickiesAnchor,
            screen: screen,
            style: style,
            cardSize: .standard,
            showDelay: 0.5,
            handoffFrom: previewPose
        )
        stickies.hide(animated: true)
        XCTAssertEqual(stickies.mode, .hidden)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            try await Task.sleep(for: .milliseconds(220))
        }
        XCTAssertFalse(stickiesPanel.isVisible)
        XCTAssertTrue(stickiesPanel.contentView is StickiesChrome)

        // Hand off Stickies -> Preview.
        stickies.scheduleHover(
            anchor: stickiesAnchor,
            screen: screen,
            style: style,
            cardSize: .standard,
            showDelay: 0.5,
            handoffFrom: previewPose
        )
        stickies.promoteToLockedOpen()
        let secondStickiesPose = try XCTUnwrap(stickies.visiblePlatePose(on: screenID))
        stickies.dismissForHandoff()
        XCTAssertEqual(stickies.mode, .hidden)
        XCTAssertFalse(stickies.isVisible)
        XCTAssertFalse(stickiesPanel.isVisible)
        XCTAssertNil(stickies.visiblePlatePose(on: screenID))

        preview.show(
            windows: [item],
            anchor: previewAnchor,
            screen: screen,
            snapshots: snapshots,
            style: style,
            previewHeight: 180,
            consumeHandoff: { secondStickiesPose },
            isStillValid: { true },
            canCreateWindow: { _ in false },
            choose: { _ in },
            perform: { _, _ in }
        )
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertTrue(preview.isSwitching)
        }
        for _ in 0..<80 where preview.isPresenting || preview.isSwitching {
            try await Task.sleep(for: .milliseconds(20))
        }
        let finalPreviewPanel = try XCTUnwrap(preview.panel)
        XCTAssertTrue(finalPreviewPanel.contentView is PreviewChrome)
        XCTAssertEqual(finalPreviewPanel.alphaValue, 1, accuracy: 0.001)
    }
}
