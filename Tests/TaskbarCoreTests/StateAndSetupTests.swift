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

        let switcherAlone = SetupHealth.evaluate(SetupHealthInput(
            accessibilityGranted: false, screenRecordingRequired: true, screenRecordingGranted: false,
            loginAtLoginEnabled: false, loginNeedsApproval: false, shortcutNeedsRecovery: false,
            gestureNeedsRecovery: false, accessibilityRequired: true
        ))
        XCTAssertEqual(switcherAlone.active, [.accessibility, .screenRecording])

        let gesturesActive = SetupHealth.evaluate(SetupHealthInput(
            accessibilityGranted: false, screenRecordingRequired: false, screenRecordingGranted: false,
            windowGestureEnabled: true, windowGestureConflict: true, loginAtLoginEnabled: true,
            loginNeedsApproval: true, shortcutNeedsRecovery: true, gestureNeedsRecovery: false,
            windowGestureNeedsRecovery: true, windowGestureNeedsEngine: true, accessibilityRequired: true
        ))
        XCTAssertEqual(gesturesActive.active, [.accessibility, .trackpadGestureConflict, .windowGestureEngine, .loginItemsApproval])
    }

    func testShortcutValidationCodableRecoveryGatingAndConflicts() throws {
        XCTAssertTrue(KeyCombo.defaultAppPanelCustom.isAcceptable)
        XCTAssertFalse(KeyCombo(keyCode: 0, modifiers: 0, keyName: "A").isValid)
        XCTAssertFalse(KeyCombo(keyCode: 53, modifiers: KeyCombo.commandBit, keyName: "⎋").isValid)
        XCTAssertFalse(KeyCombo(keyCode: 54, modifiers: KeyCombo.commandBit, keyName: "⌘").isValid)
        XCTAssertTrue(KeyCombo(keyCode: 13, modifiers: KeyCombo.commandBit, keyName: "W").isReservedBySystem)
        XCTAssertTrue(KeyCombo(keyCode: 48, modifiers: KeyCombo.commandBit | KeyCombo.shiftBit, keyName: "⇥").isReservedBySystem)
        let ctrlOptW = KeyCombo(keyCode: 13, modifiers: KeyCombo.controlBit | KeyCombo.optionBit, keyName: "W")
        XCTAssertTrue(ctrlOptW.isAcceptable && ctrlOptW.title == "⌃⌥W")

        let optR = KeyCombo(keyCode: 15, modifiers: KeyCombo.optionBit, keyName: "R")
        var settings = ShortcutSettings.defaults
        settings.switcherMinimized = false
        settings.switcherHidden = false
        settings.switcherCurrentDesktop = true
        XCTAssertTrue(settings.hasDefaultShortcuts)
        let switcherOnly = settings
        settings.appPanelMode = .custom
        settings.assign(.defaultAppPanelCustom, to: .toggleAppPanel)
        settings.assign(optR, to: .toggleRunningApps)
        settings.setTaskbarSlotModifier(.controlOption)
        let decoded = try JSONDecoder().decode(ShortcutSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded, settings)
        XCTAssertFalse(settings.hasDefaultShortcuts)
        settings.resetShortcuts()
        XCTAssertEqual(settings,switcherOnly)
        XCTAssertEqual(decoded.activeBinding(for: .toggleRunningApps, runningAppsEnabled: true), optR)
        XCTAssertNil(decoded.activeBinding(for: .toggleRunningApps, runningAppsEnabled: false))

        let dirtyJSON = #"{"appPanelMode":"custom","taskbarSlotModifier":"option","bindings":{"toggleStickies":{"keyCode":1,"modifiers":524288,"keyName":"S"},"previousTaskbarWindow":{"keyCode":"bad"},"newSticky":{"keyCode":13,"modifiers":1048576,"keyName":"W"},"openSettings":{"keyCode":0,"modifiers":0,"keyName":"A"},"unknownAction":{"keyCode":118,"modifiers":0,"keyName":"F4"}}}"#
        let cleaned = try JSONDecoder().decode(ShortcutSettings.self, from: Data(dirtyJSON.utf8)).normalized
        XCTAssertEqual(cleaned.bindings[.toggleStickies]?.title, "⌥S")
        XCTAssertEqual(cleaned.bindings.count, 1)

        // Conflict resolution across single actions, 1-9 taskbar slots, and inactive remembered App Panel binding.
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

        var remembered = ShortcutSettings.defaults
        remembered.bindings[.toggleAppPanel] = optS
        XCTAssertTrue(remembered.hasDefaultShortcuts)
        remembered.bindings[.toggleStickies] = optS
        XCTAssertNil(remembered.normalized.bindings[.toggleAppPanel])

        // Window Switcher shortcut validation, group modifier mapping, persistence, reset, and bidirectional conflicts (including reverse).
        XCTAssertEqual(KeyCombo.commandTabSwitcher.windowSwitcherValidation, .valid)
        XCTAssertEqual(KeyCombo.optionTabSwitcher.windowSwitcherValidation, .valid)
        XCTAssertEqual(KeyCombo(keyCode: 49, modifiers: KeyCombo.controlBit | KeyCombo.optionBit, keyName: "Space").windowSwitcherValidation, .valid)
        XCTAssertEqual(KeyCombo(keyCode: 118, modifiers: KeyCombo.optionBit, keyName: "F4").windowSwitcherValidation, .valid)
        XCTAssertEqual(KeyCombo.defaultAppPanelCustom.windowSwitcherValidation, .requiresModifier)
        XCTAssertEqual(KeyCombo(keyCode: 48, modifiers: KeyCombo.commandBit | KeyCombo.shiftBit, keyName: "Tab").windowSwitcherValidation, .shiftReserved)
        XCTAssertEqual(KeyCombo(keyCode: 48, modifiers: KeyCombo.optionBit | KeyCombo.shiftBit, keyName: "Tab").windowSwitcherValidation, .shiftReserved)
        XCTAssertEqual(KeyCombo(keyCode: 53, modifiers: KeyCombo.optionBit, keyName: "⎋").windowSwitcherValidation, .unsupportedKey)
        XCTAssertEqual(KeyCombo(keyCode: 50, modifiers: KeyCombo.optionBit, keyName: "`").windowSwitcherValidation, .unsupportedKey)
        XCTAssertEqual(KeyCombo(keyCode: 123, modifiers: KeyCombo.optionBit, keyName: "←").windowSwitcherValidation, .unsupportedKey)
        XCTAssertEqual(KeyCombo(keyCode: 13, modifiers: KeyCombo.optionBit, keyName: "W").windowSwitcherValidation, .unsupportedKey)
        XCTAssertEqual(KeyCombo(keyCode: 12, modifiers: KeyCombo.controlBit, keyName: "Q").windowSwitcherValidation, .unsupportedKey)
        XCTAssertEqual(KeyCombo(keyCode: 0, modifiers: KeyCombo.commandBit, keyName: "A").windowSwitcherValidation, .reservedBySystem)

        XCTAssertEqual(KeyCombo.commandTabSwitcher.switcherGroupModifiers, KeyCombo.commandBit | KeyCombo.optionBit)
        XCTAssertEqual(KeyCombo.optionTabSwitcher.switcherGroupModifiers, KeyCombo.commandBit | KeyCombo.optionBit)
        XCTAssertEqual(KeyCombo(keyCode: 48, modifiers: KeyCombo.controlBit, keyName: "Tab").switcherGroupModifiers, KeyCombo.controlBit | KeyCombo.optionBit)
        XCTAssertEqual(KeyCombo(keyCode: 49, modifiers: KeyCombo.controlBit | KeyCombo.optionBit, keyName: "Space").switcherGroupModifiers, KeyCombo.controlBit | KeyCombo.optionBit | KeyCombo.commandBit)
        XCTAssertEqual(KeyCombo(keyCode: 49, modifiers: KeyCombo.controlBit | KeyCombo.optionBit | KeyCombo.commandBit, keyName: "Space").switcherGroupModifiers, KeyCombo.modifierMask)

        var switcherSettings = ShortcutSettings.defaults
        switcherSettings.switcherCurrentDesktop = true
        switcherSettings.switcherMinimized = false
        XCTAssertTrue(switcherSettings.setSwitcherShortcut(.optionTabSwitcher))
        XCTAssertFalse(switcherSettings.hasDefaultShortcuts)
        XCTAssertEqual(switcherSettings.switcherShortcut.windowSwitcherPreset, .optionTab)
        let encodedSwitcher = try JSONDecoder().decode(ShortcutSettings.self, from: JSONEncoder().encode(switcherSettings))
        XCTAssertEqual(encodedSwitcher, switcherSettings)

        // Conflict with switcher forward & reverse when assigning single action.
        XCTAssertEqual(switcherSettings.conflict(for: .optionTabSwitcher, assigningTo: .toggleStickies), .windowSwitcher(.optionTabSwitcher))
        XCTAssertEqual(switcherSettings.conflict(for: KeyCombo.optionTabSwitcher.switcherReverse, assigningTo: .toggleStickies), .windowSwitcher(.optionTabSwitcher))
        switcherSettings.assign(KeyCombo.optionTabSwitcher.switcherReverse, to: .toggleStickies, replacingConflicts: false)
        XCTAssertNil(switcherSettings.bindings[.toggleStickies])

        // Conflict with taskbar slots in both directions (forward and Shift-reverse).
        let opt1 = KeyCombo(keyCode: KeyCombo.numberRowKeyCodes[0], modifiers: KeyCombo.optionBit, keyName: "1")
        XCTAssertTrue(switcherSettings.setSwitcherShortcut(opt1))
        XCTAssertTrue(switcherSettings.conflictsWithWindowSwitcher(for: .option))
        XCTAssertTrue(switcherSettings.conflictsWithWindowSwitcher(for: .optionShift))
        switcherSettings.setTaskbarSlotModifier(.optionShift, clearingConflicts: false)
        XCTAssertEqual(switcherSettings.taskbarSlotModifier, .off)

        var slotConflict = ShortcutSettings.defaults
        slotConflict.setTaskbarSlotModifier(.optionShift)
        XCTAssertEqual(slotConflict.switcherConflict(for: opt1), .taskbarSlots(.optionShift))
        XCTAssertFalse(slotConflict.setSwitcherShortcut(opt1, replacingConflicts: false))
        XCTAssertEqual(slotConflict.switcherShortcut, .commandTabSwitcher)

        // Conflict when switching to a switcher shortcut whose forward or reverse matches an existing action.
        var actionConflict = ShortcutSettings.defaults
        actionConflict.assign(KeyCombo.optionTabSwitcher.switcherReverse, to: .newSticky)
        XCTAssertEqual(actionConflict.switcherConflict(for: .optionTabSwitcher), .actions([.newSticky]))
        XCTAssertFalse(actionConflict.setSwitcherShortcut(.optionTabSwitcher, replacingConflicts: false))
        XCTAssertTrue(actionConflict.setSwitcherShortcut(.optionTabSwitcher, replacingConflicts: true))
        XCTAssertNil(actionConflict.bindings[.newSticky])
        XCTAssertEqual(actionConflict.switcherShortcut, .optionTabSwitcher)

        // Resetting shortcuts resets switcherShortcut to ⌘Tab while preserving scope filters.
        switcherSettings.resetShortcuts()
        XCTAssertEqual(switcherSettings.switcherShortcut, .commandTabSwitcher)
        XCTAssertTrue(switcherSettings.switcherCurrentDesktop)
        XCTAssertFalse(switcherSettings.switcherMinimized)
        XCTAssertTrue(switcherSettings.hasDefaultShortcuts)

        // Corrupt switcherShortcut in JSON recovers to default ⌘Tab.
        let badSwitcherJSON = #"{"switcherShortcut":{"keyCode":118,"modifiers":0,"keyName":"F4"}}"#
        let recoveredSwitcher = try JSONDecoder().decode(ShortcutSettings.self, from: Data(badSwitcherJSON.utf8)).normalized
        XCTAssertEqual(recoveredSwitcher.switcherShortcut, .commandTabSwitcher)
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
