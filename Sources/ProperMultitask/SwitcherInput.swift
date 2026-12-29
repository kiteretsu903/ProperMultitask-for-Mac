import AppKit
import Carbon.HIToolbox
import TaskbarCore

enum SwitcherCommand: Equatable {
    case step(Int), group(Int), within(Int), arrow(dx: Int, dy: Int)
    case commit, cancel, close, quit, disabled
}

struct SwitcherKeys {
    let triggerKeyCode: Int
    let heldModifiers: CGEventFlags
    let groupModifiers: CGEventFlags
    var closeKeyCode: Int
    var quitKeyCode: Int
    var active = false
    private var consumed = Set<Int>()

    init(
        shortcut: KeyCombo = .commandTabSwitcher,
        closeKeyCode: Int = kVK_ANSI_W,
        quitKeyCode: Int = kVK_ANSI_Q
    ) {
        triggerKeyCode = Int(shortcut.keyCode)
        heldModifiers = Self.cgFlags(for: shortcut.modifiers & KeyCombo.requiredModifierMask)
        groupModifiers = Self.cgFlags(for: shortcut.switcherGroupModifiers)
        self.closeKeyCode = closeKeyCode
        self.quitKeyCode = quitKeyCode
    }

    private static func cgFlags(for mask: UInt64) -> CGEventFlags {
        var flags: CGEventFlags = []
        if (mask & KeyCombo.controlBit) != 0 { flags.insert(.maskControl) }
        if (mask & KeyCombo.optionBit) != 0 { flags.insert(.maskAlternate) }
        if (mask & KeyCombo.shiftBit) != 0 { flags.insert(.maskShift) }
        if (mask & KeyCombo.commandBit) != 0 { flags.insert(.maskCommand) }
        return flags
    }

    mutating func updateActionKeyCodes(close: Int, quit: Int) {
        closeKeyCode = close
        quitKeyCode = quit
    }

    mutating func resetSession() {
        active = false
        consumed.removeAll()
    }

    private func resolveCloseOrQuit(key: Int, event: CGEvent) -> SwitcherCommand? {
        // Option/Control transforms characters (composed glyphs, control codes, or alternate-layer letters).
        // Dispatch W/Q strictly by precomputed layout key codes so unrelated keys cannot accidentally match.
        guard heldModifiers == .maskCommand else {
            if key == closeKeyCode { return .close }
            if key == quitKeyCode { return .quit }
            return nil
        }
        var character: UniChar = 0, count = 0
        event.keyboardGetUnicodeString(maxStringLength: 1, actualStringLength: &count, unicodeString: &character)
        guard count > 0 else { return nil }
        switch UnicodeScalar(character)?.properties.lowercaseMapping {
        case "w": return .close
        case "q": return .quit
        default: return nil
        }
    }

    mutating func handle(_ type: CGEventType, event: CGEvent) -> (consume: Bool, command: SwitcherCommand?) {
        let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        if type == .keyUp { return (consumed.remove(key) != nil, nil) }
        if type == .flagsChanged {
            guard active, !flags.contains(heldModifiers) else { return (false, nil) }
            active = false
            return (false, .commit)
        }
        if !active && consumed.contains(key) && event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            return (true, nil)
        }
        let modifiers = flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
        let direction = flags.contains(.maskShift) ? -1 : 1
        let command: SwitcherCommand
        if key == triggerKeyCode && modifiers.subtracting(.maskShift) == heldModifiers {
            active = true
            command = .step(direction)
        } else {
            guard active else { return (false, nil) }
            if key == kVK_Escape {
                command = .cancel
            } else if key == kVK_LeftArrow && modifiers == groupModifiers {
                command = .group(-1)
            } else if key == kVK_RightArrow && modifiers == groupModifiers {
                command = .group(1)
            } else if key == kVK_LeftArrow && modifiers == heldModifiers {
                command = .arrow(dx: -1, dy: 0)
            } else if key == kVK_RightArrow && modifiers == heldModifiers {
                command = .arrow(dx: 1, dy: 0)
            } else if key == kVK_UpArrow && modifiers == heldModifiers {
                command = .arrow(dx: 0, dy: -1)
            } else if key == kVK_DownArrow && modifiers == heldModifiers {
                command = .arrow(dx: 0, dy: 1)
            } else if key == Int(KeyCombo.switcherCycleKeyCode) && modifiers.subtracting(.maskShift) == heldModifiers {
                command = .within(direction)
            } else {
                active = false
                guard modifiers == heldModifiers, let action = resolveCloseOrQuit(key: key, event: event) else {
                    return (false, .cancel)
                }
                command = action
            }
            if command == .cancel { active = false }
        }
        consumed.insert(key)
        return (true, command)
    }
}

// The keyboard filter must not wait for AppKit, AX, or thumbnail captures.
final class SwitcherInput {
    private let lock = NSLock()
    private var keys: SwitcherKeys
    private var tap: CFMachPort?
    private let deliver: @MainActor (SwitcherCommand) -> Void

    init(
        shortcut: KeyCombo,
        closeKeyCode: Int,
        quitKeyCode: Int,
        deliver: @escaping @MainActor (SwitcherCommand) -> Void
    ) {
        self.keys = SwitcherKeys(shortcut: shortcut, closeKeyCode: closeKeyCode, quitKeyCode: quitKeyCode)
        self.deliver = deliver
    }

    func update(shortcut: KeyCombo, closeKeyCode: Int, quitKeyCode: Int) {
        lock.withLock {
            keys = SwitcherKeys(shortcut: shortcut, closeKeyCode: closeKeyCode, quitKeyCode: quitKeyCode)
        }
    }

    func updateActionKeyCodes(close: Int, quit: Int) {
        lock.withLock {
            keys.updateActionKeyCodes(close: close, quit: quit)
        }
    }

    func start() -> Bool {
        let mask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { _, type, event, context in
                let input = Unmanaged<SwitcherInput>.fromOpaque(context!).takeUnretainedValue()
                return input.receive(type, event) ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            CFMachPortInvalidate(port)
            return false
        }
        tap = port
        let thread = Thread { [self] in
            withExtendedLifetime(self) {
                CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
                CFRunLoopRun()
            }
        }
        thread.name = "app.propermultitask.switcher"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    func stop() {
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
    }

    func cancelSelection() { lock.withLock { keys.active = false } }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.withLock { keys.resetSession() }
            DispatchQueue.main.async { [self] in
                guard let tap else { return }
                if type == .tapDisabledByTimeout { CGEvent.tapEnable(tap: tap, enable: true) }
                deliver(CGEvent.tapIsEnabled(tap: tap) ? .cancel : .disabled)
            }
            return false
        }
        let result = lock.withLock { keys.handle(type, event: event) }
        if let command = result.command {
            DispatchQueue.main.async { [self] in
                if tap != nil { deliver(command) }
            }
        }
        return result.consume
    }
}
