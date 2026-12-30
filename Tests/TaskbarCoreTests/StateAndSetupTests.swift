import XCTest
@testable import TaskbarCore

final class StateAndSetupTests: XCTestCase {
    func testSetupHealthRootCauseSuppressionDismissalAndModuleRequirements() {
        let missingAX = SetupHealth.evaluate(SetupHealthInput(
            accessibilityGranted: false, screenRecordingRequired: true, screenRecordingGranted: false,
            windowGestureEnabled: true, windowGestureConflict: true, loginAtLoginEnabled: true,
            loginNeedsApproval: true, shortcutNeedsRecovery: true, gestureNeedsRecovery: true
        ))
        XCTAssertEqual(missingAX.active, [.accessibility, .screenRecording, .trackpadGestureConflict, .loginItemsApproval])
        XCTAssertFalse(missingAX.hasIgnored)

        let engineAndRecovery = SetupHealth.evaluate(SetupHealthInput(
            accessibilityGranted: true, screenRecordingRequired: true, screenRecordingGranted: false,
            windowGestureEnabled: true, windowGestureConflict: true, loginAtLoginEnabled: false,
            loginNeedsApproval: false, shortcutNeedsRecovery: false, gestureNeedsRecovery: false,
            windowGestureNeedsRecovery: true, windowGestureNeedsEngine: true,
            dismissed: [SetupAlertID.screenRecording.rawValue]
        ))
        XCTAssertEqual(engineAndRecovery.active, [.screenRecording, .trackpadGestureConflict, .windowGestureEngine, .inputRecovery])
        XCTAssertEqual(engineAndRecovery.visible, [.trackpadGestureConflict, .windowGestureEngine, .inputRecovery])
        XCTAssertTrue(engineAndRecovery.hasIgnored)

        // Carbon-only setup suppresses Screen Recording, allows recovery without AX, and gates AX when required.
        let carbonOnly = SetupHealth.evaluate(SetupHealthInput(
            accessibilityGranted: false, screenRecordingRequired: false, screenRecordingGranted: false,
            loginAtLoginEnabled: false, loginNeedsApproval: false, shortcutNeedsRecovery: true,
            gestureNeedsRecovery: false, accessibilityRequired: false
        ))
        XCTAssertEqual(carbonOnly.active, [.inputRecovery])
    }

    func testShortcutDecodingKeepsValidBindingsAndRecoversInvalidSwitcher() throws {
        // Structural decoding rejects invalid combos (bare A, bad keyCode, Cmd+Tab) while preserving
        // physical Cmd+<key> bindings that may be valid on another layout (e.g. keyCode 13 = Cmd+, on Dvorak).
        let dirtyJSON = #"{"appPanelMode":"custom","taskbarSlotModifier":"option","bindings":{"toggleStickies":{"keyCode":1,"modifiers":524288,"keyName":"S"},"previousTaskbarWindow":{"keyCode":"bad"},"newSticky":{"keyCode":48,"modifiers":1048576,"keyName":"⇥"},"newFloatingSticky":{"keyCode":13,"modifiers":1048576,"keyName":","},"openSettings":{"keyCode":0,"modifiers":0,"keyName":"A"},"unknownAction":{"keyCode":118,"modifiers":0,"keyName":"F4"}}}"#
        let cleaned = try JSONDecoder().decode(ShortcutSettings.self, from: Data(dirtyJSON.utf8)).normalized
        XCTAssertEqual(cleaned.bindings[.toggleStickies]?.keyCode, 1)
        XCTAssertEqual(cleaned.bindings[.newFloatingSticky]?.keyCode, 13)
        XCTAssertEqual(cleaned.bindings.count, 2)

        // Corrupt switcherShortcut in JSON recovers to default ⌘Tab.
        let badSwitcherJSON = #"{"switcherShortcut":{"keyCode":118,"modifiers":0,"keyName":"F4"}}"#
        let recoveredSwitcher = try JSONDecoder().decode(ShortcutSettings.self, from: Data(badSwitcherJSON.utf8)).normalized
        XCTAssertEqual(recoveredSwitcher.switcherShortcut, .commandTabSwitcher)
    }

    func testShortcutConflictsRequireExplicitReplacement() {
        let optS = KeyCombo(keyCode: 1, modifiers: KeyCombo.optionBit, keyName: "S")
        let opt3 = KeyCombo(keyCode: KeyCombo.numberRowKeyCodes[2], modifiers: KeyCombo.optionBit, keyName: "3")
        var conflicts = ShortcutSettings.defaults
        conflicts.assign(optS, to: .toggleStickies)
        conflicts.assign(optS, to: .newSticky, replacingConflicts: false)
        XCTAssertNil(conflicts.bindings[.newSticky])
        conflicts.assign(optS, to: .newSticky, replacingConflicts: true)
        XCTAssertNil(conflicts.bindings[.toggleStickies]); XCTAssertEqual(conflicts.bindings[.newSticky], optS)

        conflicts.assign(opt3, to: .openSettings)
        conflicts.setTaskbarSlotModifier(.option, clearingConflicts: false)
        XCTAssertEqual(conflicts.taskbarSlotModifier, .off)
        conflicts.setTaskbarSlotModifier(.option, clearingConflicts: true)
        XCTAssertNil(conflicts.bindings[.openSettings])
        XCTAssertEqual(conflicts.conflict(for: opt3, assigningTo: .toggleStickies), .taskbarSlots(.option))

        // Conflict when switching to a switcher shortcut whose forward or reverse matches an existing action.
        var actionConflict = ShortcutSettings.defaults
        actionConflict.assign(KeyCombo.optionTabSwitcher.switcherReverse, to: .newSticky)
        XCTAssertEqual(actionConflict.switcherConflict(for: .optionTabSwitcher), .actions([.newSticky]))
        XCTAssertFalse(actionConflict.setSwitcherShortcut(.optionTabSwitcher, replacingConflicts: false))
        XCTAssertTrue(actionConflict.setSwitcherShortcut(.optionTabSwitcher, replacingConflicts: true))
        XCTAssertNil(actionConflict.bindings[.newSticky])
        XCTAssertEqual(actionConflict.switcherShortcut, .optionTabSwitcher)
    }

    func testTaskbarSlotResolutionAndWindowStepping() {
        XCTAssertEqual(TaskbarShortcutNavigation.resolveSlot(.init(pinnedBundleID: "com.apple.Safari", windows: [TaskbarShortcutNavigation.WindowEntry<Int>]())), .launchPinned("com.apple.Safari"))
        XCTAssertEqual(TaskbarShortcutNavigation.resolveSlot(.init(pinnedBundleID: nil, windows: [.init(id: 10, focused: true, minimized: false, appHidden: false)])), .toggleSingleWindow(10))
        XCTAssertEqual(TaskbarShortcutNavigation.resolveSlot(.init(pinnedBundleID: nil, windows: [.init(id: 1, focused: true, minimized: false, appHidden: false), .init(id: 2, focused: false, minimized: true, appHidden: false)])), .activateWindow(2))
        XCTAssertEqual(TaskbarShortcutNavigation.resolveSlot(.init(pinnedBundleID: nil, windows: [.init(id: 1, focused: false, minimized: true, appHidden: false), .init(id: 2, focused: false, minimized: false, appHidden: false)])), .activateWindow(2))

        let entries: [TaskbarShortcutNavigation.WindowEntry<Int>] = [
            .init(id: 100, focused: false, minimized: true, appHidden: false),
            .init(id: 200, focused: true, minimized: false, appHidden: false),
            .init(id: 300, focused: false, minimized: false, appHidden: false),
        ]
        XCTAssertEqual(TaskbarShortcutNavigation.stepWindow(in: entries, forward: true), 300)
        XCTAssertEqual(TaskbarShortcutNavigation.stepWindow(in: entries, forward: false), 100)
        XCTAssertNil(TaskbarShortcutNavigation.stepWindow(in: [TaskbarShortcutNavigation.WindowEntry<Int>](), forward: true))
    }
}
