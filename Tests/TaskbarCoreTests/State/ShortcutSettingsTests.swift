import XCTest
@testable import TaskbarCore

final class ShortcutSettingsTests: XCTestCase {
    func testKeyComboValidationAndSystemReservation() {
        let f4 = KeyCombo.defaultAppPanelCustom
        XCTAssertTrue(f4.isValid)
        XCTAssertFalse(f4.isReservedBySystem)
        XCTAssertTrue(f4.isAcceptable)
        XCTAssertEqual(f4.title, "F4")

        let plainA = KeyCombo(keyCode: 0, modifiers: 0, keyName: "A")
        XCTAssertFalse(plainA.isValid)
        XCTAssertFalse(plainA.isAcceptable)

        let esc = KeyCombo(keyCode: 53, modifiers: KeyCombo.commandBit, keyName: "⎋")
        XCTAssertFalse(esc.isValid)

        let modifierOnly = KeyCombo(keyCode: 54, modifiers: KeyCombo.commandBit, keyName: "⌘")
        XCTAssertFalse(modifierOnly.isValid)

        let cmdW = KeyCombo(keyCode: 13, modifiers: KeyCombo.commandBit, keyName: "W")
        XCTAssertTrue(cmdW.isValid)
        XCTAssertTrue(cmdW.isReservedBySystem)
        XCTAssertFalse(cmdW.isAcceptable)

        let cmdQ = KeyCombo(keyCode: 12, modifiers: KeyCombo.commandBit, keyName: "Q")
        XCTAssertTrue(cmdQ.isReservedBySystem)

        let cmdShiftTab = KeyCombo(keyCode: 48, modifiers: KeyCombo.commandBit | KeyCombo.shiftBit, keyName: "⇥")
        XCTAssertTrue(cmdShiftTab.isReservedBySystem)

        let ctrlOptW = KeyCombo(
            keyCode: 13,
            modifiers: KeyCombo.controlBit | KeyCombo.optionBit,
            keyName: "W"
        )
        XCTAssertTrue(ctrlOptW.isValid)
        XCTAssertFalse(ctrlOptW.isReservedBySystem)
        XCTAssertTrue(ctrlOptW.isAcceptable)
        XCTAssertEqual(ctrlOptW.title, "⌃⌥W")
    }

    func testDefaultsCodableAndCorruptDecodingRecovery() throws {
        let defaults = ShortcutSettings.defaults
        XCTAssertEqual(defaults.appPanelMode, .doubleTapRightCommand)
        XCTAssertTrue(defaults.bindings.isEmpty)
        XCTAssertEqual(defaults.taskbarSlotModifier, .off)
        XCTAssertTrue(defaults.isDefault)

        var custom = defaults
        custom.appPanelMode = .custom
        custom.assign(.defaultAppPanelCustom, to: .toggleAppPanel)
        custom.assign(KeyCombo(keyCode: 1, modifiers: KeyCombo.optionBit, keyName: "S"), to: .toggleStickies)
        custom.setTaskbarSlotModifier(.controlOption)

        let encoded = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(ShortcutSettings.self, from: encoded)
        XCTAssertEqual(decoded, custom)

        // Unknown action keys, malformed entries, and invalid combos are skipped independently without losing valid entries.
        let dirtyJSON = """
        {
          "appPanelMode": "custom",
          "taskbarSlotModifier": "option",
          "bindings": {
            "toggleStickies": { "keyCode": 1, "modifiers": 524288, "keyName": "S" },
            "previousTaskbarWindow": { "keyCode": "bad-type" },
            "nextTaskbarWindow": { "keyCode": 124 },
            "newSticky": { "keyCode": 13, "modifiers": 1048576, "keyName": "W" },
            "openSettings": { "keyCode": 0, "modifiers": 0, "keyName": "A" },
            "unknownAction": { "keyCode": 118, "modifiers": 0, "keyName": "F4" }
          }
        }
        """
        let cleaned = try JSONDecoder().decode(ShortcutSettings.self, from: Data(dirtyJSON.utf8)).normalized
        XCTAssertEqual(cleaned.bindings[.toggleStickies]?.title, "⌥S")
        XCTAssertNil(cleaned.bindings[.previousTaskbarWindow])
        XCTAssertNil(cleaned.bindings[.nextTaskbarWindow])
        XCTAssertNil(cleaned.bindings[.newSticky])
        XCTAssertNil(cleaned.bindings[.openSettings])
        XCTAssertEqual(cleaned.taskbarSlotModifier, .option)
        XCTAssertEqual(cleaned.fingerprint, cleaned.fingerprint)
    }

    func testConflictDetectionAndResolution() {
        let optS = KeyCombo(keyCode: 1, modifiers: KeyCombo.optionBit, keyName: "S")
        let opt3 = KeyCombo(keyCode: KeyCombo.numberRowKeyCodes[2], modifiers: KeyCombo.optionBit, keyName: "3")

        var settings = ShortcutSettings.defaults
        settings.assign(optS, to: .toggleStickies)
        XCTAssertEqual(settings.conflict(for: optS, assigningTo: .newSticky), .action(.toggleStickies))
        XCTAssertNil(settings.conflict(for: optS, assigningTo: .toggleStickies))

        // Without replacingConflicts, assign ignores colliding combo.
        settings.assign(optS, to: .newSticky, replacingConflicts: false)
        XCTAssertNil(settings.bindings[.newSticky])

        // Replacing clears the older binding and installs the new one.
        settings.assign(optS, to: .newSticky, replacingConflicts: true)
        XCTAssertNil(settings.bindings[.toggleStickies])
        XCTAssertEqual(settings.bindings[.newSticky], optS)

        // Single binding vs 1-9 slot modifier conflict.
        settings.assign(opt3, to: .openSettings)
        XCTAssertEqual(settings.conflictingActions(for: .option), [.openSettings])
        settings.setTaskbarSlotModifier(.option, clearingConflicts: false)
        XCTAssertEqual(settings.taskbarSlotModifier, .off)

        settings.setTaskbarSlotModifier(.option, clearingConflicts: true)
        XCTAssertEqual(settings.taskbarSlotModifier, .option)
        XCTAssertNil(settings.bindings[.openSettings])
        XCTAssertEqual(settings.conflict(for: opt3, assigningTo: .toggleStickies), .taskbarSlots(.option))

        // Inactive remembered custom App Panel binding never shadows active actions or breaks isDefault.
        var remembered = ShortcutSettings.defaults
        remembered.bindings[.toggleAppPanel] = optS
        XCTAssertTrue(remembered.isDefault)
        remembered.bindings[.toggleStickies] = optS
        let normalizedRemembered = remembered.normalized
        XCTAssertEqual(normalizedRemembered.bindings[.toggleStickies], optS)
        XCTAssertNil(normalizedRemembered.bindings[.toggleAppPanel])
    }

    func testTaskbarSlotResolutionAndWindowStepping() {
        let pinnedClosed = TaskbarShortcutNavigation.SlotItem<Int>(pinnedBundleID: "com.apple.Safari", windows: [])
        XCTAssertEqual(TaskbarShortcutNavigation.resolveSlot(pinnedClosed), .launchPinned("com.apple.Safari"))

        let single = TaskbarShortcutNavigation.SlotItem(
            pinnedBundleID: nil,
            windows: [.init(id: 10, focused: true, minimized: false, appHidden: false)]
        )
        XCTAssertEqual(TaskbarShortcutNavigation.resolveSlot(single), .toggleSingleWindow(10))

        let mergedFocusedFirst = TaskbarShortcutNavigation.SlotItem(
            pinnedBundleID: nil,
            windows: [
                .init(id: 1, focused: true, minimized: false, appHidden: false),
                .init(id: 2, focused: false, minimized: true, appHidden: false),
                .init(id: 3, focused: false, minimized: false, appHidden: false),
            ]
        )
        XCTAssertEqual(TaskbarShortcutNavigation.resolveSlot(mergedFocusedFirst), .activateWindow(2))

        let mergedUnfocused = TaskbarShortcutNavigation.SlotItem(
            pinnedBundleID: nil,
            windows: [
                .init(id: 1, focused: false, minimized: true, appHidden: false),
                .init(id: 2, focused: false, minimized: false, appHidden: false),
            ]
        )
        XCTAssertEqual(TaskbarShortcutNavigation.resolveSlot(mergedUnfocused), .activateWindow(2))

        let entries: [TaskbarShortcutNavigation.WindowEntry<Int>] = [
            .init(id: 100, focused: false, minimized: true, appHidden: false),
            .init(id: 200, focused: true, minimized: false, appHidden: false),
            .init(id: 300, focused: false, minimized: false, appHidden: false),
        ]
        XCTAssertEqual(TaskbarShortcutNavigation.stepWindow(in: entries, forward: true), 300)
        // Minimized window 100 is included when stepping backward or wrapping forward.
        XCTAssertEqual(TaskbarShortcutNavigation.stepWindow(in: entries, forward: false), 100)

        let entriesAtEnd: [TaskbarShortcutNavigation.WindowEntry<Int>] = [
            .init(id: 100, focused: false, minimized: true, appHidden: false),
            .init(id: 200, focused: false, minimized: false, appHidden: false),
            .init(id: 300, focused: true, minimized: false, appHidden: false),
        ]
        XCTAssertEqual(TaskbarShortcutNavigation.stepWindow(in: entriesAtEnd, forward: true), 100)

        let noneFocused: [TaskbarShortcutNavigation.WindowEntry<Int>] = [
            .init(id: 100, focused: false, minimized: false, appHidden: false),
            .init(id: 200, focused: false, minimized: false, appHidden: false),
        ]
        XCTAssertEqual(TaskbarShortcutNavigation.stepWindow(in: noneFocused, forward: true), 100)
        XCTAssertEqual(TaskbarShortcutNavigation.stepWindow(in: noneFocused, forward: false), 200)
        XCTAssertNil(TaskbarShortcutNavigation.stepWindow(in: [TaskbarShortcutNavigation.WindowEntry<Int>](), forward: true))
    }
}
