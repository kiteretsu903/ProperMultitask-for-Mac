import XCTest
import AppKit
@testable import MacTaskbar

final class CenteredRelocationTests: XCTestCase {
    @MainActor private func panel() throws -> BarPanel {
        _ = NSApplication.shared
        guard let display = DisplayState.read().first else {
            throw XCTSkip("Native relocation tests require display access")
        }
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,"System Reduce Motion disables relocation")
        return BarPanel(display: display)
    }

    @MainActor private func button(_ id: String, x: CGFloat, panel: BarPanel) -> TaskButton {
        let button = TaskButton()
        button.setAccessibilityIdentifier(id)
        button.frame = NSRect(x: x,y: 3,width: 120,height: 32)
        panel.background.controls.addSubview(button)
        return button
    }

    @MainActor private func translation(_ button: TaskButton) throws -> CGFloat {
        let motion = try XCTUnwrap(button.layer?.animation(forKey: "reorder-settle") as? CABasicAnimation)
        XCTAssertEqual(motion.duration,0.25)
        return try XCTUnwrap(motion.fromValue as? NSValue).caTransform3DValue.m41
    }

    @MainActor func testReplacingEveryWindowMovesIncomingGroupWithLaunchpad() throws {
        let panel = try panel()
        defer { panel.stopPresentation() }
        for displacement: CGFloat in [-180,180] {
            panel.shelfButton.frame = NSRect(x: 400,y: 3,width: 32,height: 32)
            let old = panel.shelfButton.frame.offsetBy(dx: displacement,dy: 0)
            let positions = [panel.shelfButton.accessibilityIdentifier(): BarPanel.LayoutPosition(target: old,visible: old)]
            panel.buttons.forEach { $0.removeFromSuperview() }
            panel.buttons = [button("incoming-1",x: 440,panel: panel),button("incoming-2",x: 565,panel: panel)]
            panel.animateCenteredLayout(from: positions)
            for control in [panel.shelfButton]+panel.buttons {
                XCTAssertEqual(try translation(control),displacement,accuracy: 0.01)
            }
            XCTAssertNil(panel.rescue.layer?.animation(forKey: "reorder-settle"))
        }
    }

    @MainActor func testIncomingAndSurvivingWindowsRetargetFromVisiblePositions() throws {
        let panel = try panel()
        defer { panel.stopPresentation() }
        panel.shelfButton.frame = NSRect(x: 300,y: 3,width: 32,height: 32)
        let survivor = button("survivor",x: 340,panel: panel)
        let incoming = button("incoming",x: 465,panel: panel)
        panel.buttons = [survivor,incoming]
        let positions = [
            panel.shelfButton.accessibilityIdentifier(): BarPanel.LayoutPosition(
                target: panel.shelfButton.frame.offsetBy(dx: 120,dy: 0),
                visible: panel.shelfButton.frame.offsetBy(dx: 65,dy: 0)),
            "survivor": BarPanel.LayoutPosition(target: survivor.frame.offsetBy(dx: 80,dy: 0),
                                                visible: survivor.frame.offsetBy(dx: 35,dy: 0))
        ]
        panel.animateCenteredLayout(from: positions)
        XCTAssertEqual(try translation(panel.shelfButton),65,accuracy: 0.01)
        XCTAssertEqual(try translation(incoming),65,accuracy: 0.01)
        XCTAssertEqual(try translation(survivor),35,accuracy: 0.01)
        // A routine scan with unchanged destinations must preserve the current glide.
        panel.animateCenteredLayout(from: panel.layoutPositions())
        XCTAssertEqual(try translation(incoming),65,accuracy: 0.01)
        XCTAssertEqual(try translation(survivor),35,accuracy: 0.01)
    }

    @MainActor func testDesktopPreparationCancelsHorizontalMotionWithoutFade() throws {
        let panel = try panel()
        defer { panel.stopPresentation() }
        panel.shelfButton.frame = NSRect(x: 400,y: 3,width: 32,height: 32)
        panel.buttons = [button("incoming",x: 440,panel: panel)]
        let old = panel.shelfButton.frame.offsetBy(dx: 100,dy: 0)
        panel.animateCenteredLayout(from: [panel.shelfButton.accessibilityIdentifier(): .init(target: old,visible: old)])
        panel.prepareDesktopChange()
        XCTAssertTrue(panel.desktopArrivalPending)
        XCTAssertFalse(panel.isSettlingLayout)
        XCTAssertEqual(panel.alphaValue,0)
        for button in [panel.shelfButton]+panel.buttons {
            XCTAssertNil(button.layer?.animation(forKey: "reorder-settle"))
        }
        panel.stopPresentation()
        XCTAssertFalse(panel.desktopArrivalPending)
        XCTAssertNil(panel.background.layer?.animation(forKey: "desktop-arrival"))
    }

    @MainActor func testEqualWidthDesktopReplacementNeedsNoRelocation() throws {
        let panel = try panel()
        defer { panel.stopPresentation() }
        panel.shelfButton.frame = NSRect(x: 400,y: 3,width: 32,height: 32)
        let positions = panel.layoutPositions()
        panel.buttons = [button("incoming",x: 440,panel: panel)]
        panel.animateCenteredLayout(from: positions)
        XCTAssertNil(panel.buttons[0].layer?.animation(forKey: "reorder-settle"))
        XCTAssertFalse(panel.isSettlingLayout)
    }

}
