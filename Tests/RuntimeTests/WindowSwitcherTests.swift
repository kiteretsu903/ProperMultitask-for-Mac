import AppKit
import Carbon.HIToolbox
import SwiftUI
import XCTest
@testable import ProperMultitask
import TaskbarCore

extension KeyboardLayout {
    static func profile(forInputSourceID identifier: String) -> KeyboardLayoutProfile? {
        let filter = [kTISPropertyInputSourceID as String: identifier] as CFDictionary
        let sources = TISCreateInputSourceList(filter, true).takeRetainedValue() as! [TISInputSource]
        return sources.first.flatMap { profile(from: $0) }
    }
}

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

    func testOptionTabAndCustomShortcutsLeaveNativeCommandTabUntouchedAndMapHeldModifiers() {
        func send(_ keys: inout SwitcherKeys, _ type: CGEventType, _ key: Int, _ flags: CGEventFlags,
                  letter: Character? = nil, repeating: Bool = false) -> (consume: Bool, command: SwitcherCommand?) {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: type == .keyDown)!
            event.flags = flags
            if let letter {
                var unit = String(letter).utf16.first!
                event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
            }
            if repeating { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
            return keys.handle(type, event: event)
        }

        // 1. ⌥Tab preset leaves native ⌘Tab / ⇧⌘Tab untouched and maps group to ⌥⌘←/→, in-session keys to ⌥.
        var optionKeys = SwitcherKeys(shortcut: .optionTabSwitcher)
        XCTAssertFalse(send(&optionKeys, .keyDown, kVK_Tab, .maskCommand).consume)
        XCTAssertNil(send(&optionKeys, .keyDown, kVK_Tab, [.maskCommand, .maskShift]).command)
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_Tab, .maskAlternate).command, .step(1))
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_Tab, [.maskAlternate, .maskShift]).command, .step(-1))
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_LeftArrow, [.maskAlternate, .maskCommand]).command, .group(-1))
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_RightArrow, [.maskAlternate, .maskCommand]).command, .group(1))
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_UpArrow, .maskAlternate).command, .arrow(dx: 0, dy: -1))
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_ANSI_Grave, .maskAlternate).command, .within(1))
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_ANSI_Grave, [.maskAlternate, .maskShift]).command, .within(-1))
        XCTAssertEqual(send(&optionKeys, .flagsChanged, kVK_Option, []).command, .commit)
        XCTAssertTrue(send(&optionKeys, .keyUp, kVK_Tab, []).consume)

        // Option-composed Unicode characters (∑ for ⌥W, œ for ⌥Q) resolve close/quit via layout keyCodes;
        // unrelated keys never close/quit even if transformed Unicode produces "w" or "q".
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_Tab, .maskAlternate).command, .step(1))
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_ANSI_W, .maskAlternate, letter: "∑").command, .close)
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_Tab, .maskAlternate).command, .step(1))
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_ANSI_Q, .maskAlternate, letter: "œ").command, .quit)
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_Tab, .maskAlternate).command, .step(1))
        let transformedW = send(&optionKeys, .keyDown, kVK_ANSI_A, .maskAlternate, letter: "w")
        XCTAssertFalse(transformedW.consume)
        XCTAssertEqual(transformedW.command, .cancel)
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_Tab, .maskAlternate).command, .step(1))
        let transformedQ = send(&optionKeys, .keyDown, kVK_ANSI_S, .maskAlternate, letter: "q")
        XCTAssertFalse(transformedQ.consume)
        XCTAssertEqual(transformedQ.command, .cancel)

        // Updating layout action key codes mid-session preserves active state, consumed keyUps, and modifier commit.
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_Tab, .maskAlternate).command, .step(1))
        optionKeys.updateActionKeyCodes(close: kVK_ANSI_Z, quit: kVK_ANSI_A)
        XCTAssertTrue(optionKeys.active)
        XCTAssertTrue(send(&optionKeys, .keyUp, kVK_Tab, .maskAlternate).consume)
        XCTAssertEqual(send(&optionKeys, .flagsChanged, kVK_Option, []).command, .commit)
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_Tab, .maskAlternate).command, .step(1))
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_ANSI_Z, .maskAlternate, letter: "∑").command, .close)
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_Tab, .maskAlternate).command, .step(1))
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_ANSI_A, .maskAlternate, letter: "œ").command, .quit)
        XCTAssertEqual(send(&optionKeys, .keyDown, kVK_Tab, .maskAlternate).command, .step(1))
        let oldPhysicalW = send(&optionKeys, .keyDown, kVK_ANSI_W, .maskAlternate, letter: "w")
        XCTAssertFalse(oldPhysicalW.consume)
        XCTAssertEqual(oldPhysicalW.command, .cancel)

        // 2. Multi-modifier custom shortcut (⌃⌥Space) requires both held modifiers, maps group to ⌃⌥⌘←/→, commits when either releases.
        let ctrlOptSpace = KeyCombo(keyCode: UInt32(kVK_Space), modifiers: KeyCombo.controlBit | KeyCombo.optionBit, keyName: "Space")
        var customKeys = SwitcherKeys(shortcut: ctrlOptSpace)
        XCTAssertFalse(send(&customKeys, .keyDown, kVK_Tab, .maskCommand).consume)
        XCTAssertFalse(send(&customKeys, .keyDown, kVK_Tab, .maskAlternate).consume)
        XCTAssertEqual(send(&customKeys, .keyDown, kVK_Space, [.maskControl, .maskAlternate]).command, .step(1))
        XCTAssertEqual(send(&customKeys, .keyDown, kVK_Space, [.maskControl, .maskAlternate, .maskShift]).command, .step(-1))
        XCTAssertEqual(send(&customKeys, .keyDown, kVK_RightArrow, [.maskControl, .maskAlternate, .maskCommand]).command, .group(1))
        XCTAssertEqual(send(&customKeys, .keyDown, kVK_DownArrow, [.maskControl, .maskAlternate]).command, .arrow(dx: 0, dy: 1))
        XCTAssertEqual(send(&customKeys, .flagsChanged, kVK_Option, .maskControl).command, .commit)
        // Session reset preserves configured shortcut.
        XCTAssertEqual(send(&customKeys, .keyDown, kVK_Space, [.maskControl, .maskAlternate]).command, .step(1))
        customKeys.resetSession()
        XCTAssertFalse(customKeys.active)
        XCTAssertEqual(send(&customKeys, .keyDown, kVK_Space, [.maskControl, .maskAlternate]).command, .step(1))
        XCTAssertEqual(send(&customKeys, .keyDown, kVK_Escape, [.maskControl, .maskAlternate]).command, .cancel)

        // 3. All three modifiers (⌃⌥⌘Space) maps group Left/Right to ⌃⌥⇧⌘←/→.
        let allThree = KeyCombo(keyCode: UInt32(kVK_Space), modifiers: KeyCombo.requiredModifierMask, keyName: "Space")
        var threeKeys = SwitcherKeys(shortcut: allThree)
        XCTAssertEqual(send(&threeKeys, .keyDown, kVK_Space, [.maskControl, .maskAlternate, .maskCommand]).command, .step(1))
        XCTAssertEqual(send(&threeKeys, .keyDown, kVK_LeftArrow, [.maskControl, .maskAlternate, .maskCommand, .maskShift]).command, .group(-1))
        XCTAssertEqual(send(&threeKeys, .keyDown, kVK_LeftArrow, [.maskControl, .maskAlternate, .maskCommand]).command, .arrow(dx: -1, dy: 0))
    }

    @MainActor func testWindowSwitcherRecorderValidationAndCancel() throws {
        _ = NSApplication.shared
        let win = SettingsNSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        let recorder = ShortcutRecordingControl(frame: NSRect(x: 10, y: 10, width: 180, height: 26))
        recorder.synchronize(value: nil, label: "Window Switcher", identifier: "test-switcher-recorder", enabled: true, keyboardLayout: KeyboardLayout.current(), mode: .windowSwitcher)
        var recorded: [KeyCombo?] = []
        var recordingStates: [Bool] = []
        recorder.onChange = { recorded.append($0) }
        recorder.onRecordingChanged = { recordingStates.append($0) }
        win.contentView?.addSubview(recorder)
        win.makeKeyAndOrderFront(nil)
        defer { win.orderOut(nil) }

        func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags, _ chars: String = "") throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
        }

        recorder.beginRecording()
        XCTAssertTrue(recorder.recording)
        // Reject bare F4, Shift+Option+Tab, Option+Esc, Option+Left, Command+A while staying in recording state.
        for invalid in [
            try key(118, []),
            try key(48, [.option, .shift]),
            try key(53, [.option]),
            try key(123, [.option]),
            try key(0, [.command], "a"),
        ] {
            XCTAssertTrue(win.performKeyEquivalent(with: invalid))
            XCTAssertTrue(recorder.recording)
            XCTAssertTrue(recorded.isEmpty)
        }
        // Bare Esc cancels cleanly.
        XCTAssertTrue(win.performKeyEquivalent(with: try key(53, [])))
        XCTAssertFalse(recorder.recording)
        XCTAssertTrue(recorded.isEmpty)
        XCTAssertEqual(recordingStates, [true, false])

        // Valid custom shortcut records and normalizes Tab.
        recorder.beginRecording()
        XCTAssertTrue(win.performKeyEquivalent(with: try key(48, [.control])))
        XCTAssertFalse(recorder.recording)
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first??.keyCode, 48)
        XCTAssertEqual(recorded.first??.modifiers, KeyCombo.controlBit)
        XCTAssertEqual(recorded.first??.keyName, "Tab")
    }

    @MainActor func testRealMacOSKeyboardLayoutsSwitcherConflictsPrecedenceAndPersistence() throws {
        _ = NSApplication.shared
        let us = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.US"))
        let french = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.French"))
        let german = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.German"))
        let dvorak = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.Dvorak"))
        let dvorakQwerty = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.DVORAK-QWERTYCMD"))
        let russian = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.Russian"))

        // Verify real macOS UCKeyTranslate output without mutating active system input sources.
        XCTAssertEqual(us.character(forKeyCode: 0, commandModifier: false), "a")
        XCTAssertEqual(french.character(forKeyCode: 0, commandModifier: false), "q")
        XCTAssertEqual(french.character(forKeyCode: 6, commandModifier: false), "w")
        XCTAssertEqual(german.character(forKeyCode: 16, commandModifier: false), "z")
        XCTAssertEqual(german.character(forKeyCode: 6, commandModifier: false), "y")
        XCTAssertEqual(dvorak.character(forKeyCode: 13, commandModifier: true), ",")
        XCTAssertEqual(dvorakQwerty.character(forKeyCode: 13, commandModifier: false), ",")
        XCTAssertEqual(dvorakQwerty.character(forKeyCode: 13, commandModifier: true), "w")
        XCTAssertEqual(russian.character(forKeyCode: 0, commandModifier: false), "ф")
        XCTAssertEqual(russian.character(forKeyCode: 0, commandModifier: true), "a")

        // Record US Option+A in ShortcutRecordingControl, then verify French AZERTY rejects Option+Q (keyCode 0)
        // and accepts Option+A (keyCode 12) using the live layout.
        let win = SettingsNSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        let recorder = ShortcutRecordingControl(frame: NSRect(x: 10, y: 10, width: 180, height: 26))
        recorder.synchronize(value: nil, label: "Window Switcher", identifier: "test-layout-recorder", enabled: true, keyboardLayout: us, mode: .windowSwitcher)
        var recorded: KeyCombo?
        recorder.onChange = { recorded = $0 }
        win.contentView?.addSubview(recorder)
        win.makeKeyAndOrderFront(nil)
        defer { win.orderOut(nil) }

        func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
        }

        recorder.beginRecording()
        XCTAssertTrue(win.performKeyEquivalent(with: try key(0, [.option])))
        let optA = try XCTUnwrap(recorded)
        XCTAssertEqual(optA, KeyCombo(keyCode: 0, modifiers: KeyCombo.optionBit, keyName: "A"))

        recorded = nil
        recorder.synchronize(value: optA, label: "Window Switcher", identifier: "test-layout-recorder", enabled: true, keyboardLayout: french, mode: .windowSwitcher)
        recorder.beginRecording()
        // On French AZERTY, keyCode 0 is Q (switcher quit) and keyCode 6 is W (switcher close) -> rejected.
        XCTAssertTrue(win.performKeyEquivalent(with: try key(0, [.option])))
        XCTAssertTrue(win.performKeyEquivalent(with: try key(6, [.option])))
        XCTAssertTrue(recorder.recording && recorded == nil)
        // On French AZERTY, keyCode 12 is A -> accepted.
        XCTAssertTrue(win.performKeyEquivalent(with: try key(12, [.option])))
        XCTAssertFalse(recorder.recording)
        XCTAssertEqual(recorded?.keyCode, 12)
        XCTAssertEqual(recorded?.keyName, "A")

        // When US Option+A becomes Option+Q on AZERTY, trigger stays usable and takes precedence over Quit,
        // while Close (AZERTY W = keyCode 6) continues working.
        let frenchActions = french.switcherActionKeyCodes(for: optA)
        XCTAssertEqual(frenchActions.close, UInt32(kVK_ANSI_Z))
        XCTAssertEqual(frenchActions.quit, UInt32(kVK_ANSI_A))
        var keys = SwitcherKeys(shortcut: optA, closeKeyCode: Int(frenchActions.close), quitKeyCode: Int(frenchActions.quit))
        func send(_ type: CGEventType, _ code: Int, _ flags: CGEventFlags, letter: Character? = nil) -> (consume: Bool, command: SwitcherCommand?) {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: type == .keyDown)!
            event.flags = flags
            if let letter {
                var unit = String(letter).utf16.first!
                event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
            }
            return keys.handle(type, event: event)
        }
        XCTAssertEqual(send(.keyDown, kVK_ANSI_A, .maskAlternate).command, .step(1))
        XCTAssertEqual(send(.keyDown, kVK_ANSI_A, .maskAlternate).command, .step(1))
        XCTAssertEqual(send(.keyDown, kVK_ANSI_A, [.maskAlternate, .maskShift]).command, .step(-1))
        XCTAssertEqual(send(.keyDown, kVK_ANSI_Z, .maskAlternate).command, .close)

        // End-to-end persistence, SettingsPanelModel conflict warnings, and auto-clear without rewriting UserDefaults.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("switcher-layout-" + UUID().uuidString)
        let suite = "app.propermultitask.switcher.layout." + UUID().uuidString
        let controller = TaskbarController(stateDirectory: dir, settingsSuite: suite)
        defer {
            controller.shelf.dismiss(.hostShutdown)
            controller.stopOpeningInputs(); controller.stopInventoryRefresh(); controller.workArea.stop()
            controller.panels.values.forEach { $0.stopPresentation() }; controller.panels.removeAll()
            controller.desktopPanelCache.removeAll()
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        controller.service.onlyPID = -1
        controller.settings.taskbarEnabled = false
        controller.settings.appPanelEnabled = false
        controller.settings.windowGesturesEnabled = false
        controller.settings.windowSwitcherEnabled = true
        var sc = controller.settings.shortcutSettings
        XCTAssertTrue(sc.setSwitcherShortcut(optA))
        controller.settings.shortcutSettings = sc
        controller.start(launchedAtLogin: true)

        let model = SettingsPanelModel(settings: controller.settings, controller: controller)
        controller.updateKeyboardLayout(us)
        XCTAssertNil(model.windowSwitcherLayoutConflict)
        XCTAssertFalse(model.sidebarWarning(for: .switcher))

        controller.updateKeyboardLayout(french)
        XCTAssertEqual(model.windowSwitcherLayoutConflict, .unavailableAction(.quitApp))
        XCTAssertTrue(model.sidebarWarning(for: .switcher))
        XCTAssertEqual(model.keyboardLayout.switcherTitle(for: controller.settings.shortcutSettings.switcherShortcut), "⌥Q")
        // Persisted user preference must not be rewritten or cleared.
        XCTAssertEqual(Settings(suite: suite).shortcutSettings.switcherShortcut, optA)

        // Switching back to US clears conflict automatically.
        controller.updateKeyboardLayout(us)
        XCTAssertNil(model.windowSwitcherLayoutConflict)
        XCTAssertFalse(model.sidebarWarning(for: .switcher))
        XCTAssertEqual(model.keyboardLayout.switcherTitle(for: controller.settings.shortcutSettings.switcherShortcut), "⌥A")

        // On Turkish F – Legacy, W shares the physical key for cycling within a group.
        let turkish = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.Turkish"))
        for shortcut in [KeyCombo.commandTabSwitcher, .optionTabSwitcher] {
            XCTAssertEqual(turkish.windowSwitcherValidation(for: shortcut), .valid)
            XCTAssertTrue(sc.setSwitcherShortcut(shortcut))
            controller.settings.shortcutSettings = sc
            controller.updateKeyboardLayout(turkish)
            XCTAssertNil(model.windowSwitcherLayoutConflict)
            XCTAssertEqual(model.windowSwitcherCycleConflict, .closeWindow)
            XCTAssertTrue(model.sidebarWarning(for: .switcher))
            XCTAssertTrue(model.sidebarWarning(for: .shortcuts))
            let actions = turkish.switcherActionKeyCodes(for: shortcut)
            keys = SwitcherKeys(shortcut: shortcut, closeKeyCode: Int(actions.close), quitKeyCode: Int(actions.quit))
            let flags = CGEventFlags(rawValue: shortcut.modifiers)
            XCTAssertEqual(send(.keyDown, kVK_Tab, flags).command, .step(1))
            XCTAssertEqual(send(.keyDown, Int(actions.close), flags, letter: "w").command, .within(1))
            XCTAssertEqual(send(.keyDown, Int(actions.quit), flags, letter: "q").command, .quit)
            controller.updateKeyboardLayout(us)
            XCTAssertNil(model.windowSwitcherCycleConflict)
            XCTAssertFalse(model.sidebarWarning(for: .switcher))
            XCTAssertEqual(Settings(suite: suite).shortcutSettings.switcherShortcut, shortcut)
        }

        // US Cmd+Y becoming German Cmd+Z reports reservedBySystem and clears when disabled or switched back.
        let cmdY = KeyCombo(keyCode: 16, modifiers: KeyCombo.commandBit, keyName: "Y")
        XCTAssertTrue(sc.setSwitcherShortcut(cmdY))
        controller.settings.shortcutSettings = sc
        controller.updateKeyboardLayout(german)
        XCTAssertEqual(model.windowSwitcherLayoutConflict, .reservedBySystem)
        XCTAssertEqual(Settings(suite: suite).shortcutSettings.switcherShortcut, cmdY)
        controller.settings.windowSwitcherEnabled = false
        model.refresh()
        XCTAssertNil(model.windowSwitcherLayoutConflict)
        XCTAssertFalse(model.sidebarWarning(for: .switcher))
    }

    private func item(_ id: UInt32, _ app: String, canPreview: Bool = true) -> SwitcherItem {
        SwitcherItem(id:.window(.init(pid:1,launched:1,windowID:id)),bundle:app,appName:app,
                     title:String(id),size:CGSize(width:1280,height:800),statuses:[],canPreview:canPreview)
    }

    func testFirstTargetPrecedesGroupingAndSubsequentTraversalUsesVisualOrder() throws {
        let a = item(1,"Browser"), b = item(2,"Editor"), c = item(3,"Browser"), d = item(4,"Editor")
        var session = try XCTUnwrap(SwitcherSession(recent:[a,b,c,d],current:a.id,direction:1,screen:CGSize(width:1440,height:900),previewHeight:Settings.defaultSwitcherHeight))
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

    @MainActor func testWindowCardsAndApplicationFooterFollowVisualOrder() throws {
        let app = SwitcherItem(id:.application(.current),bundle:"Recorder",appName:"Screenflick",
            title:"Screenflick",size:CGSize(width:1,height:1),statuses:[],canPreview:false)
        let recent = [item(1,"A"),app,item(2,"A"),item(3,"B"),item(4,"B"),item(5,"C"),item(6,"D")]
        var session = try XCTUnwrap(SwitcherSession(recent:recent,current:recent[0].id,direction:1,
            screen:CGSize(width:1440,height:903),previewHeight:170))
        let layout = session.layout
        XCTAssertEqual(session.items[session.selected].id,app.id)
        XCTAssertEqual(layout.plates.last?.kind,.application)
        let footer = try XCTUnwrap(layout.frames.last)
        XCTAssertEqual(footer.midX,layout.document.width/2,accuracy:0.5)
        XCTAssertLessThan(footer.height,layout.frames[0].height)
        XCTAssertGreaterThan(footer.minY,layout.frames[5].maxY)
        let rows = Dictionary(grouping:layout.plates.dropLast(),by:{ $0.frame.minY })
        XCTAssertEqual(rows.count,2)
        XCTAssertEqual(rows[0]?.count,4)
        for row in rows.values {
            XCTAssertEqual(row.first!.frame.minX,layout.document.width-row.last!.frame.maxX,accuracy:1)
        }
        XCTAssertEqual(Set(session.items.map(\.id)),Set(recent.map(\.id)))
        for i in session.items.indices {
            session.navigate(.step(1))
            XCTAssertEqual(session.selected,i)
        }
        session.navigate(.arrow(dx:0,dy:-1))
        XCTAssertTrue((3...5).contains(session.selected))
        session.navigate(.arrow(dx:0,dy:1))
        XCTAssertEqual(session.items[session.selected].id,app.id)
        session.navigate(.group(1))
        XCTAssertEqual(session.selected,0)
        session.navigate(.within(1))
        XCTAssertEqual(session.items[session.selected].id,recent[2].id)
    }

    @MainActor func testFooterWrapsWithoutPreviewRowsAndKeepsUnavailableWindowsInGrid() {
        let apps = (1...12).map { i in
            SwitcherItem(id:.application(.current),bundle:"app\(i)",appName:"Application \(i)",
                title:"",size:CGSize(width:1,height:1),statuses:["Hidden"],canPreview:false)
        }
        let screen = CGSize(width:640,height:480)
        let footer = SwitcherLayout(items:apps,screen:screen,previewHeight:170)
        XCTAssertEqual(footer.frames.count,apps.count)
        XCTAssertEqual(footer.frames[0].minY,0)
        XCTAssertGreaterThan(footer.frames.last!.minY,0)
        for i in apps.indices {
            XCTAssertTrue(CGRect(origin:.zero,size:footer.document).contains(footer.frames[i]))
            XCTAssertFalse(footer.frames[..<i].contains { $0.intersects(footer.frames[i]) })
        }
        let mixed = SwitcherLayout(items:apps+[item(1,"Terminal",canPreview:false)],screen:screen,previewHeight:170)
        XCTAssertEqual(mixed.plates[0].kind,.grid)
        XCTAssertTrue(mixed.plates.dropFirst().allSatisfy { $0.kind == .application })
        XCTAssertGreaterThan(mixed.frames[1].minY,mixed.plates[0].frame.maxY)
    }

    func testSplitGroupSharesAvailableRowWithoutSeparatingSegments() {
        let items = [item(1,"Browser")] + (2...12).map { item(UInt32($0),"Terminal",canPreview:false) }
        let wide = SwitcherLayout(items:items,screen:CGSize(width:1440,height:600),previewHeight:170)
        XCTAssertEqual(wide.viewport.height,wide.document.height)
        XCTAssertEqual(wide.plate(for:0).minY,wide.plate(for:1).minY)
        XCTAssertLessThan(wide.plate(for:0).maxX,wide.plate(for:1).minX)
        XCTAssertGreaterThan(wide.plate(for:11).minY,wide.plate(for:1).minY)
        XCTAssertEqual(wide.items.map(\.id),items.map(\.id))
        let narrow = SwitcherLayout(items:items,screen:CGSize(width:640,height:600),previewHeight:170)
        XCTAssertGreaterThan(narrow.plate(for:1).minY,narrow.plate(for:0).minY)
        XCTAssertLessThanOrEqual(narrow.document.width,640)
    }

    @MainActor func testWindowlessInstanceIsItsOwnNavigationGroup() throws {
        let app = SwitcherItem(id:.application(.current),bundle:"A",appName:"A",title:"A",
            size:CGSize(width:1,height:1),statuses:[],canPreview:false)
        let a = item(1,"A"), second = item(2,"A"), b = item(3,"B")
        var session = try XCTUnwrap(SwitcherSession(recent:[a,app,b,second],current:a.id,direction:1,
            screen:CGSize(width:1440,height:900),previewHeight:170))
        XCTAssertEqual(session.items.map(\.id),[a.id,second.id,b.id,app.id])
        XCTAssertEqual(session.items[session.selected].id,app.id)
        session.navigate(.within(1))
        XCTAssertEqual(session.items[session.selected].id,app.id)
        for expected in [a,b,app] {
            session.navigate(.group(1))
            XCTAssertEqual(session.items[session.selected].id,expected.id)
        }
        session.navigate(.group(-1))
        XCTAssertEqual(session.items[session.selected].id,b.id)
        session.navigate(.group(-1))
        session.navigate(.within(-1))
        XCTAssertEqual(session.items[session.selected].id,second.id)
        session.navigate(.group(-1))
        XCTAssertEqual(session.items[session.selected].id,app.id)
    }

    func testWindowsFillRowBeforeWrappingInsideNextApp() throws {
        let recent = (1...6).map { item(UInt32($0),$0 < 4 ? "A" : "B") }
        var session = try XCTUnwrap(SwitcherSession(recent:recent,current:recent[0].id,direction:1,
            screen:CGSize(width:1440,height:900),previewHeight:170))
        let frames = session.layout.frames
        XCTAssertEqual(frames[3].minY,frames[0].minY)
        let across = frames[1].minX-frames[0].maxX
        XCTAssertGreaterThan(across,0)
        XCTAssertGreaterThan(frames[4].minY-frames[3].maxY,across)
        XCTAssertEqual(frames[5].maxY,session.layout.document.height)
        XCTAssertEqual(session.items.map(\.id),recent.map(\.id))
        session.navigate(.group(1))
        XCTAssertEqual(session.selected,3)
        session.navigate(.within(1))
        XCTAssertEqual(session.selected,4)
        session.navigate(.group(1))
        XCTAssertEqual(session.selected,0)
    }

    @MainActor func testSettingsSamplesTrackPreviewHeightPointForPoint() {
        let style = TaskbarStyle()
        func switcher(_ height: CGFloat) -> CGFloat {
            NSHostingView(rootView: SwitcherSizeSample(height: height, style: style)).fittingSize.height
        }
        func hover(_ height: CGFloat) -> CGFloat {
            NSHostingView(rootView: HoverSample(height: height, style: style, delay: 100)).fittingSize.height
        }
        XCTAssertEqual(switcher(270) - switcher(170), 100, accuracy: 0.5)
        XCTAssertEqual(hover(320) - hover(120), 200, accuracy: 0.5)
    }

    func testShowDelayPersistsIndependentlyOfHoverAndSize() {
        let suite = "app.propermultitask.delay." + UUID().uuidString
        let settings = Settings(suite:suite)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        XCTAssertEqual(settings.hoverDelay, 100)
        settings.hoverDelay = 320
        settings.switcherPreviewHeight = 171
        XCTAssertEqual(settings.switcherShowDelay,180)
        for delay in [0.0,120,400] {
            settings.switcherShowDelay = delay
            let restored = Settings(suite:suite)
            XCTAssertEqual(restored.switcherShowDelay,delay)
            XCTAssertEqual(restored.hoverDelay,320)
            XCTAssertEqual(restored.switcherPreviewHeight,171)
        }
    }

    func testLargeInventoryPreservesEveryWindowAndCentersRows() {
        let items = (1...50).map { item(UInt32($0),"App \($0)") }
        let layout = SwitcherLayout(items:items,screen:CGSize(width:1440,height:900),previewHeight:170)
        XCTAssertEqual(Set(layout.items.map(\.id)),Set(items.map(\.id)))
        XCTAssertEqual(layout.plates.flatMap(\.range),Array(items.indices))
        for row in Dictionary(grouping:layout.plates,by:{ $0.frame.minY }).values {
            XCTAssertEqual(row.first!.frame.minX,layout.document.width-row.last!.frame.maxX,accuracy:1)
            XCTAssertTrue(zip(row,row.dropFirst()).allSatisfy { $0.frame.maxX < $1.frame.minX })
        }
    }

    func testOversizedGroupWrapsWithoutDroppingWindowsAndSupportsVerticalNavigation() throws {
        let items = (0..<40).map { item(UInt32($0),$0 < 36 ? "Editor" : "Browser") }
        var session = try XCTUnwrap(SwitcherSession(recent:items,current:nil,direction:1,screen:CGSize(width:1024,height:768),previewHeight:Settings.defaultSwitcherHeight))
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

    @MainActor func testMissingThumbnailsChangeOnlyWholeGroupsOnTheNextOpen() async throws {
        let ids = (1...6).map { WindowIdentity(pid:1,launched:1,windowID:UInt32($0)) }
        var unavailable: Set<WindowIdentity> = [ids[1],ids[3],ids[4],ids[5]]
        let snapshots = SnapshotService(captureImage:{ id,_ in
            unavailable.contains(id) ? nil : NSImage(size:CGSize(width:80,height:60))
        },permission:{true})
        func openSession() throws -> SwitcherSession {
            let items = ids.enumerated().map { i,id in
                let app = i < 3 ? "Browser" : "Terminal"
                let width: CGFloat = [800,400,2050,900,1000,800][i]
                return SwitcherItem(id:.window(id),bundle:app,appName:app,title:String(i),
                                    size:CGSize(width:width,height:800),statuses:[],canPreview:snapshots.canPreview(id))
            }
            return try XCTUnwrap(SwitcherSession(recent:items,current:nil,direction:1,screen:CGSize(width:1600,height:900),previewHeight:Settings.defaultSwitcherHeight))
        }
        let cold = try openSession()
        for id in ids { _ = await snapshots.capture(id) }
        XCTAssertTrue(cold.layout.plates.allSatisfy { $0.kind == .tiles })
        var next = try openSession()
        XCTAssertEqual(next.layout.plates.map(\.kind),[.tiles,.tiles,.tiles,.grid])
        let frames = next.layout.frames
        XCTAssertEqual(frames[0].height,frames[1].height)
        XCTAssertLessThan(frames[1].width,frames[0].width)
        XCTAssertGreaterThan(frames[2].width,frames[0].width)
        next.navigate(.group(1))
        XCTAssertEqual(next.selected,3)
        next.navigate(.arrow(dx:0,dy:1))
        XCTAssertEqual(next.selected,5)
        next.navigate(.arrow(dx:-1,dy:0))
        XCTAssertEqual(next.selected,2)
        next.navigate(.arrow(dx:1,dy:0))
        XCTAssertEqual(next.selected,3)
        unavailable.remove(ids[4])
        _ = await snapshots.capture(ids[4])
        XCTAssertEqual(next.layout.plates.last?.kind,.grid)
        XCTAssertTrue(try openSession().layout.plates.allSatisfy { $0.kind == .tiles })
    }

    func testTextGridFollowsVisualOrderAndSkipsEmptyCell() throws {
        let items = (1...7).map { item(UInt32($0),"Editor",canPreview:false) }
        let screen = CGSize(width:1440,height:900)
        var session = try XCTUnwrap(SwitcherSession(recent:items,current:nil,direction:1,screen:screen,previewHeight:Settings.defaultSwitcherHeight))
        let layout = session.layout
        XCTAssertEqual(layout.plates.map(\.range),[items.indices])
        let frames = layout.frames
        for i in items.indices {
            XCTAssertEqual(session.selected,i)
            XCTAssertEqual(frames[i].midX,frames[i % 2].midX)
            if i.isMultiple(of:2), i > 0 { XCTAssertGreaterThan(frames[i].minY,frames[i-1].minY) }
            else if i > 0 { XCTAssertEqual(frames[i].minY,frames[i-1].minY) }
            session.navigate(.step(1))
        }
        XCTAssertEqual(session.selected,0)
        session.navigate(.arrow(dx:1,dy:0))
        XCTAssertEqual(session.selected,1)
        session.navigate(.arrow(dx:0,dy:1))
        XCTAssertEqual(session.selected,3)
        session.navigate(.step(-1))
        XCTAssertEqual(session.selected,2)
        XCTAssertEqual(layout.neighbor(of:5,dx:0,dy:1),6)
        XCTAssertEqual(layout.neighbor(of:6,dx:0,dy:-1),4)
        XCTAssertEqual(layout.neighbor(of:6,dx:1,dy:0),6)
        let single = SwitcherLayout(items:[items[0]],screen:screen,previewHeight:Settings.defaultSwitcherHeight)
        XCTAssertEqual(single.frames[0].midX,single.plate(for:0).midX)
        let mixed = SwitcherLayout(items:[item(8,"Browser")]+items,screen:screen,previewHeight:Settings.defaultSwitcherHeight)
        XCTAssertEqual(mixed.plate(for:1).width,layout.plate(for:0).width)
    }

    func testSwitcherSizePersistsIndependentlyAndLargeGroupsScroll() {
        let suite = "app.propermultitask.switcher." + UUID().uuidString
        let settings = Settings(suite:suite)
        defer { settings.defaults.removePersistentDomain(forName:suite) }
        settings.previewHeight = 200
        let screen = CGSize(width:1440,height:900)
        let windows = (1...40).map { item(UInt32($0),"Browser") }
        let initial = settings.switcherPreviewHeight
        XCTAssertEqual(initial,170)
        var lastHeight: CGFloat = 0
        for size in [140,initial,300] {
            settings.switcherPreviewHeight = size
            let restored = Settings(suite:suite)
            XCTAssertEqual(restored.switcherPreviewHeight,size)
            XCTAssertEqual(restored.previewHeight,200)
            let single = SwitcherLayout(items:[windows[0]],screen:screen,previewHeight:restored.switcherPreviewHeight)
            let crowded = SwitcherLayout(items:windows,screen:screen,previewHeight:restored.switcherPreviewHeight)
            XCTAssertGreaterThan(single.frames[0].height,lastHeight)
            XCTAssertGreaterThanOrEqual(crowded.frames[0].height,single.frames[0].height-20)
            XCTAssertGreaterThan(crowded.document.height,crowded.viewport.height)
            lastHeight = single.frames[0].height
        }
    }

    func testPanelExpandsBeforeReducingPreviews() {
        let items = (1...12).map { item(UInt32($0),"Browser") }
        let screen = CGSize(width:1440,height:900)
        let single = SwitcherLayout(items:[items[0]],screen:screen,previewHeight:170)
        let expanded = SwitcherLayout(items:items,screen:screen,previewHeight:170)
        XCTAssertEqual(Set(expanded.frames.map(\.minY)).count,3)
        XCTAssertEqual(expanded.viewport.height,expanded.document.height)
        XCTAssertEqual(expanded.frames[0].height,single.frames[0].height)
        let crowded = SwitcherLayout(items:(1...24).map { item(UInt32($0),"Browser") },screen:CGSize(width:1512,height:840),previewHeight:170)
        XCTAssertGreaterThan(crowded.document.height,crowded.viewport.height)
        XCTAssertEqual(crowded.viewport.height,crowded.frames[14].maxY)
        XCTAssertLessThan(crowded.frames[0].height,single.frames[0].height)
    }

    func testSmallPreviewReductionOnlyWhenTextGridWouldRequireScrolling() {
        let browser = (1...4).map { item(UInt32($0),"Browser") }
        let terminal = (5...11).map { item(UInt32($0),"Terminal",canPreview:false) }
        let tall = SwitcherLayout(items:browser+terminal,screen:CGSize(width:1660,height:900),previewHeight:180)
        XCTAssertLessThan(tall.plate(for:0).maxY,tall.plate(for:4).minY)
        let layout = SwitcherLayout(items:browser+terminal,screen:CGSize(width:1660,height:420),previewHeight:180)
        XCTAssertEqual(layout.plates.map(\.kind),[.tiles,.tiles,.tiles,.tiles,.grid])
        XCTAssertEqual(layout.plate(for:0).minY,layout.plate(for:4).minY)
        XCTAssertLessThan(layout.plate(for:3).maxX,layout.plate(for:4).minX)
    }

    func testShortScreenFitsTallSelectionAfterCompactRow() {
        let items = [item(1,"A",canPreview:false),item(2,"A",canPreview:false),
                     item(3,"B",canPreview:false),item(4,"B",canPreview:false),item(5,"C")]
        let layout = SwitcherLayout(items:items,screen:CGSize(width:640,height:320),previewHeight:Settings.defaultSwitcherHeight)
        XCTAssertGreaterThan(layout.document.height,layout.viewport.height)
        XCTAssertLessThanOrEqual(layout.plate(for:4).height,layout.viewport.height)
    }

    func testUnavailableGroupsWrapAndRetainEveryTarget() {
        let items = (1...33).map { item(UInt32($0),"Editor",canPreview:false) }
        let layout = SwitcherLayout(items:items,screen:CGSize(width:800,height:600),previewHeight:Settings.defaultSwitcherHeight)
        XCTAssertGreaterThan(layout.document.height,layout.viewport.height)
        XCTAssertEqual(layout.plates.flatMap(\.range),Array(items.indices))
        XCTAssertEqual(Set(layout.plates.map { $0.frame.minY }).count,layout.plates.count)
        for i in items.indices {
            XCTAssertTrue(layout.plate(for:i).contains(layout.frames[i]))
            XCTAssertFalse(layout.frames[..<i].contains { $0.intersects(layout.frames[i]) })
        }
    }

    @MainActor func testSwitcherPreservesMRUOnTemporaryPausesAndReseedsFromSurfacesOnEnable() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("switcher-mru-" + UUID().uuidString)
        let suite = "app.propermultitask.switcher.mru." + UUID().uuidString
        let controller = TaskbarController(stateDirectory: dir, settingsSuite: suite)
        defer {
            controller.shelf.dismiss(.hostShutdown)
            controller.stopOpeningInputs()
            controller.stopInventoryRefresh()
            controller.workArea.stop()
            controller.panels.values.forEach { $0.stopPresentation() }
            controller.panels.removeAll()
            controller.desktopPanelCache.removeAll()
            controller.settings.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        controller.service.onlyPID = -1
        controller.settings.appPanelEnabled = false
        controller.settings.windowGesturesEnabled = false
        controller.settings.taskbarEnabled = true
        controller.settings.windowSwitcherEnabled = true
        controller.start(launchedAtLogin: true)

        func makeWindow(_ id: UInt32, pid: Int32, focused: Bool = false) -> TrackedWindow {
            TrackedWindow(
                identity: .init(pid: pid, launched: 1, windowID: id),
                appName: "App \(id)", bundleID: "com.example.app\(id)", title: "Win \(id)",
                frame: CGRect(x: 80, y: 80, width: 500, height: 320), spaces: [1],
                minimized: false, appHidden: false, focused: focused
            )
        }
        let w1 = makeWindow(101, pid: 101)
        let w2 = makeWindow(102, pid: 102)
        let w3 = makeWindow(103, pid: 103)
        let w4 = makeWindow(104, pid: 104)
        func surface(_ w: TrackedWindow) -> FullscreenSurface {
            FullscreenSurface(id: w.identity.windowID, pid: w.identity.pid, frame: w.frame, ordinary: true)
        }

        // Initial scan seeds MRU from WindowServer stacking order.
        let initialScan = WindowScan(
            windows: [w1, w2, w3, w4], successfulPIDs: [101, 102, 103, 104], runningPIDs: [101, 102, 103, 104],
            activeSpaces: [:], confirmedClosed: [], serverWindowIDs: [101, 102, 103, 104],
            fullscreenSurfaces: [surface(w2), surface(w3), surface(w4), surface(w1)], frontPID: nil, presentingPID: nil
        )
        XCTAssertTrue(controller.acceptScan(initialScan, spaceRevision: controller.spaceRevision, inventoryRevision: controller.inventoryRevision))
        XCTAssertEqual(controller.windowSwitcher.recent, [.window(w2.identity), .window(w3.identity), .window(w4.identity), .window(w1.identity)])

        // Focusing w1 moves it to the front.
        let focusScan = WindowScan(
            windows: [makeWindow(101, pid: 101, focused: true), w2, w3, w4],
            successfulPIDs: [101, 102, 103, 104], runningPIDs: [101, 102, 103, 104],
            activeSpaces: [:], confirmedClosed: [], serverWindowIDs: [101, 102, 103, 104],
            fullscreenSurfaces: [surface(w1), surface(w2), surface(w3), surface(w4)], frontPID: 101, presentingPID: 101
        )
        XCTAssertTrue(controller.acceptScan(focusScan, spaceRevision: controller.spaceRevision, inventoryRevision: controller.inventoryRevision, feedbackRevision: controller.focusFeedbackRevision))
        let expectedOrder: [SwitcherID] = [.window(w1.identity), .window(w2.identity), .window(w3.identity), .window(w4.identity)]
        XCTAssertEqual(controller.windowSwitcher.recent, expectedOrder)

        // Temporary pauses (shortcut recording, sleep, input stop) must preserve MRU order.
        controller.recordShortcut(true)
        XCTAssertEqual(controller.windowSwitcher.recent, expectedOrder)
        controller.recordShortcut(false)
        XCTAssertEqual(controller.windowSwitcher.recent, expectedOrder)

        // Live shortcut reconfiguration updates WindowSwitcher without losing MRU order.
        XCTAssertEqual(controller.windowSwitcher.shortcut, .commandTabSwitcher)
        var updatedShortcuts = controller.settings.shortcutSettings
        XCTAssertTrue(updatedShortcuts.setSwitcherShortcut(.optionTabSwitcher))
        controller.settings.shortcutSettings = updatedShortcuts
        XCTAssertEqual(controller.windowSwitcher.shortcut, .optionTabSwitcher)
        XCTAssertEqual(controller.windowSwitcher.recent, expectedOrder)
        let ctrlSpace = KeyCombo(keyCode: UInt32(kVK_Space), modifiers: KeyCombo.controlBit, keyName: "Space")
        XCTAssertTrue(updatedShortcuts.setSwitcherShortcut(ctrlSpace))
        controller.settings.shortcutSettings = updatedShortcuts
        XCTAssertEqual(controller.windowSwitcher.shortcut, ctrlSpace)
        updatedShortcuts.resetShortcuts()
        controller.settings.shortcutSettings = updatedShortcuts
        XCTAssertEqual(controller.windowSwitcher.shortcut, .commandTabSwitcher)

        controller.suspendOpeningInputs(NSWorkspace.willSleepNotification)
        XCTAssertEqual(controller.windowSwitcher.recent, expectedOrder)
        controller.resumeOpeningInputs(NSWorkspace.willSleepNotification)
        XCTAssertEqual(controller.windowSwitcher.recent, expectedOrder)

        controller.stopOpeningInputs()
        XCTAssertEqual(controller.windowSwitcher.recent, expectedOrder)
        controller.resumeOpeningInputs()
        XCTAssertEqual(controller.windowSwitcher.recent, expectedOrder)

        // Disabling Window Switcher clears MRU; scans while disabled do not repopulate it.
        controller.settings.windowSwitcherEnabled = false
        XCTAssertTrue(controller.windowSwitcher.recent.isEmpty)
        XCTAssertTrue(controller.acceptScan(focusScan, spaceRevision: controller.spaceRevision, inventoryRevision: controller.inventoryRevision, feedbackRevision: controller.focusFeedbackRevision))
        XCTAssertTrue(controller.windowSwitcher.recent.isEmpty)

        // Fresh enable while Taskbar has a scan already in flight must invalidate the
        // pre-enable scan revision, queue a fresh unscoped scan, and not pre-seed MRU.
        controller.scanInFlight = true
        _ = controller.refreshSchedule.begin()
        let staleRevision = controller.inventoryRevision
        controller.settings.windowSwitcherEnabled = true
        XCTAssertTrue(controller.windowSwitcher.recent.isEmpty)
        XCTAssertNotEqual(controller.inventoryRevision, staleRevision)
        let queuedBatch = try XCTUnwrap(controller.refreshSchedule.begin())
        XCTAssertTrue(queuedBatch.events.contains(.init(.calibration)))

        // Stale pre-enable scan completing late must be rejected without consuming surface seeding.
        let stalePreEnableScan = WindowScan(
            windows: [w1, w2, w3, w4],
            successfulPIDs: [101, 102, 103, 104], runningPIDs: [101, 102, 103, 104],
            activeSpaces: [:], confirmedClosed: [], serverWindowIDs: [101, 102, 103, 104],
            fullscreenSurfaces: [surface(w3), surface(w1), surface(w2), surface(w4)], frontPID: nil, presentingPID: nil
        )
        XCTAssertFalse(controller.acceptScan(stalePreEnableScan, spaceRevision: controller.spaceRevision, inventoryRevision: staleRevision, feedbackRevision: controller.focusFeedbackRevision))
        XCTAssertTrue(controller.windowSwitcher.recent.isEmpty)
        controller.scanInFlight = false

        // A surfaces: nil scan removes closed w3 and records focused w1 without blocking seeding.
        let noSurfacesScan = WindowScan(
            windows: [makeWindow(101, pid: 101, focused: true), w2, w4],
            successfulPIDs: [101, 102, 104], runningPIDs: [101, 102, 104],
            activeSpaces: [:], confirmedClosed: [w3.identity], serverWindowIDs: [101, 102, 104],
            fullscreenSurfaces: nil, frontPID: 101, presentingPID: 101
        )
        XCTAssertTrue(controller.acceptScan(noSurfacesScan, spaceRevision: controller.spaceRevision, inventoryRevision: controller.inventoryRevision, feedbackRevision: controller.focusFeedbackRevision))
        XCTAssertEqual(controller.windowSwitcher.recent, [.window(w1.identity)])

        // Fresh scan seeds real stacking order for remaining windows (including untouched
        // unfocused w4 and w2) independently of focus, excluding closed w3.
        let reseedScan = WindowScan(
            windows: [w1, w2, w4],
            successfulPIDs: [101, 102, 104], runningPIDs: [101, 102, 104],
            activeSpaces: [:], confirmedClosed: [w3.identity], serverWindowIDs: [101, 102, 104],
            fullscreenSurfaces: [surface(w4), surface(w2), surface(w1)], frontPID: nil, presentingPID: nil
        )
        XCTAssertTrue(controller.acceptScan(reseedScan, spaceRevision: controller.spaceRevision, inventoryRevision: controller.inventoryRevision, feedbackRevision: controller.focusFeedbackRevision))
        XCTAssertEqual(controller.windowSwitcher.recent, [.window(w1.identity), .window(w4.identity), .window(w2.identity)])

        // Once seeded, later stacking-order changes without focus do not overwrite MRU.
        let laterScan = WindowScan(
            windows: [w1, w2, w4],
            successfulPIDs: [101, 102, 104], runningPIDs: [101, 102, 104],
            activeSpaces: [:], confirmedClosed: [], serverWindowIDs: [101, 102, 104],
            fullscreenSurfaces: [surface(w2), surface(w4), surface(w1)], frontPID: nil, presentingPID: nil
        )
        XCTAssertTrue(controller.acceptScan(laterScan, spaceRevision: controller.spaceRevision, inventoryRevision: controller.inventoryRevision, feedbackRevision: controller.focusFeedbackRevision))
        XCTAssertEqual(controller.windowSwitcher.recent, [.window(w1.identity), .window(w4.identity), .window(w2.identity)])
    }
}
