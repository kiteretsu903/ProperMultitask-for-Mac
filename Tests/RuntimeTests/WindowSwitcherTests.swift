import AppKit
import Carbon.HIToolbox
import XCTest
@testable import MacTaskbar
import TaskbarCore

final class WindowSwitcherTests: XCTestCase {
    func testCommandReleaseEscapeAndConsumedKeyPairs() {
        var keys = SwitcherKeys()
        func send(_ type: CGEventType, _ key: Int, _ flags: CGEventFlags, letter: Character? = nil,
                  repeating: Bool = false) -> (consume: Bool, command: SwitcherCommand?) {
            let event = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(key),keyDown:type == .keyDown)!
            event.flags = flags
            if let letter {
                var unit = String(letter).utf16.first!
                event.keyboardSetUnicodeString(stringLength:1,unicodeString:&unit)
            }
            if repeating { event.setIntegerValueField(.keyboardEventAutorepeat,value:1) }
            return keys.handle(type,event:event)
        }
        func press(_ key: Int, _ flags: CGEventFlags = .maskCommand) -> SwitcherCommand? {
            send(.keyDown,key,flags).command
        }
        func modifiers(_ flags: CGEventFlags) -> SwitcherCommand? {
            send(.flagsChanged,kVK_Command,flags).command
        }
        XCTAssertNil(press(kVK_Tab,.maskControl))
        XCTAssertFalse(send(.keyDown,kVK_ANSI_Q,.maskCommand).consume)
        XCTAssertEqual(press(kVK_Tab,[.maskCommand,.maskShift]),.step(-1))
        XCTAssertNil(modifiers(.maskCommand))
        XCTAssertEqual(press(kVK_RightArrow,[.maskAlternate,.maskCommand]),.group(1))
        XCTAssertEqual(press(kVK_ANSI_Grave),.within(1))
        XCTAssertEqual(modifiers(.maskShift),.commit)
        XCTAssertTrue(send(.keyUp,kVK_Tab,[]).consume)
        XCTAssertNil(modifiers([]))
        XCTAssertEqual(press(kVK_Tab),.step(1))
        XCTAssertEqual(press(kVK_Escape),.cancel)
        XCTAssertNil(modifiers([]))
        XCTAssertEqual(press(kVK_Tab),.step(1))
        // AZERTY places W and Q on the physical Z and A keys.
        XCTAssertEqual(send(.keyDown,kVK_ANSI_Z,.maskCommand,letter:"w").command,.close)
        XCTAssertTrue(send(.keyDown,kVK_ANSI_Z,.maskCommand,letter:"w",repeating:true).consume)
        XCTAssertNil(modifiers([]))
        XCTAssertEqual(press(kVK_Tab),.step(1))
        XCTAssertEqual(send(.keyDown,kVK_ANSI_A,.maskCommand,letter:"Q").command,.quit)
        XCTAssertEqual(press(kVK_Tab),.step(1))
        XCTAssertEqual(send(.keyDown,kVK_ANSI_Q,.maskCommand,letter:"a").command,.cancel)
        XCTAssertNil(modifiers([]))
    }

    private func item(_ id: UInt32, _ app: String) -> SwitcherItem {
        SwitcherItem(id:.window(.init(pid:1,launched:1,windowID:id)),bundle:app,appName:app,
                     title:String(id),size:CGSize(width:1280,height:800),status:nil)
    }

    func testFirstTargetPrecedesGroupingAndSubsequentTraversalUsesVisualOrder() throws {
        let a = item(1,"Browser"), b = item(2,"Editor"), c = item(3,"Browser"), d = item(4,"Editor")
        var session = try XCTUnwrap(SwitcherSession(recent:[a,b,c,d],current:a.id,direction:1,screen:CGSize(width:1440,height:900)))
        XCTAssertEqual(session.items.map(\.id),[a.id,c.id,b.id,d.id])
        XCTAssertEqual(session.items[session.selected].id,b.id)
        session.navigate(.within(1))
        XCTAssertEqual(session.items[session.selected].id,d.id)
        session.navigate(.group(1))
        XCTAssertEqual(session.items[session.selected].id,a.id)
        session.navigate(.step(-1))
        XCTAssertEqual(session.items[session.selected].id,d.id)
        session.navigate(.group(-1))
        XCTAssertEqual(session.items[session.selected].id,a.id)
        session.navigate(.arrow(dx:1,dy:0))
        XCTAssertEqual(session.items[session.selected].id,c.id)
    }

    func testOversizedGroupWrapsWithoutDroppingWindowsAndSupportsVerticalNavigation() throws {
        let items = (0..<40).map { item(UInt32($0),$0 < 36 ? "Editor" : "Browser") }
        var session = try XCTUnwrap(SwitcherSession(recent:items,current:nil,direction:1,screen:CGSize(width:1024,height:768)))
        let layout = session.layout
        XCTAssertGreaterThan(layout.document.height,layout.viewport.height)
        XCTAssertEqual(layout.plates.flatMap(\.range),Array(items.indices))
        let viewport = CGRect(origin:.zero,size:layout.viewport)
        for plate in layout.plates {
            if viewport.intersects(plate.frame) { XCTAssertTrue(viewport.contains(plate.frame)) }
            XCTAssertTrue(CGRect(origin:.zero,size:layout.document).contains(plate.frame))
            for index in plate.range {
                XCTAssertTrue(plate.frame.contains(layout.frames[index]))
                XCTAssertEqual(items[index].bundle,items[plate.range.lowerBound].bundle)
            }
        }
        session.navigate(.arrow(dx:0,dy:1))
        XCTAssertGreaterThan(layout.frames[session.selected].minY,layout.frames[0].minY)
        session.navigate(.arrow(dx:0,dy:-1))
        XCTAssertEqual(session.selected,0)
    }
}
