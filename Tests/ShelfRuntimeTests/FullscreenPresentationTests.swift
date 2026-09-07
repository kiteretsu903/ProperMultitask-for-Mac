import XCTest
import AppKit
@testable import MacTaskbar

final class FullscreenPresentationTests: XCTestCase {
    @MainActor func testActualFullscreenMembershipIsAddedForRevealAndRemovedOnHide() throws {
        _ = NSApplication.shared
        let states = PrivateWindowAPI.shared.activeSpaceStates()
        guard let display = DisplayState.read().first(where: { states[$0.uuid]?.kind == .fullscreen }),
              let space = states[display.uuid] else { throw XCTSkip("Requires an existing fullscreen Space") }
        let panel = BarPanel(display: display)
        defer { panel.stopPresentation() }
        panel.setPresented(false,animated: false)
        panel.configureFullscreenAccess(true)
        panel.setPresented(true,animated: false)
        CATransaction.flush()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        let id = UInt32(panel.windowNumber)
        XCTAssertTrue(try XCTUnwrap(PrivateWindowAPI.shared.spaces(id)).contains(space.id))
        let onscreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
        XCTAssertTrue(onscreen.contains { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id },"Reveal must be visible in WindowServer, not just logically visible")
        panel.setPresented(false,animated: false)
        XCTAssertFalse(try XCTUnwrap(PrivateWindowAPI.shared.spaces(id)).contains(space.id))
    }
    @MainActor func testFullscreenSpaceCannotBeJoinedBeforeClassificationExceptForExplicitReveal() throws {
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else { throw XCTSkip("Requires a native display") }
        var joined: [UInt64] = []
        let panel = BarPanel(display: display,readPresentationSpace: { ActiveSpace(id: 42,kind: .fullscreen) },
                             attachFullscreenSpace: { _, space in joined.append(space) })
        defer { panel.stopPresentation() }
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenPrimary))
        XCTAssertFalse(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        panel.setPresented(true,animated: false)
        XCTAssertFalse(panel.isVisible,"A stale desktop render must not order the bar into native fullscreen")
        XCTAssertEqual(panel.spaceAttachmentRepairs,0)
        XCTAssertTrue(joined.isEmpty)
        panel.configureFullscreenAccess(true)
        panel.setPresented(true,animated: false)
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertEqual(joined,[42],"Explicit reveal must attach the panel to the destination, not just change its flags")
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllApplications))
        panel.setPresented(false,animated: false)
        XCTAssertFalse(panel.allowsFullscreenPresentation)
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenPrimary))
        XCTAssertFalse(panel.collectionBehavior.contains(.canJoinAllApplications))
        XCTAssertFalse(panel.collectionBehavior.contains(.canJoinAllSpaces))
    }
    @MainActor private func panel() throws -> BarPanel {
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else { throw XCTSkip("Requires a native display") }
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,"Reduce Motion disables transitions")
        return BarPanel(display: display)
    }

    @MainActor func testFullscreenEntryFadesInPlaceAndExitKeepsUpwardSlide() throws {
        let panel = try panel()
        defer { panel.stopPresentation() }
        panel.setPresented(true,animated: false)
        let frame = panel.shelfButton.frame
        let settled = expectation(description: "Fullscreen fade completes")
        panel.presentationSettled = { settled.fulfill() }
        panel.setPresented(false,fadeOut: true)
        let fade = try XCTUnwrap(panel.background.layer?.animation(forKey: "fullscreen-fade") as? CABasicAnimation)
        XCTAssertEqual(fade.keyPath,"opacity")
        XCTAssertEqual(fade.duration,0.12)
        XCTAssertNil(panel.background.layer?.animation(forKey: "fullscreen-swipe"))
        XCTAssertEqual(panel.background.layer?.transform.m42,0)
        XCTAssertEqual(panel.shelfButton.frame,frame)
        XCTAssertTrue(panel.isFadingFullscreen)
        CATransaction.flush()
        wait(for: [settled],timeout: 2)
        panel.presentationSettled = nil
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(panel.isFadingFullscreen)
        XCTAssertEqual(panel.hiddenProgress,1)
        XCTAssertEqual(panel.background.layer?.opacity,1)
        panel.setPresented(true)
        let reveal = try XCTUnwrap(panel.background.layer?.animation(forKey: "fullscreen-swipe") as? CAKeyframeAnimation)
        XCTAssertEqual(reveal.duration,0.13)
        XCTAssertEqual((reveal.values?.first as? NSNumber)?.doubleValue,-Double(panel.frame.height+6))
        XCTAssertEqual((reveal.values?.last as? NSNumber)?.doubleValue,0)
    }

    @MainActor func testFadeReversalCannotLaterHideTheRevealedBar() throws {
        let panel = try panel()
        defer { panel.stopPresentation() }
        panel.setPresented(true,animated: false)
        panel.setPresented(false,fadeOut: true)
        panel.setPresented(true)
        XCTAssertFalse(panel.isFadingFullscreen)
        XCTAssertTrue(panel.targetPresented)
        let settled = expectation(description: "Reversed reveal completes")
        panel.presentationSettled = { settled.fulfill() }
        CATransaction.flush()
        wait(for: [settled],timeout: 2)
        panel.presentationSettled = nil
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.hiddenProgress,0)
        XCTAssertEqual(panel.background.layer?.opacity,1)
        panel.setPresented(false)
        XCTAssertNotNil(panel.background.layer?.animation(forKey: "fullscreen-swipe"),"Ordinary auto-hide still slides")
        XCTAssertFalse(panel.isFadingFullscreen)
    }
}
