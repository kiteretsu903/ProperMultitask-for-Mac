import AppKit

// Store a color independently of the system/custom choice so switching back
// to the system accent does not discard the user's custom color.
enum SelectionTintMode: String, CaseIterable {
    case disabled, system, custom
    var title: String {
        switch self {
        case .disabled: return "Disabled"
        case .system: return "System accent"
        case .custom: return "Custom color"
        }
    }
    var settingsHeight: CGFloat {
        switch self {
        case .disabled: return 44
        case .system: return 90
        case .custom: return 140
        }
    }
}

enum SelectionTint {
    static let defaultStrength = 0.20
    static func color(hex: String?) -> NSColor? {
        guard let hex, hex.count == 6, let value = UInt32(hex,radix:16) else { return nil }
        return NSColor(srgbRed:CGFloat((value >> 16) & 255)/255,
                       green:CGFloat((value >> 8) & 255)/255,blue:CGFloat(value & 255)/255,alpha:1)
    }
    static func hex(_ color: NSColor) -> String {
        let rgb = color.usingColorSpace(.sRGB) ?? .systemBlue
        func byte(_ value: CGFloat) -> Int { Int((min(1,max(0,value))*255).rounded()) }
        return String(format:"%02X%02X%02X",byte(rgb.redComponent),byte(rgb.greenComponent),byte(rgb.blueComponent))
    }
    static func strength(_ value: Double) -> Double { value.isFinite ? min(1,max(0,value)) : defaultStrength }
}

extension Settings {
    var selectionTintMode: SelectionTintMode {
        get {
            if let raw = defaults.string(forKey:"selectionTintMode"), let mode = SelectionTintMode(rawValue:raw) { return mode }
            return defaults.object(forKey:"selectionUsesSystemColor") as? Bool == false ? .custom : .system
        }
        set { defaults.set(newValue.rawValue,forKey:"selectionTintMode"); changed?() }
    }
    var selectionCustomColor: String {
        get {
            let saved = defaults.string(forKey:"selectionCustomColor")
            return SelectionTint.color(hex:saved) != nil ? saved! : SelectionTint.hex(.controlAccentColor)
        }
        set {
            guard SelectionTint.color(hex:newValue) != nil else { return }
            defaults.set(newValue.uppercased(),forKey:"selectionCustomColor"); changed?()
        }
    }
    var selectionStrength: Double {
        get { SelectionTint.strength(defaults.object(forKey:"selectionStrength") as? Double ?? SelectionTint.defaultStrength) }
        set { defaults.set(SelectionTint.strength(newValue),forKey:"selectionStrength"); changed?() }
    }
}
