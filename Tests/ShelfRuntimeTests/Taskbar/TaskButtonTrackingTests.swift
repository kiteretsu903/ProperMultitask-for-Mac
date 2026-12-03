import AppKit
import XCTest
@testable import MacTaskbar
@testable import TaskbarCore

final class TaskButtonTrackingTests: XCTestCase {
    @MainActor private func withButton(reorderable: Bool = true,
                                      _ body: (NSPanel,TaskButton) throws -> Void) rethrows {
        _ = NSApplication.shared
        let panel = NSPanel(contentRect: NSRect(x: 40,y: 40,width: 160,height: 80),
                            styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        let button = TaskButton(); button.frame = NSRect(x: 0,y: 0,width: 100,height: 40)
        if reorderable { button.reorderItem = LayoutItem(app: "test.fixture",windows: ["1"]) }
        panel.contentView?.addSubview(button)
        defer {
            button.clicked = nil; button.reorderStarted = nil; button.reorderEnded = nil
            panel.orderOut(nil)
        }
        try body(panel,button)
    }

    @MainActor private func event(_ type: NSEvent.EventType, panel: NSPanel, x: CGFloat = 20,
                                 y: CGFloat = 20, count: Int = 1,
                                 modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type,location: NSPoint(x: x,y: y),modifierFlags: modifiers,
            timestamp: 0,windowNumber: panel.windowNumber,context: nil,eventNumber: 1,
            clickCount: count,pressure: type == .leftMouseUp ? 0 : 1)!
    }

    @MainActor private func press(_ button: TaskButton, panel: NSPanel, x: CGFloat = 20,
                                 count: Int = 1, modifiers: NSEvent.ModifierFlags = []) {
        // Bound a regression to the old synchronous tracking loop. It consumes
        // this release immediately; the event-driven path leaves it queued.
        let release = event(.leftMouseUp,panel: panel,x: x,count: count,modifiers: modifiers)
        NSApp.postEvent(release,atStart: true)
        button.mouseDown(with: event(.leftMouseDown,panel: panel,x: x,count: count,modifiers: modifiers))
        _ = NSApp.nextEvent(matching: .leftMouseUp,until: .distantPast,inMode: .eventTracking,dequeue: true)
    }

    @MainActor func testCapsuleAndUtilityPressReturnBeforeRelease() {
        for reorderable in [true,false] {
            withButton(reorderable: reorderable) { panel,button in
                panel.orderFrontRegardless()
                var activations = 0; button.clicked = { activations += 1 }
                let up = event(.leftMouseUp,panel: panel)
                DispatchQueue.global().asyncAfter(deadline: .now()+0.18) {
                    NSApplication.shared.postEvent(up,atStart: false)
                }
                let start = ProcessInfo.processInfo.systemUptime
                button.mouseDown(with: event(.leftMouseDown,panel: panel))
                XCTAssertLessThan(ProcessInfo.processInfo.systemUptime-start,0.06,
                                  "A held taskbar press must leave the main event loop available")
                XCTAssertEqual(activations,0)
                XCTAssertTrue(button.isHighlighted)
                button.mouseUp(with: up)
                XCTAssertEqual(activations,1)
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.22))
            }
        }
    }

    @MainActor func testSingleDoubleAndModifiedClicksActivateOnlyOnRelease() {
        withButton { panel,button in
            var activations = 0; button.clicked = { activations += 1 }
            for count in [1,2] {
                press(button,panel: panel,count: count,modifiers: [.option,.shift])
                XCTAssertEqual(activations,count-1)
                button.mouseDragged(with: event(.leftMouseDragged,panel: panel,x: 22,modifiers: [.option,.shift]))
                XCTAssertNil(button.draggedItem,"Movement below five points remains a click")
                button.mouseUp(with: event(.leftMouseUp,panel: panel,x: 22,count: count,modifiers: [.option,.shift]))
                button.mouseUp(with: event(.leftMouseUp,panel: panel,x: 22,count: count))
                XCTAssertEqual(activations,count)
                XCTAssertFalse(button.isHighlighted)
            }
            button.performClick(nil)
            XCTAssertEqual(activations,3,"Accessibility and keyboard activation still use the button action")
        }
    }

    @MainActor func testReleaseOutsideCancelsAndSubthresholdReturnCanActivate() {
        for reorderable in [true,false] {
            withButton(reorderable:reorderable) { panel,button in
                let outside: CGFloat = reorderable ? 102 : 140
                var activations = 0; button.clicked = { activations += 1 }
                press(button,panel: panel,x: 99)
                button.mouseDragged(with: event(.leftMouseDragged,panel: panel,x: outside))
                XCTAssertFalse(button.isHighlighted)
                button.mouseUp(with: event(.leftMouseUp,panel: panel,x: outside))
                XCTAssertEqual(activations,0)
                press(button,panel: panel,x: 99)
                button.mouseDragged(with: event(.leftMouseDragged,panel: panel,x: outside))
                button.mouseDragged(with: event(.leftMouseDragged,panel: panel,x: 98))
                XCTAssertTrue(button.isHighlighted)
                button.mouseUp(with: event(.leftMouseUp,panel: panel,x: 98))
                button.mouseUp(with: event(.leftMouseUp,panel: panel,x: 98))
                XCTAssertEqual(activations,1)
            }
        }
    }

    @MainActor func testFivePointDragConsumesClickAndBalancesInterruptedReorder() {
        withButton { panel,button in
            var activations = 0, starts = 0, ends = 0
            button.clicked = { activations += 1 }
            let item = button.reorderItem
            button.reorderStarted = {
                starts += 1
                XCTAssertEqual(button.draggedItem,item)
                // The native source can be removed by a synchronous callback.
                // Interrupt before creating an actual desktop drag session.
                button.removeFromSuperview()
            }
            button.reorderEnded = { ends += 1 }
            press(button,panel: panel)
            button.mouseDragged(with: event(.leftMouseDragged,panel: panel,x: 22,y: 22))
            XCTAssertEqual(starts,0)
            button.mouseDragged(with: event(.leftMouseDragged,panel: panel,x: 23,y: 24,modifiers: .option))
            XCTAssertEqual(starts,1); XCTAssertEqual(ends,1)
            XCTAssertNil(button.draggedItem); XCTAssertFalse(button.isHighlighted)
            panel.contentView?.addSubview(button)
            button.mouseUp(with: event(.leftMouseUp,panel: panel))
            button.mouseDragged(with: event(.leftMouseDragged,panel: panel,x: 30))
            XCTAssertEqual(activations,0); XCTAssertEqual(starts,1); XCTAssertEqual(ends,1)
        }
    }

    @MainActor func testInventoryReplacementAndDetachmentCancelPendingActivation() {
        withButton { panel,button in
            var activations = 0; button.clicked = { activations += 1 }
            button.isEnabled = false
            press(button,panel: panel)
            button.mouseUp(with: event(.leftMouseUp,panel: panel))
            XCTAssertEqual(activations,0)
            button.isEnabled = true
            press(button,panel: panel)
            button.reorderItem = LayoutItem(app: "test.fixture",windows: ["2"])
            XCTAssertFalse(button.isHighlighted)
            button.mouseUp(with: event(.leftMouseUp,panel: panel))
            XCTAssertEqual(activations,0,"A held press cannot activate a replacement inventory target")
            press(button,panel: panel)
            button.removeFromSuperview(); panel.contentView?.addSubview(button)
            button.mouseUp(with: event(.leftMouseUp,panel: panel))
            XCTAssertEqual(activations,0)
            press(button,panel: panel)
            button.isEnabled = false
            button.mouseUp(with: event(.leftMouseUp,panel: panel))
            XCTAssertEqual(activations,0); XCTAssertFalse(button.isHighlighted)
        }
    }
}
