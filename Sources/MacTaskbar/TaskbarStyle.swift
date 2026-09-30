import AppKit
import TaskbarCore

enum TaskbarSize: Int, CaseIterable {
    case xs, s, m, l, xl, xxl
    var title: String { ["XS","S","M","L","XL","XXL"][rawValue] }
    var textCompensation: CGFloat { self == .xs || self == .s || self == .m ? 1.25 : 1 }
    var scale: CGFloat { [0.7,0.8,0.9,1.25,1.5,1.75][rawValue] }
}

typealias TaskbarMetrics = TaskbarSpacing

enum TaskbarLayout: Int, CaseIterable {
    case continuous, floating
    var title: String { self == .floating ? "Floating capsules" : "Continuous bar" }
    var isFloating: Bool { self == .floating }
    func cornerRadius(for size: CGSize, roundedSquare: Bool = false) -> CGFloat {
        size.height * (!roundedSquare && abs(size.width-size.height) < 2 ? 0.5 : 0.375)
    }
}

enum SurfaceRenderingMode: String {
    case normal, liquidGlass
    static var supportsLiquidGlass: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }
    var resolved: Self { self == .liquidGlass && !Self.supportsLiquidGlass ? .normal : self }
}

// Normal mode draws SDR; Liquid Glass leaves native material rendering to macOS.
struct TaskbarStyle: Equatable {
    var layout: TaskbarLayout = .continuous
    var dark = true
    var tintOpacity: Double = 0
    var size: TaskbarSize = .s
    var floatingGap: CGFloat = TaskbarSpacing.defaultGap
    var capsuleGap: CGFloat = TaskbarSpacing.defaultCapsuleGap
    var edgeToEdgeAppIcons = false
    var renderingMode: SurfaceRenderingMode = .normal
    var usesLiquidGlass: Bool { renderingMode.resolved == .liquidGlass }
    var metrics: TaskbarMetrics {
        TaskbarMetrics(scale: size.scale,gap: floatingGap,spacing: capsuleGap)
    }

    var appearance: NSAppearance? { usesLiquidGlass ? nil : NSAppearance(named: dark ? .darkAqua : .aqua) }
    var tintColor: NSColor { usesLiquidGlass ? .clear : (dark ? NSColor.black : .white).withAlphaComponent(tintOpacity) }
    var controlMaterial: NSVisualEffectView.Material? { .hudWindow }
    var barMaterial: NSVisualEffectView.Material? { layout.isFloating ? nil : .hudWindow }
    var controlTint: NSColor { tintColor }
    var shadowOpacity: Float { dark ? 0.14 : 0.07 }
    func interactionFill(pressed: Bool, hovered: Bool) -> NSColor {
        let opacity: CGFloat = pressed ? (dark ? 0.11 : 0.09) :
            hovered ? (dark ? 0.045 : 0.035) : 0
        return (dark ? NSColor.white : .black).withAlphaComponent(opacity)
    }
}

extension Settings {
    var layout: TaskbarLayout {
        get { floatingCapsules ? .floating : .continuous }
        set { floatingCapsules = newValue.isFloating }
    }
    var style: TaskbarStyle {
        let mode = renderingMode.resolved
        let resolvedDark = mode == .liquidGlass ? NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua,.aqua]) == .darkAqua : dark
        return TaskbarStyle(layout: layout,dark: resolvedDark,tintOpacity: backgroundOpacity,size: barSize,floatingGap: floatingGap,capsuleGap: floatingCapsuleGap,edgeToEdgeAppIcons: edgeToEdgeAppIcons,renderingMode: mode)
    }
}
