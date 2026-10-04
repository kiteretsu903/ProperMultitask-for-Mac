import AppKit
import SwiftUI

@MainActor struct ShelfShortcutRecorder: NSViewRepresentable {
    let value: ShelfShortcut?
    let changed: (ShelfShortcut) -> Void
    let recordingChanged: (Bool) -> Void
    func makeNSView(context: Context) -> ShelfShortcutRecordButton { ShelfShortcutRecordButton() }
    func updateNSView(_ button: ShelfShortcutRecordButton, context: Context) {
        button.value = value; button.changed = changed; button.recordingChanged = recordingChanged
        if !button.recording { button.title = value?.title ?? "Choose Shortcut…" }
    }
}

@MainActor final class ShelfShortcutRecordButton: NSButton {
    var value: ShelfShortcut?
    var changed: ((ShelfShortcut) -> Void)?
    var recordingChanged: ((Bool) -> Void)?
    private(set) var recording = false
    private var tokens: [NSObjectProtocol] = []
    override init(frame: NSRect) {
        super.init(frame:frame); bezelStyle = .rounded; target = self; action = #selector(record)
        setAccessibilityIdentifier("shelf-shortcut-recorder"); setAccessibilityLabel("App Panel shortcut")
    }
    convenience init() { self.init(frame:.zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        tokens.forEach { NotificationCenter.default.removeObserver($0) }; tokens = []
        guard let window else { return }
        for name in [NSWindow.didResignKeyNotification,NSWindow.willCloseNotification] {
            tokens.append(NotificationCenter.default.addObserver(forName:name,object:window,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.recording == true { self?.finish() } }
            })
        }
        tokens.append(NotificationCenter.default.addObserver(forName:NSApplication.didResignActiveNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.recording == true { self?.finish() } }
        })
    }
    @objc private func record() {
        recording = true; title = "Press Shortcut…"; recordingChanged?(true)
        window?.makeFirstResponder(self)
    }
    private func finish() {
        recording = false; title = value?.title ?? "Choose Shortcut…"; recordingChanged?(false)
    }
    override func resignFirstResponder() -> Bool { if recording { finish() }; return super.resignFirstResponder() }
    override func viewWillMove(toWindow newWindow: NSWindow?) { if newWindow == nil && recording { finish() }; super.viewWillMove(toWindow:newWindow) }
    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with:event); return }
        recordKey(event)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording, window?.firstResponder === self else { return super.performKeyEquivalent(with:event) }
        recordKey(event)
        return true
    }
    private func recordKey(_ event: NSEvent) {
        if event.keyCode == 53 { finish(); return }
        let shortcut = ShelfShortcut(keyCode:UInt32(event.keyCode),modifiers:UInt64(event.modifierFlags.rawValue & ShelfShortcut.modifierMask),keyName:ShelfShortcut.name(UInt32(event.keyCode)))
        guard shortcut.valid else { title = "Use a modifier or F-key"; NSSound.beep(); return }
        value = shortcut; changed?(shortcut); finish()
    }
    deinit { tokens.forEach { NotificationCenter.default.removeObserver($0) } }
}
