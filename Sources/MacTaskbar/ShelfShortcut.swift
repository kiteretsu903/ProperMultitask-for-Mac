import AppKit
import Carbon

enum ShelfShortcutMode: String, Codable, CaseIterable {
    case custom, doubleTapRightCommand
    var title: String {
        switch self {
        case .custom: return "Custom shortcut"
        case .doubleTapRightCommand: return "Double-tap Right ⌘"
        }
    }
}

struct ShelfShortcut: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt64
    let keyName: String
    init(keyCode: UInt32, modifiers: UInt64, keyName: String) {
        self.keyCode = keyCode; self.modifiers = modifiers; self.keyName = keyName
    }
    static let defaultBinding = Self(keyCode:118,modifiers:0,keyName:"F4")
    static let modifierMask = NSEvent.ModifierFlags([.control,.option,.shift,.command]).rawValue
    static let functionKeys: [UInt32:String] = [122:"F1",120:"F2",99:"F3",118:"F4",96:"F5",97:"F6",98:"F7",100:"F8",101:"F9",109:"F10",103:"F11",111:"F12",105:"F13",107:"F14",113:"F15",106:"F16",64:"F17",79:"F18",80:"F19",90:"F20"]
    var valid: Bool {
        return keyCode < 128 && modifiers & ~UInt64(Self.modifierMask) == 0 &&
            (modifiers & UInt64(NSEvent.ModifierFlags([.control,.option,.command]).rawValue) != 0 || Self.functionKeys[keyCode] != nil)
    }
    var title: String {
        let flags = NSEvent.ModifierFlags(rawValue:UInt(modifiers))
        return (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "") +
            (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + keyName
    }
    var carbonModifiers: UInt32 {
        let flags = NSEvent.ModifierFlags(rawValue:UInt(modifiers))
        return (flags.contains(.control) ? UInt32(controlKey) : 0) | (flags.contains(.option) ? UInt32(optionKey) : 0) |
            (flags.contains(.shift) ? UInt32(shiftKey) : 0) | (flags.contains(.command) ? UInt32(cmdKey) : 0)
    }
    @MainActor static func name(_ code: UInt32) -> String {
        if let name = functionKeys[code] { return name }
        if code == 49 { return "Space" }
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source,kTISPropertyUnicodeKeyLayoutData) else { return "Key \(code)" }
        let data = unsafeBitCast(property,to:CFData.self)
        let layout = UnsafeRawPointer(CFDataGetBytePtr(data)).assumingMemoryBound(to:UCKeyboardLayout.self)
        var dead: UInt32 = 0, length = 0, characters = [UniChar](repeating:0,count:8)
        let result = UCKeyTranslate(layout,UInt16(code),UInt16(kUCKeyActionDisplay),0,UInt32(LMGetKbdType()),UInt32(kUCKeyTranslateNoDeadKeysMask),&dead,8,&length,&characters)
        return result == noErr && length > 0 ? String(utf16CodeUnits:characters,count:length).uppercased() : "Key \(code)"
    }
}

extension Settings {
    var shelfShortcutEnabled: Bool {
        get { defaults.bool(forKey:"shelfShortcutEnabled") }
        set { defaults.set(newValue,forKey:"shelfShortcutEnabled"); changed?() }
    }
    var shelfShortcutMode: ShelfShortcutMode {
        get { defaults.string(forKey:"shelfShortcutMode").flatMap(ShelfShortcutMode.init(rawValue:)) ?? .custom }
        set { defaults.set(newValue.rawValue,forKey:"shelfShortcutMode"); changed?() }
    }
    @MainActor var shelfShortcut: ShelfShortcut? {
        get {
            guard let data = defaults.data(forKey:"shelfShortcut") else { return .defaultBinding }
            do {
                let value = try JSONDecoder().decode(ShelfShortcut.self,from:data)
                guard value.valid else {
                    NSLog("Invalid shelfShortcut stored in UserDefaults")
                    return nil
                }
                return value
            } catch {
                NSLog("Failed to decode shelfShortcut from UserDefaults: %@", error.localizedDescription)
                return nil
            }
        }
        set {
            if let newValue {
                precondition(newValue.valid)
                defaults.set(try! JSONEncoder().encode(newValue),forKey:"shelfShortcut")
            } else { defaults.removeObject(forKey:"shelfShortcut") }
            changed?()
        }
    }
}
