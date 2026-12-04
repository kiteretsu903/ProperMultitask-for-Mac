import AppKit
import SwiftUI

@MainActor private struct ShelfShortcutRecorderContent: View {
    let title: String
    let recording: Bool
    let value: String
    let enabled: Bool
    let focusRequest: Int
    let begin: () -> Void
    @FocusState private var focused: Bool
    var body: some View {
        Button(title,action:begin)
            .buttonStyle(.bordered).focused($focused).disabled(!enabled)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .accessibilityIdentifier("shelf-shortcut-recorder")
            .accessibilityLabel("App Panel shortcut")
            .accessibilityValue(recording ? "Recording" : value)
            .onChange(of:focusRequest) { _, _ in focused = true }
    }
}
@MainActor private final class ShelfShortcutRecorderHost: NSHostingView<ShelfShortcutRecorderContent> {
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
}

@MainActor struct ShelfShortcutRecorder: NSViewRepresentable {
    let value: ShelfShortcut?
    let changed: (ShelfShortcut) -> Void
    let recordingChanged: (Bool) -> Void
    func makeNSView(context:Context) -> ShelfShortcutRecordingControl { ShelfShortcutRecordingControl() }
    func updateNSView(_ control:ShelfShortcutRecordingControl,context:Context) {
        control.changed = changed; control.recordingChanged = recordingChanged
        control.synchronize(value:value,enabled:context.environment.isEnabled)
    }
}

/// SwiftUI authors the complete visible button. This public, transparent owner
/// receives commands before menu equivalents while recording a shortcut.
@MainActor final class ShelfShortcutRecordingControl: NSView {
    private let host: ShelfShortcutRecorderHost
    private var currentValue: ShelfShortcut?
    private var enabled = true
    private var invalid = false
    private var focusRequest = 0
    private var recordingGeneration = 0
    private(set) var recording = false
    var value: ShelfShortcut? { get { currentValue } set { currentValue = newValue; render() } }
    var changed: ((ShelfShortcut) -> Void)?
    var recordingChanged: ((Bool) -> Void)?
    private var tokens: [NSObjectProtocol] = []
    var isEnabled: Bool {
        get { enabled }
        set {
            enabled = newValue
            if !newValue { finish(restoreFocus:false) }
            render()
        }
    }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { false }
    override init(frame:NSRect) {
        host = ShelfShortcutRecorderHost(rootView:ShelfShortcutRecorderContent(title:"Choose Shortcut…",recording:false,
            value:"Not set",enabled:true,focusRequest:0,begin:{}))
        super.init(frame:frame)
        setAccessibilityElement(false)
        host.sizingOptions = []; host.frame = bounds; host.autoresizingMask = [.width,.height]; addSubview(host)
        render()
    }
    convenience init() { self.init(frame:.zero) }
    required init?(coder:NSCoder) { fatalError() }
    private func render() {
        let title = invalid ? "Use a modifier or F-key" : recording ? "Press Shortcut…" : value?.title ?? "Choose Shortcut…"
        host.rootView = ShelfShortcutRecorderContent(title:title,recording:recording,value:value?.title ?? "Not set",
            enabled:enabled,focusRequest:focusRequest,begin:{ [weak self] in self?.beginRecording() })
    }
    func synchronize(value:ShelfShortcut?,enabled:Bool) {
        currentValue = value; self.enabled = enabled
        if recording && !enabled {
            // Gate native input immediately. Notify the parent after SwiftUI's
            // update completes, so its registration/model callback cannot
            // publish recursively from updateNSView.
            recording = false; invalid = false; recordingGeneration += 1
            let epoch = recordingGeneration, callback = recordingChanged
            DispatchQueue.main.async { [weak self] in
                if self == nil || self?.recordingGeneration == epoch { callback?(false) }
            }
        }
        render()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        tokens.forEach { NotificationCenter.default.removeObserver($0) }; tokens.removeAll()
        guard let window else { return }
        for name in [NSWindow.didResignKeyNotification,NSWindow.willCloseNotification] {
            tokens.append(NotificationCenter.default.addObserver(forName:name,object:window,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finish(restoreFocus:false) }
            })
        }
        tokens.append(NotificationCenter.default.addObserver(forName:NSApplication.didResignActiveNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(restoreFocus:false) }
        })
    }
    func beginRecording() {
        guard isEnabled, !recording, window?.makeFirstResponder(self) == true else { return }
        recordingGeneration += 1; invalid = false; recording = true; render(); recordingChanged?(true)
    }
    private func finish(restoreFocus:Bool) {
        guard recording else { return }
        recordingGeneration += 1; recording = false; invalid = false
        if restoreFocus, window?.isKeyWindow == true, window?.firstResponder === self { focusRequest += 1 }
        render(); recordingChanged?(false)
    }
    override func resignFirstResponder() -> Bool { finish(restoreFocus:false); return super.resignFirstResponder() }
    override func viewWillMove(toWindow newWindow:NSWindow?) {
        if newWindow !== window { finish(restoreFocus:false) }
        super.viewWillMove(toWindow:newWindow)
    }
    override func keyDown(with event:NSEvent) {
        guard recording else { super.keyDown(with:event); return }
        recordKey(event)
    }
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        guard recording, window?.firstResponder === self else { return super.performKeyEquivalent(with:event) }
        recordKey(event); return true
    }
    private func recordKey(_ event:NSEvent) {
        if event.keyCode == 53 { finish(restoreFocus:true); return }
        let shortcut = ShelfShortcut(keyCode:UInt32(event.keyCode),modifiers:UInt64(event.modifierFlags.rawValue & ShelfShortcut.modifierMask),keyName:ShelfShortcut.name(UInt32(event.keyCode)))
        guard shortcut.valid else { invalid = true; render(); NSSound.beep(); return }
        value = shortcut; changed?(shortcut); finish(restoreFocus:true)
    }
    deinit { tokens.forEach { NotificationCenter.default.removeObserver($0) } }
}
