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

    @MainActor static func displayName(forKeyCode code: UInt32) -> String {
        if let name = functionKeys[code] { return name }
        if let name = specialKeyNames[code] { return name }
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return "Key \(code)"
        }
        let data = unsafeBitCast(property, to: CFData.self)
        let layout = UnsafeRawPointer(CFDataGetBytePtr(data)).assumingMemoryBound(to: UCKeyboardLayout.self)
        var dead: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let result = UCKeyTranslate(
            layout,
            UInt16(code),
            UInt16(kUCKeyActionDisplay),
            0,
            UInt32(LMGetKbdType()),
            UInt32(kUCKeyTranslateNoDeadKeysMask),
            &dead,
            8,
            &length,
            &characters
        )
        guard result == noErr, length > 0 else { return "Key \(code)" }
        let translated = String(utf16CodeUnits: characters, count: length).trimmingCharacters(in: .controlCharacters)
        guard !translated.isEmpty else { return "Key \(code)" }
        return translated.uppercased()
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
