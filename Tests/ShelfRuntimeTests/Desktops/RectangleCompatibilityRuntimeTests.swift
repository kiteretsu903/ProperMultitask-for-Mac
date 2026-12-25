import AppKit
import XCTest
import TaskbarCore
@testable import MacTaskbar

final class RectangleCompatibilityRuntimeTests: XCTestCase {
    func testAutoRestartSettingPersistsInUserDefaults() {
        let suite = "app.mactaskbar.tests.rectangle-auto-restart." + UUID().uuidString
        let settings = Settings(suite: suite)
        defer { settings.defaults.removePersistentDomain(forName: suite) }

        XCTAssertFalse(settings.autoRestartRectangle)
        settings.autoRestartRectangle = true
        XCTAssertTrue(Settings(suite: suite).autoRestartRectangle)
        settings.autoRestartRectangle = false
        XCTAssertFalse(Settings(suite: suite).autoRestartRectangle)
    }

    @MainActor func testRestartDialogChoicesAndCancelMapping() async throws {
        _ = NSApplication.shared
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        parent.makeKeyAndOrderFront(nil)
        defer { parent.orderOut(nil) }

        let dialog = RectangleCompatibility.restartDialog()
        XCTAssertEqual(dialog.title, L10n.tr("Restart Rectangle to apply the gap?"))
        XCTAssertEqual(dialog.actions.map(\.title), [L10n.tr("Always Restart"), L10n.tr("Restart Once"), L10n.tr("Later")])

        let layoutDialog = RectangleCompatibility.restartDialog(forLayoutHelper: true)
        XCTAssertEqual(layoutDialog.title, L10n.tr("Restart Rectangle to apply changes?"))
        XCTAssertEqual(layoutDialog.actions.map(\.title), [L10n.tr("Always Restart"), L10n.tr("Restart Once"), L10n.tr("Later")])

        let expected: [(AppDialogResponse, RectangleRestartChoice)] = [
            (.action(RectangleRestartChoice.alwaysRestart.rawValue), .alwaysRestart),
            (.action(RectangleRestartChoice.restartOnce.rawValue), .restartOnce),
            (.action(RectangleRestartChoice.later.rawValue), .later),
            (.cancel, .later),
        ]
        for (response, choice) in expected {
            var resolved: RectangleRestartChoice?
            let controller = AppDialogController(dialog: dialog, parent: parent) {
                resolved = RectangleCompatibility.choice(for: $0)
            }
            controller.present()
            XCTAssertEqual(controller.window.parent, parent)
            controller.respond(response)
            XCTAssertEqual(resolved, choice)
        }
    }

    @MainActor func testSettingsNSWindowCommandWRespectsShortcutRecorder() throws {
        _ = NSApplication.shared
        final class Delegate: NSObject, NSWindowDelegate {
            var shouldCloseCalls = 0
            func windowShouldClose(_ sender: NSWindow) -> Bool {
                shouldCloseCalls += 1
                return false
            }
        }

        let delegate = Delegate()
        let window = SettingsNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.delegate = delegate
        let recorder = ShortcutRecordingControl(frame: NSRect(x: 10, y: 10, width: 180, height: 32))
        var recordedShortcut: KeyCombo?
        recorder.onChange = { recordedShortcut = $0 }
        window.contentView?.addSubview(recorder)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        let cmdW = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "w",
            charactersIgnoringModifiers: "w",
            isARepeat: false,
            keyCode: 13
        ))
        let cmdWCaps = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command, .capsLock],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "w",
            charactersIgnoringModifiers: "w",
            isARepeat: false,
            keyCode: 13
        ))
        let optCmdK = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.option, .command],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "k",
            charactersIgnoringModifiers: "k",
            isARepeat: false,
            keyCode: 40
        ))

        XCTAssertTrue(window.performKeyEquivalent(with: cmdW))
        XCTAssertEqual(delegate.shouldCloseCalls, 1)
        XCTAssertTrue(window.performKeyEquivalent(with: cmdWCaps))
        XCTAssertEqual(delegate.shouldCloseCalls, 2)

        recorder.beginRecording()
        XCTAssertTrue(recorder.recording)
        // Reserved Cmd+W must NOT close SettingsNSWindow and stays in recording mode without committing.
        XCTAssertTrue(window.performKeyEquivalent(with: cmdW))
        XCTAssertEqual(delegate.shouldCloseCalls, 2)
        XCTAssertNil(recordedShortcut)
        XCTAssertTrue(recorder.recording)

        // Valid combination commits and exits recording.
        XCTAssertTrue(window.performKeyEquivalent(with: optCmdK))
        XCTAssertEqual(delegate.shouldCloseCalls, 2)
        XCTAssertEqual(recordedShortcut?.keyCode, 40)
        XCTAssertFalse(recorder.recording)
    }
}
