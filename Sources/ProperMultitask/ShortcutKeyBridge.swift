import AppKit
import Carbon
import TaskbarCore

@MainActor enum KeyboardLayout {
    static let inputSourceChangedNotification = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)

    static func current() -> KeyboardLayoutProfile {
        if let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
           let layout = profile(from: source) {
            return layout
        }
        if let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
           let layout = profile(from: source) {
            return layout
        }
        return KeyboardLayoutProfile(identifier: "fallback", plainCharacters: [:], commandCharacters: [:])
    }

    static func profile(from source: TISInputSource) -> KeyboardLayoutProfile? {
        let keyboardType = UInt32(LMGetKbdType())
        guard let translated = translateTable(from: source, keyboardType: keyboardType) else { return nil }
        let sourceID = stringProperty(kTISPropertyInputSourceID, from: source) ?? "unknown"
        return KeyboardLayoutProfile(
            identifier: "\(sourceID)#\(keyboardType)",
            plainCharacters: translated.plain,
            commandCharacters: translated.command
        )
    }

    private static func translateTable(
        from source: TISInputSource,
        keyboardType: UInt32
    ) -> (plain: [UInt32: String], command: [UInt32: String])? {
        withUnicodeLayout(from: source) { layout in
            var plain: [UInt32: String] = [:]
            var command: [UInt32: String] = [:]
            let cmdState = UInt32(cmdKey >> 8)
            for code: UInt32 in 0..<128 {
                if KeyCombo.modifierKeyCodes.contains(code) ||
                    KeyCombo.functionKeys[code] != nil ||
                    KeyCombo.specialKeyNames[code] != nil {
                    continue
                }
                if let ch = translate(keyCode: code, modifierState: 0, layout: layout, keyboardType: keyboardType) {
                    plain[code] = ch
                }
                if let ch = translate(keyCode: code, modifierState: cmdState, layout: layout, keyboardType: keyboardType) {
                    command[code] = ch
                }
            }
            return (plain, command)
        }
    }

    private static func withUnicodeLayout<T>(
        from source: TISInputSource,
        _ body: (UnsafePointer<UCKeyboardLayout>) -> T
    ) -> T? {
        guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        return withExtendedLifetime(source) {
            let cfValue = Unmanaged<AnyObject>.fromOpaque(property).takeUnretainedValue()
            guard CFGetTypeID(cfValue) == CFDataGetTypeID() else { return nil }
            let data = unsafeBitCast(cfValue, to: CFData.self)
            guard CFDataGetLength(data) >= MemoryLayout<UCKeyboardLayout>.size,
                  let bytes = CFDataGetBytePtr(data) else {
                return nil
            }
            return bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
                body(layout)
            }
        }
    }

    private static func translate(
        keyCode: UInt32,
        modifierState: UInt32,
        layout: UnsafePointer<UCKeyboardLayout>,
        keyboardType: UInt32
    ) -> String? {
        var dead: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let result = UCKeyTranslate(
            layout,
            UInt16(keyCode),
            UInt16(kUCKeyActionDisplay),
            modifierState,
            keyboardType,
            UInt32(kUCKeyTranslateNoDeadKeysMask),
            &dead,
            8,
            &length,
            &characters
        )
        guard result == noErr, length > 0 else { return nil }
        let translated = String(utf16CodeUnits: characters, count: length)
            .trimmingCharacters(in: .controlCharacters)
        return translated.isEmpty ? nil : translated
    }

    private static func stringProperty(_ key: CFString, from source: TISInputSource) -> String? {
        guard let property = TISGetInputSourceProperty(source, key) else { return nil }
        let value = Unmanaged<AnyObject>.fromOpaque(property).takeUnretainedValue()
        return value as? String
    }
}

extension KeyCombo {
    var carbonModifiers: UInt32 {
        var result: UInt32 = 0
        if (modifiers & Self.controlBit) != 0 { result |= UInt32(controlKey) }
        if (modifiers & Self.optionBit) != 0 { result |= UInt32(optionKey) }
        if (modifiers & Self.shiftBit) != 0 { result |= UInt32(shiftKey) }
        if (modifiers & Self.commandBit) != 0 { result |= UInt32(cmdKey) }
        return result
    }

    @MainActor static func from(event: NSEvent, layout: KeyboardLayoutProfile) -> KeyCombo {
        let code = UInt32(event.keyCode)
        let mods = UInt64(event.modifierFlags.rawValue) & modifierMask
        return KeyCombo(
            keyCode: code,
            modifiers: mods,
            keyName: layout.displayKeyName(forKeyCode: code, modifiers: mods)
        )
    }

    static func modifierPreview(for flags: NSEvent.ModifierFlags) -> String {
        let relevant = flags.intersection([.control, .option, .shift, .command])
        return (relevant.contains(.control) ? "⌃" : "") +
            (relevant.contains(.option) ? "⌥" : "") +
            (relevant.contains(.shift) ? "⇧" : "") +
            (relevant.contains(.command) ? "⌘" : "")
    }
}

/// Let AppKit match localized equivalents without installing an application-wide menu.
/// Keep the original command separate because AppKit can remap a menu item's keyEquivalent.
@MainActor final class LocalKeyEquivalentMenu: NSObject {
    private static let shared = LocalKeyEquivalentMenu()
    private let menu = NSMenu()
    private var matched: String?

    private override init() {
        super.init()
        menu.autoenablesItems = false
        for key in ["f", "n", "w", "b", "i", "e", "X", "=", "+", "-", "0", "z", "Z", "x", "c", "v", "a"] {
            let item = NSMenuItem(title: "", action: #selector(match(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = key == "X" || key == "Z" ? [.command, .shift] : .command
            item.representedObject = key
            item.target = self
            menu.addItem(item)
        }
    }

    @objc private func match(_ sender: NSMenuItem) {
        matched = sender.representedObject as? String
    }

    static func command(for event: NSEvent) -> String? {
        guard event.modifierFlags.contains(.command) else { return nil }
        shared.matched = nil
        _ = shared.menu.performKeyEquivalent(with: event)
        return shared.matched
    }

    static func performStandardEdit(with event: NSEvent, on editor: NSTextView) -> Bool {
        switch command(for: event) {
        case "z": editor.undoManager?.undo()
        case "Z": editor.undoManager?.redo()
        case "x": editor.cut(nil)
        case "c": editor.copy(nil)
        case "v": editor.paste(nil)
        case "a": editor.selectAll(nil)
        default: return false
        }
        return true
    }
}
