import AppKit
import Carbon.HIToolbox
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
    private func send(_ keys: inout SwitcherKeys, _ type: CGEventType, _ key: Int, _ flags: CGEventFlags,
                      letter: Character? = nil) -> (consume: Bool, command: SwitcherCommand?) {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: type == .keyDown)!
        event.flags = flags
        if let letter {
            var unit = String(letter).utf16.first!
            event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
        }
        return keys.handle(type, event: event)
    }

    func testCommandReleaseEscapeAndConsumedKeyPairs() {
        var keys = SwitcherKeys()
        XCTAssertFalse(send(&keys, .keyDown, kVK_ANSI_Q, .maskCommand).consume)
        XCTAssertEqual(send(&keys, .keyDown, kVK_Tab, [.maskCommand, .maskShift]).command, .step(-1))
        XCTAssertEqual(send(&keys, .flagsChanged, kVK_Command, .maskShift).command, .commit)
        XCTAssertTrue(send(&keys, .keyUp, kVK_Tab, []).consume)
        XCTAssertEqual(send(&keys, .keyDown, kVK_Tab, .maskCommand).command, .step(1))
        XCTAssertEqual(send(&keys, .keyDown, kVK_Escape, .maskCommand).command, .cancel)
        XCTAssertNil(send(&keys, .flagsChanged, kVK_Command, []).command)
    }

    func testOptionTabAndCustomShortcutsLeaveNativeCommandTabUntouchedAndMapHeldModifiers() {
        var optionKeys = SwitcherKeys(shortcut: .optionTabSwitcher)
        XCTAssertFalse(send(&optionKeys, .keyDown, kVK_Tab, .maskCommand).consume)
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

        let ctrlOptSpace = KeyCombo(keyCode: UInt32(kVK_Space), modifiers: KeyCombo.controlBit | KeyCombo.optionBit, keyName: "Space")
        var customKeys = SwitcherKeys(shortcut: ctrlOptSpace)
        XCTAssertFalse(send(&customKeys, .keyDown, kVK_Tab, .maskCommand).consume)
        XCTAssertEqual(send(&customKeys, .keyDown, kVK_Space, [.maskControl, .maskAlternate]).command, .step(1))
        XCTAssertEqual(send(&customKeys, .flagsChanged, kVK_Option, .maskControl).command, .commit)
    }

    @MainActor func testRecorderRejectsReservedKeysAndExistingShortcutTakesPrecedenceOverQuit() throws {
        _ = NSApplication.shared
        let us = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.US"))
        let french = try XCTUnwrap(KeyboardLayout.profile(forInputSourceID: "com.apple.keylayout.French"))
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
        var keys = SwitcherKeys(shortcut: optA, closeKeyCode: Int(frenchActions.close), quitKeyCode: Int(frenchActions.quit))
        XCTAssertEqual(send(&keys, .keyDown, kVK_ANSI_A, .maskAlternate).command, .step(1))
        XCTAssertEqual(send(&keys, .keyDown, kVK_ANSI_A, .maskAlternate).command, .step(1))
        XCTAssertEqual(send(&keys, .keyDown, kVK_ANSI_Z, .maskAlternate).command, .close)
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
    }

    func testFirstTabPrefersAnotherWindowAndNextTabCanReachWindowlessApp() throws {
        let current = item(1, "Browser"), previous = item(2, "Editor", canPreview: false)
        let app = SwitcherItem(id: .application(.current), bundle: "Music", appName: "Music", title: "Music",
                               size: CGSize(width: 1, height: 1), statuses: [], canPreview: false)
        var session = try XCTUnwrap(SwitcherSession(recent: [current, app, previous], current: current.id,
            direction: 1, screen: CGSize(width: 1440, height: 900), previewHeight: Settings.defaultSwitcherHeight))
        XCTAssertEqual(session.items[session.selected].id, previous.id)
        session.navigate(.step(1))
        XCTAssertEqual(session.items[session.selected].id, app.id)
    }

    func testFirstTabSelectsWindowlessAppWhenOnlyWindowIsCurrent() throws {
        let current = item(1, "Browser")
        let app = SwitcherItem(id: .application(.current), bundle: "Music", appName: "Music", title: "Music",
                               size: CGSize(width: 1, height: 1), statuses: [], canPreview: false)
        let session = try XCTUnwrap(SwitcherSession(recent: [current, app], current: current.id,
            direction: 1, screen: CGSize(width: 1440, height: 900), previewHeight: Settings.defaultSwitcherHeight))
        XCTAssertEqual(session.items[session.selected].id, app.id)
    }

    func testSelectionAnnouncementUsesVisualOrderAndWindowState() throws {
        let current = item(1, "Browser")
        let target = SwitcherItem(id: item(2, "Editor").id, bundle: "Editor", appName: "Editor",
                                  title: "Draft", size: current.size, statuses: ["Minimized", "Hidden"], canPreview: false)
        var session = try XCTUnwrap(SwitcherSession(recent: [current, target, item(3, "Browser")], current: current.id,
            direction: 1, screen: CGSize(width: 1440, height: 900), previewHeight: Settings.defaultSwitcherHeight))
        XCTAssertEqual(session.selectionAnnouncement, "Editor, Draft, Minimized, Hidden, " + L10n.fmt("%lld of %lld", 3, 3))
        session.navigate(.step(1))
        XCTAssertEqual(session.selectionAnnouncement, "Browser, 1, " + L10n.fmt("%lld of %lld", 1, 3))
    }

    func testOversizedGroupWrapsWithoutDroppingWindowsAndSupportsVerticalNavigation() throws {
        let items = (0..<40).map { item(UInt32($0),$0 < 36 ? "Editor" : "Browser") }
        var session = try XCTUnwrap(SwitcherSession(recent:items,current:nil,direction:1,screen:CGSize(width:1024,height:768),previewHeight:Settings.defaultSwitcherHeight))
        let layout = session.layout
        XCTAssertGreaterThan(layout.document.height,layout.viewport.height)
        XCTAssertEqual(layout.plates.flatMap(\.range),Array(items.indices))
        session.navigate(.arrow(dx:0,dy:1))
        XCTAssertGreaterThan(layout.frames[session.selected].minY,layout.frames[0].minY)
        session.navigate(.arrow(dx:0,dy:-1))
        XCTAssertEqual(session.selected,0)
    }

    func testUnavailableGroupsWrapAndRetainEveryTarget() {
        let items = (1...33).map { item(UInt32($0),"Editor",canPreview:false) }
        let layout = SwitcherLayout(items:items,screen:CGSize(width:800,height:600),previewHeight:Settings.defaultSwitcherHeight)
        XCTAssertGreaterThan(layout.document.height,layout.viewport.height)
        XCTAssertEqual(layout.plates.flatMap(\.range),Array(items.indices))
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
        let expectedOrder: [SwitcherID] = [.window(w2.identity), .window(w3.identity), .window(w4.identity), .window(w1.identity)]
        XCTAssertEqual(controller.windowSwitcher.recent, expectedOrder)

        // Recording pauses input without resetting MRU.
        controller.recordShortcut(true)
        XCTAssertEqual(controller.windowSwitcher.recent, expectedOrder)
        controller.recordShortcut(false)
        XCTAssertEqual(controller.windowSwitcher.recent, expectedOrder)

        // A scan started while disabled cannot seed the new session.
        controller.settings.windowSwitcherEnabled = false
        XCTAssertTrue(controller.windowSwitcher.recent.isEmpty)

        controller.scanInFlight = true
        _ = controller.refreshSchedule.begin()
        let staleRevision = controller.inventoryRevision
        controller.settings.windowSwitcherEnabled = true
        XCTAssertTrue(controller.windowSwitcher.recent.isEmpty)
        XCTAssertFalse(controller.acceptScan(initialScan, spaceRevision: controller.spaceRevision, inventoryRevision: staleRevision, feedbackRevision: controller.focusFeedbackRevision))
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

        let reseedScan = WindowScan(
            windows: [w1, w2, w4],
            successfulPIDs: [101, 102, 104], runningPIDs: [101, 102, 104],
            activeSpaces: [:], confirmedClosed: [w3.identity], serverWindowIDs: [101, 102, 104],
            fullscreenSurfaces: [surface(w4), surface(w2), surface(w1)], frontPID: nil, presentingPID: nil
        )
        XCTAssertTrue(controller.acceptScan(reseedScan, spaceRevision: controller.spaceRevision, inventoryRevision: controller.inventoryRevision, feedbackRevision: controller.focusFeedbackRevision))
        XCTAssertEqual(controller.windowSwitcher.recent, [.window(w1.identity), .window(w4.identity), .window(w2.identity)])
    }
}
