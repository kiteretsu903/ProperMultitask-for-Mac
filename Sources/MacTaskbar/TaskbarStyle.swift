import AppKit
import TaskbarCore

enum TaskbarSize: Int, CaseIterable {
    case xs, s, m, l, xl, xxl
    var title: String { ["XS","S","M","L","XL","XXL"][rawValue] }
    var textCompensation: CGFloat { self == .xs || self == .s || self == .m ? 1.25 : 1 }
    var scale: CGFloat { [0.7,0.8,0.9,1.25,1.5,1.75][rawValue] }
}

enum TaskbarLayout: Int, CaseIterable {
    case continuous, floating
    var title: String { self == .floating ? L10n.tr("Floating capsules") : L10n.tr("Continuous bar") }
    var isFloating: Bool { self == .floating }
    var defaultOuterMargin: Double { isFloating ? 1 : 3 }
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
    var outerMargin: CGFloat?
    var capsuleGap: CGFloat = TaskbarSpacing.defaultCapsuleGap
    var edgeToEdgeAppIcons = false
    var selectionCustomColor: String?
    var selectionStrength: Double = SelectionTint.defaultStrength
    var renderingMode: SurfaceRenderingMode = .normal
    var followsSystemAppearance = true
    var pointerLight = true
    var vistaEdition: VistaEdition = .modern
    var vistaMark: VistaMark?
    var vistaImage: NSImage?
    var isVista: Bool { vistaMark != nil }
    var launcherHeight: CGFloat { isVista ? metrics.barHeight + 5*size.scale : metrics.controlHeight }
    // Extra transparent headroom is for light only, outside both the hit target and reserved work area.
    var panelHeight: CGFloat { isVista ? launcherHeight + 11*size.scale : metrics.barHeight }
    // The orb projects above the glass and crops at the physical bottom edge.
    var orbDiameter: CGFloat { launcherHeight * 42/34 }
    @MainActor func launcherWidth(showLabel: Bool) -> CGFloat {
        if isVista { return 68*size.scale }
        return showLabel ? TaskButton.titleWidth(L10n.tr("Apps"),fontScale:size.textCompensation)*size.scale : metrics.controlHeight
    }
    var usesLiquidGlass: Bool { renderingMode == .liquidGlass }
    var metrics: TaskbarSpacing {
        TaskbarSpacing(scale: size.scale,gap: outerMargin ?? layout.defaultOuterMargin,spacing: capsuleGap)
    }

    var appearance: NSAppearance? {
        if usesLiquidGlass && followsSystemAppearance { return nil }
        return NSAppearance(named:dark ? .darkAqua : .aqua)
    }
    var tintColor: NSColor { (dark ? NSColor.black : .white).withAlphaComponent(tintOpacity) }
    var selectionColor: NSColor { SelectionTint.color(hex:selectionCustomColor) ?? .controlAccentColor }
    func glassTint(selected: Bool) -> NSColor {
        guard selected else { return tintColor }
        // Keep a faint SDR tone visible when an inactive native glass loses tint.
        let accent = selectionColor.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0, green: 0.478, blue: 1, alpha: 1)
        let a = CGFloat(selectionStrength)*0.28, b = CGFloat(tintOpacity)*(1-a), total = a+b
        let base: CGFloat = dark ? 0 : 1
        return NSColor(srgbRed:(accent.redComponent*a+base*b)/total,
                       green:(accent.greenComponent*a+base*b)/total,
                       blue:(accent.blueComponent*a+base*b)/total,alpha:total)
    }
    var shadowOpacity: Float { dark ? 0.14 : 0.07 }
    func interactionFill(pressed: Bool, hovered: Bool) -> NSColor {
        let opacity: CGFloat
        if usesLiquidGlass {
            opacity = pressed ? (dark ? 0.11 : 0.09) : hovered ? (dark ? 0.045 : 0.035) : 0
        } else {
            opacity = pressed ? (dark ? 0.15 : 0.11) : hovered ? (dark ? 0.08 : 0.06) : 0
        }
        return (dark ? NSColor.white : .black).withAlphaComponent(opacity)
    }
}

extension Settings {
    // Keep the user's standard style for the App Panel, previews and sticky notes.
    var barStyle: TaskbarStyle {
        guard vistaAero else { return style }
        let size = barSize, mark = vistaMark
        return TaskbarStyle(dark:true,size:size,outerMargin:2.5*size.scale,capsuleGap:4*size.scale,
                            renderingMode:.liquidGlass,followsSystemAppearance:false,
                            pointerLight:pointerLight,vistaEdition:vistaEdition,vistaMark:mark,vistaImage:mark == .custom ? vistaImage : nil)
    }
    var barAlignment: TaskbarAlignment { vistaAero ? .left : alignment }
    var layout: TaskbarLayout {
        get { floatingCapsules ? .floating : .continuous }
        set { floatingCapsules = newValue.isFloating }
    }
    var style: TaskbarStyle {
        let mode = renderingMode.resolved
        return TaskbarStyle(layout:layout,dark:dark,tintOpacity:backgroundOpacity,size:barSize,outerMargin:outerMargin,capsuleGap:capsuleGap,edgeToEdgeAppIcons:edgeToEdgeAppIcons,selectionCustomColor:selectionTintMode == .custom ? selectionCustomColor : nil,selectionStrength:selectionTintMode == .disabled ? 0 : selectionStrength,renderingMode:mode,followsSystemAppearance:theme == "system",pointerLight:pointerLight)
    }
}
