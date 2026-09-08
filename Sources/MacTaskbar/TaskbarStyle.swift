import AppKit
import TaskbarCore

enum TaskbarSize: Int, CaseIterable {
    case xs, s, m, l, xl, xxl
    var title: String { ["XS","S","M","L","XL","XXL"][rawValue] }
    var scale: CGFloat { [0.875,1,1.125,1.25,1.5,1.75][rawValue] }
}

typealias TaskbarMetrics = TaskbarSpacing

enum TaskbarEffect: Int, CaseIterable {
    case standardBlur, frosted
    var title: String { self == .frosted ? "Frosted" : "Standard blur" }
    var allowsTint: Bool { self == .standardBlur }
}

enum TaskbarLayout: Int, CaseIterable {
    case continuous, floating
    var title: String { self == .floating ? "Floating capsules" : "Continuous bar" }
    var isFloating: Bool { self == .floating }
    func cornerRadius(for size: CGSize) -> CGFloat {
        size.height * (abs(size.width-size.height) < 2 ? 0.5 : 0.375)
    }
}

// Resolve effect and layout once. All taskbar controls consume this same style;
// their edge, content and interaction implementations do not branch by mode.
struct TaskbarStyle: Equatable {
    static let panelCornerRadius: CGFloat = 24
    var effect: TaskbarEffect = .frosted
    var layout: TaskbarLayout = .continuous
    var dark = true
    var tintOpacity: Double = 0
    var size: TaskbarSize = .s
    var floatingGap: CGFloat = TaskbarSpacing.defaultGap
    var capsuleGap: CGFloat = TaskbarSpacing.defaultCapsuleGap
    var metrics: TaskbarMetrics {
        TaskbarMetrics(scale: size.scale,gap: floatingGap,spacing: layout.isFloating ? capsuleGap : floatingGap)
    }

    var appearance: NSAppearance? { NSAppearance(named: dark ? .darkAqua : .aqua) }
    var tintColor: NSColor { (dark ? NSColor.black : .white).withAlphaComponent(effect.allowsTint ? tintOpacity : 0) }
    var controlMaterial: NSVisualEffectView.Material? { .menu }
    var barMaterial: NSVisualEffectView.Material? { layout.isFloating ? nil : (effect == .frosted ? .hudWindow : .menu) }
    var controlTint: NSColor { tintColor }
    var shadowOpacity: Float { dark ? 0.14 : 0.07 }
    func interactionFill(selected: Bool, pressed: Bool, hovered: Bool) -> NSColor {
        let alpha = effect == .frosted ? 0 : (selected || pressed ? 0.12 : (hovered ? 0.07 : 0.025))
        return (dark ? NSColor.white : .black).withAlphaComponent(alpha)
    }
}

extension Settings {
    // Preserve the existing preference keys and legacy Glass migration.
    var effect: TaskbarEffect {
        get { frosted ? .frosted : .standardBlur }
        set { frosted = newValue == .frosted }
    }
    var layout: TaskbarLayout {
        get { floatingCapsules ? .floating : .continuous }
        set { floatingCapsules = newValue.isFloating }
    }
    var style: TaskbarStyle { TaskbarStyle(effect: effect,layout: layout,dark: dark,tintOpacity: backgroundOpacity,size: barSize,floatingGap: floatingGap,capsuleGap: floatingCapsuleGap) }
}
