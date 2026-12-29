import AppKit
import SwiftUI
import TaskbarCore

@MainActor private struct ShortcutRecorderContent: View {
    let title: String
    let label: String
    let identifier: String
    let boundTitle: String?
    let allowsClear: Bool
    let recording: Bool
    let isWarning: Bool
    let enabled: Bool
    let focusRequest: Int
    let begin: () -> Void
    let clear: () -> Void
    @FocusState private var focused: Bool
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: begin) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 12, weight: recording || boundTitle != nil ? .medium : .regular))
                        .foregroundStyle(textColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .focused($focused)
            .disabled(!enabled)
            .accessibilityIdentifier(identifier)
            .accessibilityLabel(label)
            .accessibilityValue(recording ? L10n.tr("Recording") : (boundTitle ?? L10n.tr("Not set")))

            if allowsClear && boundTitle != nil && !recording {
                Button(action: clear) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(hovered ? Color.primary : Color.secondary)
                        .frame(width: 20, height: 22)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!enabled)
                .onHover { hovered = $0 }
                .padding(.trailing, 4)
                .help(L10n.tr("Clear shortcut"))
                .accessibilityLabel(L10n.tr("Clear shortcut"))
            }
        }
        .frame(height: 26)
        .background {
            Capsule(style: .continuous)
                .fill(backgroundColor)
        }
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(borderColor, lineWidth: recording ? 1.5 : 0.75)
        }
        .opacity(enabled ? 1 : 0.5)
        .onChange(of: focusRequest) { _, _ in focused = true }
    }

    private var textColor: Color {
        if isWarning { return .orange }
        if recording { return .accentColor }
        return boundTitle == nil ? .secondary : .primary
    }

    private var backgroundColor: Color {
        if recording { return Color.accentColor.opacity(0.10) }
        if boundTitle != nil { return Color.primary.opacity(0.06) }
        return Color.primary.opacity(0.035)
    }

    private var borderColor: Color {
        if isWarning { return Color.orange.opacity(0.8) }
        if recording { return Color.accentColor }
        return Color.primary.opacity(boundTitle != nil ? 0.14 : 0.10)
    }
}

@MainActor private final class ShortcutRecorderHost: NSHostingView<ShortcutRecorderContent> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

enum ShortcutRecorderMode {
    case standard
    case windowSwitcher
}

@MainActor struct ShortcutRecorder: NSViewRepresentable {
    let value: KeyCombo?
    let label: String
    let identifier: String
    let keyboardLayout: KeyboardLayoutProfile
    var mode: ShortcutRecorderMode = .standard
    var autoStartToken: Int = 0
    let onChange: (KeyCombo?) -> Void
    let onRecordingChanged: (Bool) -> Void

    func makeNSView(context: Context) -> ShortcutRecordingControl {
        ShortcutRecordingControl()
    }

    func updateNSView(_ control: ShortcutRecordingControl, context: Context) {
        control.onChange = onChange
        control.onRecordingChanged = onRecordingChanged
        control.synchronize(
            value: value,
            label: label,
            identifier: identifier,
            enabled: context.environment.isEnabled,
            keyboardLayout: keyboardLayout,
            mode: mode,
            autoStartToken: autoStartToken
        )
    }
}

/// SwiftUI authors the visible capsule; this transparent AppKit first responder
/// intercepts modifier previews and key equivalents before Settings window commands.
@MainActor final class ShortcutRecordingControl: NSView {
    private enum ValidationFeedback {
        case none
        case useModifierOrFunctionKey
        case useModifierForSwitcher
        case shiftReservedForSwitcher
        case reservedBySystem
        case unsupportedForSwitcher

        var message: String? {
            switch self {
            case .none: return nil
            case .useModifierOrFunctionKey: return L10n.tr("Use a modifier or F-key")
            case .useModifierForSwitcher: return L10n.tr("Hold ⌃, ⌥, or ⌘ + key")
            case .shiftReservedForSwitcher: return L10n.tr("Shift is reserved for reverse")
            case .reservedBySystem: return L10n.tr("Reserved by macOS")
            case .unsupportedForSwitcher: return L10n.tr("Key used by Window Switcher")
            }
        }
    }

    private let host: ShortcutRecorderHost
    private var currentValue: KeyCombo?
    private lazy var keyboardLayout = KeyboardLayout.current()
    private var label = L10n.tr("Shortcut")
    private var enabled = true
    private var mode: ShortcutRecorderMode = .standard
    private var feedback: ValidationFeedback = .none
    private var liveModifiers = ""
    private var focusRequest = 0
    private var recordingGeneration = 0
    private var lastAutoStartToken = 0
    private(set) var recording = false
    var onChange: ((KeyCombo?) -> Void)?
    var onRecordingChanged: ((Bool) -> Void)?
    private var tokens: [NSObjectProtocol] = []

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { false }

    override init(frame: NSRect) {
        host = ShortcutRecorderHost(
            rootView: ShortcutRecorderContent(
                title: L10n.tr("Record Shortcut"),
                label: L10n.tr("Shortcut"),
                identifier: "shortcut-recorder",
                boundTitle: nil,
                allowsClear: true,
                recording: false,
                isWarning: false,
                enabled: true,
                focusRequest: 0,
                begin: {},
                clear: {}
            )
        )
        super.init(frame: frame)
        setAccessibilityElement(false)
        host.sizingOptions = []
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        render()
    }

    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    private var displayedBoundTitle: String? {
        guard let currentValue else { return nil }
        return mode == .windowSwitcher
            ? keyboardLayout.switcherTitle(for: currentValue)
            : keyboardLayout.title(for: currentValue)
    }

    private func render() {
        let boundTitle = displayedBoundTitle
        let title: String
        let isWarning: Bool
        if let message = feedback.message {
            title = message
            isWarning = true
        } else if recording {
            title = liveModifiers.isEmpty ? L10n.tr("Press Shortcut…") : "\(liveModifiers)…"
            isWarning = false
        } else {
            title = boundTitle ?? L10n.tr("Record Shortcut")
            isWarning = false
        }
        host.rootView = ShortcutRecorderContent(
            title: title,
            label: label,
            identifier: accessibilityID,
            boundTitle: boundTitle,
            allowsClear: mode == .standard,
            recording: recording,
            isWarning: isWarning,
            enabled: enabled,
            focusRequest: focusRequest,
            begin: { [weak self] in self?.beginRecording() },
            clear: { [weak self] in self?.clearBinding() }
        )
    }

    private var accessibilityID = "shortcut-recorder"

    func synchronize(
        value: KeyCombo?,
        label: String,
        identifier: String,
        enabled: Bool,
        keyboardLayout: KeyboardLayoutProfile,
        mode: ShortcutRecorderMode = .standard,
        autoStartToken: Int = 0
    ) {
        currentValue = value
        self.label = label
        self.accessibilityID = identifier
        self.enabled = enabled
        self.keyboardLayout = keyboardLayout
        self.mode = mode
        setAccessibilityIdentifier(identifier)
        setAccessibilityLabel(label)
        if recording && !enabled {
            // Gate native input immediately. Notify the parent after SwiftUI's
            // update completes so its registration/model callback cannot publish
            // recursively from updateNSView.
            recording = false
            feedback = .none
            liveModifiers = ""
            recordingGeneration += 1
            let epoch = recordingGeneration
            let callback = onRecordingChanged
            DispatchQueue.main.async { [weak self] in
                if self == nil || self?.recordingGeneration == epoch { callback?(false) }
            }
        }
        render()
        if autoStartToken != lastAutoStartToken {
            lastAutoStartToken = autoStartToken
            if autoStartToken > 0, value == nil, enabled, !recording {
                DispatchQueue.main.async { [weak self] in
                    self?.beginRecording()
                }
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        tokens.forEach { NotificationCenter.default.removeObserver($0) }
        tokens.removeAll()
        guard let window else { return }
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finish(restoreFocus: false) }
            })
        }
        tokens.append(NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(restoreFocus: false) }
        })
    }

    func beginRecording() {
        guard enabled, !recording, window?.makeFirstResponder(self) == true else { return }
        recordingGeneration += 1
        feedback = .none
        liveModifiers = ""
        recording = true
        render()
        onRecordingChanged?(true)
    }

    private func clearBinding() {
        guard enabled else { return }
        if recording { finish(restoreFocus: false) }
        currentValue = nil
        render()
        onChange?(nil)
    }

    private func finish(restoreFocus: Bool) {
        guard recording else { return }
        recordingGeneration += 1
        recording = false
        feedback = .none
        liveModifiers = ""
        if restoreFocus, window?.isKeyWindow == true, window?.firstResponder === self {
            focusRequest += 1
        }
        render()
        onRecordingChanged?(false)
    }

    override func resignFirstResponder() -> Bool {
        finish(restoreFocus: false)
        return super.resignFirstResponder()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { finish(restoreFocus: false) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func flagsChanged(with event: NSEvent) {
        guard recording else {
            super.flagsChanged(with: event)
            return
        }
        feedback = .none
        liveModifiers = KeyCombo.modifierPreview(for: event.modifierFlags)
        render()
    }

    override func keyDown(with event: NSEvent) {
        guard recording else {
            super.keyDown(with: event)
            return
        }
        recordKey(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording, window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        recordKey(event)
        return true
    }

    private func recordKey(_ event: NSEvent) {
        let mods = UInt64(event.modifierFlags.rawValue) & KeyCombo.modifierMask
        if event.keyCode == 53 && (mods == 0 || mode == .standard) {
            finish(restoreFocus: true)
            return
        }
        if mode == .standard, (event.keyCode == 51 || event.keyCode == 117) && mods == 0 {
            currentValue = nil
            onChange?(nil)
            finish(restoreFocus: true)
            return
        }
        let combo = KeyCombo.from(event: event, layout: keyboardLayout)
        switch mode {
        case .standard:
            guard combo.isValid else {
                feedback = .useModifierOrFunctionKey
                render()
                NSSound.beep()
                return
            }
            guard !keyboardLayout.isReservedBySystem(combo) else {
                feedback = .reservedBySystem
                render()
                NSSound.beep()
                return
            }
            onChange?(combo)
            finish(restoreFocus: true)
        case .windowSwitcher:
            switch keyboardLayout.windowSwitcherValidation(for: combo) {
            case .valid:
                onChange?(combo.normalizedForWindowSwitcher())
                finish(restoreFocus: true)
            case .requiresModifier:
                feedback = .useModifierForSwitcher
                render()
                NSSound.beep()
            case .shiftReserved:
                feedback = .shiftReservedForSwitcher
                render()
                NSSound.beep()
            case .reservedBySystem:
                feedback = .reservedBySystem
                render()
                NSSound.beep()
            case .unsupportedKey:
                feedback = .unsupportedForSwitcher
                render()
                NSSound.beep()
            }
        }
    }

    deinit {
        tokens.forEach { NotificationCenter.default.removeObserver($0) }
    }
}
