import AppKit
import Carbon
import TaskbarCore

extension KeyCombo {
    var carbonModifiers: UInt32 {
        var result: UInt32 = 0
        if (modifiers & Self.controlBit) != 0 { result |= UInt32(controlKey) }
        if (modifiers & Self.optionBit) != 0 { result |= UInt32(optionKey) }
        if (modifiers & Self.shiftBit) != 0 { result |= UInt32(shiftKey) }
        if (modifiers & Self.commandBit) != 0 { result |= UInt32(cmdKey) }
        return result
    }

    @MainActor private static func withKeyboardLayout<T>(_ body: (UnsafePointer<UCKeyboardLayout>, UInt32) -> T) -> T? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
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
                body(layout, UInt32(LMGetKbdType()))
            }
        }
    }

    private static func translate(keyCode: UInt32, layout: UnsafePointer<UCKeyboardLayout>, keyboardType: UInt32) -> String? {
        var dead: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let result = UCKeyTranslate(
            layout,
            UInt16(keyCode),
            UInt16(kUCKeyActionDisplay),
            0,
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

    @MainActor static func displayName(forKeyCode code: UInt32) -> String {
        if let name = functionKeys[code] { return name }
        if let name = specialKeyNames[code] { return name }
        let translated = withKeyboardLayout { translate(keyCode: code, layout: $0, keyboardType: $1) } ?? nil
        return translated?.uppercased() ?? "Key \(code)"
    }

    @MainActor static func keyCode(forLowercaseLetter letter: String, fallback: UInt32) -> UInt32 {
        withKeyboardLayout { layout, keyboardType in
            if translate(keyCode: fallback, layout: layout, keyboardType: keyboardType)?.lowercased() == letter {
                return fallback
            }
            for code: UInt32 in 0..<128 where code != fallback && !modifierKeyCodes.contains(code) {
                if translate(keyCode: code, layout: layout, keyboardType: keyboardType)?.lowercased() == letter {
                    return code
                }
            }
            return fallback
        } ?? fallback
    }

    @MainActor static func from(event: NSEvent) -> KeyCombo {
        let code = UInt32(event.keyCode)
        let mods = UInt64(event.modifierFlags.rawValue) & modifierMask
        return KeyCombo(keyCode: code, modifiers: mods, keyName: displayName(forKeyCode: code))
    }

    static func modifierPreview(for flags: NSEvent.ModifierFlags) -> String {
        let relevant = flags.intersection([.control, .option, .shift, .command])
        return (relevant.contains(.control) ? "⌃" : "") +
            (relevant.contains(.option) ? "⌥" : "") +
            (relevant.contains(.shift) ? "⇧" : "") +
            (relevant.contains(.command) ? "⌘" : "")
    }
}
