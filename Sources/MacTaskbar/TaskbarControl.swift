import AppKit
import SwiftUI

struct TaskbarControlGeometry: Equatable {
    let size: CGSize
    let icon: CGRect
    let title: CGRect
    let badge: CGRect
    let notificationBadge: CGRect
    let titleFont: CGFloat
    let titleBaselineFromCenter: CGFloat?
    let badgeFont: CGFloat
    let notificationBadgeFont: CGFloat
    let isVista: Bool
    let edgeIcon: Bool
    var isStandaloneIcon: Bool { edgeIcon && size.width == size.height }
    let contour: ConcentricCapsule
    let badgeRadius: CGFloat
    static let countBadgeLogicalHeight: CGFloat = 16
    static let utilityCountBadgeGap: CGFloat = 4
    static let utilityCountBadgeTrailingInset: CGFloat = 8
    static let notificationBadgeLogicalHeight: CGFloat = 16
    static func notificationFontSize(forBadgeHeight height: CGFloat) -> CGFloat {
        NotificationBadgeStyle.roundedHalfPoint(max(8, height * 0.64))
    }
    static func textSize(_ text: String, font: NSFont) -> CGSize {
        (text as NSString).size(withAttributes:[.font:font])
    }
    static func titleWidth(_ text: String, fontScale: CGFloat = 1, weight: NSFont.Weight = .medium) -> CGFloat {
        // Preserve the existing two-point title clearance on each side, without
        // constructing a native text control to measure it.
        ceil(textSize(text,font:.systemFont(ofSize:12*fontScale,weight:weight)).width+4)
    }
    static func countWidth(_ count: Int, fontScale: CGFloat = 1) -> CGFloat {
        max(16,ceil(textSize(String(count),font:.monospacedDigitSystemFont(ofSize:11*fontScale,weight:.semibold)).width)+6)
    }
    static func utilityCapsuleWidth(count: Int, showsCount: Bool, style: TaskbarStyle) -> CGFloat {
        let h = style.metrics.controlHeight
        guard showsCount, count >= 1 else { return h }
        let scale = style.size.scale
        let canvasSide = h * 0.65
        let leading = (h - canvasSide) / 2
        let badgeWidth = countWidth(count, fontScale: style.size.textCompensation) * scale
        return max(h, leading + canvasSide + utilityCountBadgeGap * scale + badgeWidth + utilityCountBadgeTrailingInset * scale)
    }
    static func notificationWidth(_ text: String) -> CGFloat {
        guard text.count > 1 else { return notificationBadgeLogicalHeight }
        let fontSize = notificationFontSize(forBadgeHeight: notificationBadgeLogicalHeight)
        return max(notificationBadgeLogicalHeight, ceil(textSize(text, font: .monospacedDigitSystemFont(ofSize: fontSize, weight: .medium)).width) + 8)
    }
    init(size: CGSize, style: TaskbarStyle, text: String, count: Int, showsSingleCount: Bool = false, notificationBadge: String? = nil, compact: Bool, launcher: Bool, appIcon: Bool, roundedSquare: Bool, displayScale: CGFloat) {
        self.size = size
        let scale = style.size.scale, h = size.height
        let hBadge = NotificationBadgeStyle.roundedHalfPoint(Self.notificationBadgeLogicalHeight * scale)
        titleFont = 12*style.size.textCompensation*scale
        badgeFont = 11*style.size.textCompensation*scale
        notificationBadgeFont = Self.notificationFontSize(forBadgeHeight: hBadge)
        isVista = style.isVista
        edgeIcon = style.edgeToEdgeAppIcons && appIcon
        let showsTitle = !compact && !text.isEmpty
        let showsCount = TaskbarControlPresentation.showsCountBadge(count: count, showsSingleCount: showsSingleCount)
        let utilityBadge = launcher && !showsTitle && showsCount
        let canvasSide = h * (launcher ? (showsTitle ? 0.60 : 0.65) : (edgeIcon ? 1 : 0.8))
        let inset = utilityBadge ? (h - canvasSide) / 2 : (edgeIcon ? 0 : h*0.1)
        let minTrailingX = inset + canvasSide + (utilityBadge ? Self.utilityCountBadgeGap : 6)*scale
        let farRight = size.width - (utilityBadge ? Self.utilityCountBadgeTrailingInset : 10)*scale
        let badgeWidth = showsCount ? Self.countWidth(count,fontScale:style.size.textCompensation)*scale : 0
        let badgeHeight = showsCount ? Self.countBadgeLogicalHeight*scale : 0
        let badgeReserve = badgeWidth > 0 ? badgeWidth+4*scale : 0
        var rightEdge = farRight
        if let notif = notificationBadge, !notif.isEmpty {
            let naturalNotifWidth: CGFloat
            if notif.count <= 1 {
                naturalNotifWidth = hBadge
            } else {
                let measured = ceil(Self.textSize(notif, font: .monospacedDigitSystemFont(ofSize: notificationBadgeFont, weight: .medium)).width) + 8 * scale
                naturalNotifWidth = NotificationBadgeStyle.roundedHalfPoint(max(hBadge, measured))
            }
            let availableNotifWidth = farRight-minTrailingX-badgeReserve
            if availableNotifWidth >= 14*scale {
                let w = floor(min(naturalNotifWidth, availableNotifWidth) * 2) / 2
                let badgeY = NotificationBadgeStyle.roundedHalfPoint((h - hBadge) / 2)
                self.notificationBadge = CGRect(x:farRight-w,y:badgeY,width:w,height:hBadge)
                rightEdge = self.notificationBadge.minX-4*scale
            } else {
                self.notificationBadge = .zero
            }
        } else {
            self.notificationBadge = .zero
        }
        badge = (showsCount && rightEdge - badgeWidth >= minTrailingX - 0.01)
            ? CGRect(x:rightEdge-badgeWidth,y:(h-badgeHeight)/2,width:badgeWidth,height:badgeHeight)
            : .zero
        let end = !badge.isEmpty ? badge.minX-8*scale : (!self.notificationBadge.isEmpty ? self.notificationBadge.minX-8*scale : farRight)
        let gap = (launcher ? 5.0 : 6.0)*scale
        let available = max(0,end-inset-canvasSide-gap)
        let font = NSFont.systemFont(ofSize:titleFont,weight:.medium)
        let titleWidth: CGFloat, iconX: CGFloat
        if showsTitle && launcher {
            // The grid's leading clear space exceeds the final "s" bearing by
            // about 8% of its canvas. Exclude that and the truncation allowance.
            let measured = Self.textSize(text,font:font).width
            let gridInset = canvasSide*0.08
            titleWidth = min(available,ceil(measured)+4*scale)
            iconX = (size.width-canvasSide-gap-min(measured,titleWidth)-gridInset)/2
        } else {
            titleWidth = showsTitle ? available : 0
            iconX = !showsTitle && badge.isEmpty && self.notificationBadge.isEmpty ? (size.width-canvasSide)/2 : inset
        }
        // Title and badge spacing reserve the full canvas. Center its opaque face separately.
        let body = style.isVista ? h*16.8/26 : canvasSide * (824 / 1024)
        let padding = !appIcon ? (h-canvasSide)/2 : (edgeIcon ? 0 : ((h-body)/2 * displayScale).rounded()/displayScale)
        let side = h - 2*padding
        icon = CGRect(x:iconX+(canvasSide-side)/2,y:padding,width:side,height:side)
        contour = !appIcon ? .launcher(height:h) : ConcentricCapsule(iconSide:side,padding:padding)
        let lineHeight: CGFloat
        if style.usesLiquidGlass || isVista {
            titleBaselineFromCenter = nil
            lineHeight = Self.textSize(text,font:.systemFont(ofSize:12*style.size.textCompensation,weight:.medium)).height*scale
        } else {
            // Snap the baseline in button coordinates, including fractional control heights.
            let baseline = (h+font.capHeight)/2
            titleBaselineFromCenter = (baseline*displayScale).rounded()/displayScale - h/2
            lineHeight = h
        }
        title = CGRect(x:iconX+canvasSide+gap,y:(h-lineHeight)/2,width:titleWidth,height:lineHeight)
        let outer = style.layout.cornerRadius(for:size,roundedSquare:roundedSquare)
        badgeRadius = badgeHeight*outer/max(1,h)
    }
}

struct TaskbarControlPresentation: Equatable {
    let geometry: TaskbarControlGeometry
    let style: TaskbarStyle
    let icon: NSImage?
    let template: Bool
    let text: String
    let count: Int
    let showsSingleCount: Bool
    let notificationBadge: String?
    let label: String
    let identifier: String
    let enabled: Bool
    let selected: Bool
    let launcher: Bool
    let showsRunningIndicator: Bool
    let pressed: Bool
    let hovered: Bool
    var isOrb: Bool { style.isVista && identifier == "taskbar-app-shelf" }
    var selectionVisible: Bool { selected && !launcher && style.selectionStrength > 0 }
    // The two hosts can change schemes while the last button snapshot is still on screen.
    fileprivate func effectiveStyle(in scheme: ColorScheme) -> TaskbarStyle {
        guard #available(macOS 26,*), style.usesLiquidGlass, style.followsSystemAppearance else { return style }
        guard #unavailable(macOS 27) else { return style }
        var resolved = style
        resolved.dark = scheme == .dark
        return resolved
    }
    var showsCountBadge: Bool { Self.showsCountBadge(count: count, showsSingleCount: showsSingleCount) }
    static func showsCountBadge(count: Int, showsSingleCount: Bool) -> Bool {
        showsSingleCount ? count >= 1 : count > 1
    }
}

@MainActor private final class TaskbarControlState: ObservableObject {
    @Published var value: TaskbarControlPresentation?
    @Published var opticalWidth: CGFloat = 0
    var activate: (() -> Void)?
    func update(_ value: TaskbarControlPresentation, animatedWidth: Bool) {
        guard self.value != value else { return }
        let changedWidth = self.value?.geometry.size.width != value.geometry.size.width
        let animate = self.value != nil && changedWidth && animatedWidth && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) {
            self.value = value
            if !animate && opticalWidth != value.geometry.size.width { opticalWidth = value.geometry.size.width }
        }
        if animate {
            withAnimation(.timingCurve(0.16,1,0.3,1,duration:0.18)) { opticalWidth = value.geometry.size.width }
        }
    }
}

struct TaskbarControlShape: InsettableShape {
    let geometry: TaskbarControlGeometry
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> Self {
        Self(geometry: geometry, insetAmount: insetAmount + amount)
    }

    func path(in rect: CGRect) -> Path {
        let bounds = rect.insetBy(dx: insetAmount, dy: insetAmount)
        return Path(geometry.contour.inset(by: insetAmount).path(in: bounds))
    }
}

// The icon owns the leading corners. Keep the full contour for hit testing.
private struct TaskbarPlateShape: Shape {
    let geometry: TaskbarControlGeometry
    func path(in rect: CGRect) -> Path {
        let outline = TaskbarControlShape(geometry:geometry).path(in:rect)
        guard geometry.edgeIcon else { return outline }
        let start = rect.minX + geometry.icon.midX
        guard rect.maxX > start else { return Path() }
        let trailing = CGRect(x:start,y:rect.minY,width:rect.maxX-start,height:rect.height)
        return outline.intersection(Path(trailing.insetBy(dx:0,dy:-1)))
    }
}

@available(macOS 26, *)
@MainActor private struct TahoeButtonGlass: NSViewRepresentable {
    let makeGlass: @MainActor () -> NSGlassEffectView
    let value: TaskbarControlPresentation

    func makeNSView(context: Context) -> NSGlassEffectView { makeGlass() }

    func updateNSView(_ glass: NSGlassEffectView, context: Context) {
        glass.appearance = value.style.appearance
        glass.cornerRadius = value.geometry.contour.effectiveRadius
        glass.tintColor = value.selectionVisible ? value.style.selectionColor.withAlphaComponent(value.style.selectionStrength) : nil
    }
}

@MainActor private struct TaskbarControlPlate: View {
    let value: TaskbarControlPresentation
    var dragImage = false
    var width: CGFloat?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        Group {
            if value.style.isVista {
                VistaButtonPlate(value:value,dragImage:dragImage)
            } else {
                standardPlate
            }
        }
        .frame(width:width ?? value.geometry.size.width,height:value.geometry.size.height)
        .environment(\.appearsActive,true)
    }

    private var standardPlate: some View {
        let shape = TaskbarPlateShape(geometry:value.geometry)
        let style = value.effectiveStyle(in:colorScheme)
        return Group {
            if dragImage {
                shape.fill(Color(nsColor:.windowBackgroundColor).opacity(0.96))
            } else if style.usesLiquidGlass, #available(macOS 26,*) {
                if let makeGlass = TaskbarGlassAppearance.makeTahoeButtonGlass {
                    TahoeButtonGlass(makeGlass:makeGlass,value:value).id(colorScheme)
                } else {
                    Color.clear.glassEffect(.regular.tint(value.selectionVisible ? Color(nsColor:style.selectionColor.withAlphaComponent(style.selectionStrength)) : nil),in:shape)
                        .id(colorScheme)
                }
            } else if !style.layout.isFloating {
                // Continuous controls share one material and one opacity overlay on the bar.
                Color.clear
            } else if reduceTransparency {
                shape.fill(Color(nsColor:.windowBackgroundColor))
            } else {
                shape.fill(.thinMaterial)
            }
        }
        .overlay {
            if style.usesLiquidGlass {
                shape.fill(Color(nsColor:style.glassTint(selected:value.selectionVisible)))
            } else {
                if style.layout.isFloating || dragImage { shape.fill(Color(nsColor:style.tintColor)) }
                if value.selectionVisible {
                    shape.fill(Color.primary.opacity(style.dark ? 0.14 : 0.10))
                    // Lift subtle tints while retaining enough contrast at maximum strength.
                    shape.fill(Color(nsColor:style.selectionColor).opacity(0.28 * sqrt(style.selectionStrength)))
                }
            }
        }
        .overlay(shape.fill(Color(nsColor:style.interactionFill(pressed:value.pressed,hovered:value.hovered))))
        .overlay {
            if !style.usesLiquidGlass && contrast == .increased {
                shape.stroke(Color.primary.opacity(value.selectionVisible ? 0.70 : 0.32),lineWidth:1)
            }
        }
        .shadow(color:.black.opacity(style.usesLiquidGlass && !style.layout.isFloating ? Double(style.shadowOpacity) : 0),radius:5.5*style.size.scale,y:1.5*style.size.scale)
    }
}

@MainActor private struct TaskbarControlContent: View {
    let value: TaskbarControlPresentation
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        let geometry = value.geometry
        let style = value.effectiveStyle(in:colorScheme)
        ZStack(alignment:.topLeading) {
            if value.isOrb, let mark = value.style.vistaMark {
                let diameter = value.style.orbDiameter
                VistaOrb(choice:mark,custom:value.style.vistaImage)
                    .brightness(value.pressed ? -0.12 : 0)
                    .shadow(color:.black.opacity(0.50),radius:1.2,y:0.4)
                    .scaleEffect(diameter/42)
                    .position(x:geometry.size.width/2,y:diameter/2)
            } else if let icon = value.icon {
                Group {
                    let image = Image(nsImage:icon).resizable().renderingMode(value.template ? .template : .original)
                    if geometry.isStandaloneIcon {
                        image.aspectRatio(contentMode:.fit)
                            .overlay {
                                if value.selectionVisible {
                                    TaskbarControlShape(geometry:geometry)
                                        .stroke(Color(nsColor:value.style.selectionColor).opacity(value.style.selectionStrength),lineWidth:2)
                                        .padding(1)
                                }
                                if value.pressed || value.hovered {
                                    Color(nsColor:style.interactionFill(pressed:value.pressed,hovered:value.hovered))
                                        .mask(image.aspectRatio(contentMode:.fit))
                                }
                            }
                    } else {
                        image.aspectRatio(contentMode:.fit)
                    }
                }.foregroundStyle(style.dark ? Color.white : .black)
                    .frame(width:geometry.icon.width,height:geometry.icon.height)
                    .position(x:geometry.icon.midX,y:geometry.icon.midY)
            }
            if geometry.title.width > 0 {
                Text(value.text).font(.system(size:geometry.titleFont,weight:geometry.isVista ? .regular : .medium))
                    .shadow(color:geometry.isVista ? .black.opacity(0.6) : .clear,radius:0.65,y:0.5)
                    .foregroundStyle(.primary)
                    .lineLimit(1).truncationMode(.tail)
                    .alignmentGuide(VerticalAlignment.center) { dimensions in
                        guard let baseline = geometry.titleBaselineFromCenter else { return dimensions[VerticalAlignment.center] }
                        return dimensions[.firstTextBaseline] - baseline
                    }
                    .frame(width:geometry.title.width,height:geometry.title.height,alignment:.leading)
                    .position(x:geometry.title.midX,y:geometry.title.midY)
            }
            if value.showsCountBadge, !geometry.badge.isEmpty {
                let chipShape = RoundedRectangle(cornerRadius:geometry.badgeRadius,style:.continuous)
                let badgeFill: Color = value.showsSingleCount
                    ? (style.dark ? Color.white.opacity(0.12) : Color.black.opacity(0.07))
                    : (style.dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                let badgeForeground: Color = {
                    if contrast == .increased { return .primary }
                    if value.showsSingleCount {
                        return value.style.usesLiquidGlass || value.style.isVista
                            ? Color(white: style.dark ? 0.94 : 0.16)
                            : .primary
                    }
                    return value.style.usesLiquidGlass || value.style.isVista
                        ? Color(white:style.dark ? 0.84 : 0.36)
                        : .primary
                }()
                BadgeText(text:String(value.count),fontSize:geometry.badgeFont,weight:.semibold)
                    .foregroundStyle(badgeForeground)
                    .frame(width:geometry.badge.width,height:geometry.badge.height)
                    .background(badgeFill,in:chipShape)
                    .overlay(chipShape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.65 : 0),lineWidth:1))
                    .position(x:geometry.badge.midX,y:geometry.badge.midY)
            }
            if let notif = value.notificationBadge, !notif.isEmpty, !geometry.notificationBadge.isEmpty {
                ZStack {
                    Capsule()
                        .fill(NotificationBadgeStyle.fill(dark: style.dark))
                        .shadow(color: NotificationBadgeStyle.inlineShadowColor, radius: NotificationBadgeStyle.inlineShadowRadius, y: NotificationBadgeStyle.inlineShadowY)
                    BadgeText(text:notif,fontSize:geometry.notificationBadgeFont)
                        .foregroundStyle(.white)
                        .padding(.horizontal, notif.count > 1 ? 3 * value.style.size.scale : 0)
                }
                .frame(width: geometry.notificationBadge.width, height: geometry.notificationBadge.height)
                .position(x: geometry.notificationBadge.midX, y: geometry.notificationBadge.midY)
            }
        }.frame(width:geometry.size.width,height:geometry.size.height,alignment:.topLeading)
            .overlay(alignment:.bottom) {
                let offsetX = geometry.icon.midX - geometry.size.width/2
                if value.showsRunningIndicator && geometry.isVista {
                    Capsule().fill(LinearGradient(colors:[Color(white:0.92),Color(red:0.40,green:0.78,blue:1)],startPoint:.top,endPoint:.bottom))
                        .frame(width:geometry.size.height*0.36,height:1.5)
                        .offset(x:offsetX)
                        .shadow(color:Color.cyan.opacity(0.5),radius:2)
                        .shadow(color:.black.opacity(0.55),radius:0.5,y:0.5)
                        .allowsHitTesting(false).accessibilityHidden(true)
                } else if value.showsRunningIndicator {
                    Capsule().fill(Color(.sRGB, white:colorScheme == .dark ? 238.0/255 : 34.0/255,opacity:geometry.edgeIcon ? 0.75 : 1))
                        .frame(width:geometry.size.height * 0.38,height:2)
                        .offset(x:offsetX)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .allowedDynamicRange(.standard).environment(\.appearsActive,true)
    }
}

@MainActor private struct TaskbarControlForeground: View {
    @ObservedObject var state: TaskbarControlState
    var body: some View {
        if let value = state.value {
            Button { state.activate?() } label: {
                Group {
                    if value.isOrb {
                        TaskbarControlContent(value:value)
                    } else {
                        TaskbarControlContent(value:value)
                            .frame(width:state.opticalWidth,height:value.geometry.size.height,alignment:.topLeading)
                            .padding(.vertical, 16)
                            .clipped()
                            .padding(.vertical, -16)
                            .frame(width:value.geometry.size.width,height:value.geometry.size.height,alignment:.topLeading)
                    }
                }
                    .background {
                        if !value.geometry.isStandaloneIcon && !value.style.isVista {
                            TaskbarPlateShape(geometry:value.geometry).fill(Color.white.opacity(1.0/255))
                        }
                    }
                    .contentShape(TaskbarControlShape(geometry:value.geometry))
            }.buttonStyle(.plain).disabled(!value.enabled)
                .accessibilityIdentifier(value.identifier).accessibilityLabel(value.label)
                .accessibilityAddTraits(value.selected ? .isSelected : [])
        }
    }
}
@MainActor private struct TaskbarControlOptics: View {
    @ObservedObject var state: TaskbarControlState
    var body: some View {
        if let value = state.value, !value.geometry.isStandaloneIcon, !value.isOrb {
            TaskbarControlPlate(value:value,width:state.opticalWidth)
                .frame(width:value.geometry.size.width,height:value.geometry.size.height,alignment:.topLeading)
        }
    }
}
@MainActor private final class PassiveTaskbarHost<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor private final class TaskbarShortcutBadgeState: ObservableObject {
    @Published var number: Int = 1
    @Published var dark: Bool = false
    @Published var size: CGFloat = 14
}

@MainActor private struct TaskbarShortcutBadgeView: View {
    @ObservedObject var state: TaskbarShortcutBadgeState
    var body: some View {
        let cornerRadius = max(3.5, state.size * 0.28)
        let fontSize = NotificationBadgeStyle.roundedHalfPoint(state.size * 0.68)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape
                .fill(state.dark ? Color(white: 0.94).opacity(0.96) : Color(white: 0.14).opacity(0.92))
                .shadow(color: .black.opacity(state.dark ? 0.32 : 0.22), radius: 2, y: 1)
            shape
                .strokeBorder(state.dark ? Color.black.opacity(0.14) : Color.white.opacity(0.22), lineWidth: 0.5)
            BadgeText(text:String(state.number),fontSize:fontSize,weight:.bold)
                .foregroundStyle(state.dark ? Color(white: 0.08) : Color.white)
        }
        .frame(width: state.size, height: state.size)
        .accessibilityHidden(true)
    }
}

@MainActor private final class TaskbarShortcutBadgeOverlay: NSView {
    private let state = TaskbarShortcutBadgeState()
    private let host: PassiveTaskbarHost<TaskbarShortcutBadgeView>
    private(set) var displayedNumber: Int?
    private var motionGeneration = 0

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        host = PassiveTaskbarHost(rootView: TaskbarShortcutBadgeView(state: state))
        host.sizingOptions = []
        host.clipsToBounds = false
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = false
        isHidden = true
        setAccessibilityElement(false)
        setAccessibilityHidden(true)
        addSubview(host)
    }

    required init?(coder: NSCoder) { fatalError() }

    func updateLayout(iconFrame: CGRect, containerBounds: CGRect, style: TaskbarStyle) {
        let scale = style.size.scale
        let badgeSize = NotificationBadgeStyle.roundedHalfPoint(max(13, min(16, 14.5 * scale)))
        let x = NotificationBadgeStyle.roundedHalfPoint(max(2.5 * scale, iconFrame.minX - 0.5))
        let y = NotificationBadgeStyle.roundedHalfPoint(min(containerBounds.height - badgeSize - 1.5, iconFrame.maxY - badgeSize + 0.5))
        let targetFrame = NSRect(x: x, y: y, width: badgeSize, height: badgeSize)
        if frame != targetFrame { frame = targetFrame }
        if host.frame != bounds { host.frame = bounds }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            if state.size != badgeSize { state.size = badgeSize }
            if state.dark != style.dark { state.dark = style.dark }
        }
    }

    func setNumber(_ number: Int?, animated: Bool) {
        guard number != displayedNumber else { return }
        motionGeneration &+= 1
        let gen = motionGeneration
        let reduced = !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if let number {
            let wasHidden = isHidden
            let interruptingHide = !isHidden && displayedNumber == nil
            displayedNumber = number
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) { state.number = number }
            isHidden = false
            guard let layer else { return }
            let animate = (wasHidden || interruptingHide) && !reduced
            let startTransform = ScaleFadeMotion.centeredScaleTransform(0.82, in: bounds.size)
            let presentation = animate && interruptingHide ? layer.presentation() : nil
            let fromOpacity = presentation?.opacity ?? Float(0)
            let fromTransform = presentation?.transform ?? startTransform
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAnimation(forKey: "shortcut-badge-opacity")
            layer.removeAnimation(forKey: "shortcut-badge-transform")
            layer.opacity = 1
            layer.transform = CATransform3DIdentity
            CATransaction.commit()

            guard animate else { return }
            let timing = CAMediaTimingFunction(name: .easeOut)
            ScaleFadeMotion.animate(layer, key: "shortcut-badge", duration: 0.12, timing: timing,
                                    fromOpacity: fromOpacity, fromTransform: fromTransform)
        } else {
            displayedNumber = nil
            guard !isHidden, !reduced, let layer else {
                isHidden = true
                layer?.removeAnimation(forKey: "shortcut-badge-opacity")
                layer?.removeAnimation(forKey: "shortcut-badge-transform")
                layer?.opacity = 1
                layer?.transform = CATransform3DIdentity
                return
            }
            let presentation = layer.presentation() ?? layer
            let fromOpacity = presentation.opacity
            let fromTransform = presentation.transform
            let targetTransform = ScaleFadeMotion.centeredScaleTransform(0.88, in: bounds.size)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, self.motionGeneration == gen, self.displayedNumber == nil else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.isHidden = true
                self.layer?.opacity = 1
                self.layer?.transform = CATransform3DIdentity
                CATransaction.commit()
            }
            layer.removeAnimation(forKey: "shortcut-badge-opacity")
            layer.removeAnimation(forKey: "shortcut-badge-transform")
            layer.opacity = 0
            layer.transform = targetTransform

            let timing = CAMediaTimingFunction(name: .easeIn)
            ScaleFadeMotion.animate(layer, key: "shortcut-badge", duration: 0.10, timing: timing,
                                    fromOpacity: fromOpacity, fromTransform: fromTransform)
            CATransaction.commit()
        }
    }

}

/// The wrapper belongs to us for whole-control Core Animation. SwiftUI owns
/// optical width geometry, independently of the target foreground layout.
@MainActor final class ControlSurface: NSView {
    private let state = TaskbarControlState()
    private var optics: NSHostingView<TaskbarControlOptics>?
    let light = PointerLightView()
    private(set) var vistaLight: VistaLightView?
    private let foreground: NSHostingView<TaskbarControlForeground>
    private var shortcutBadgeOverlay: TaskbarShortcutBadgeOverlay?
    private var outlineOrigin: CGPoint?
    private var outlineGeometry: TaskbarControlGeometry?
    private var needsEdgeFadeMask = false
    private var edgeFadeStart: CGFloat = 0
    private(set) var outline: CGPath = CGPath(rect: .zero, transform: nil)
    var presentation: TaskbarControlPresentation? { state.value }
    override var isFlipped: Bool { true }
    init(frame: NSRect, onActivate: @escaping () -> Void) {
        foreground = NSHostingView(rootView:TaskbarControlForeground(state:state))
        super.init(frame:frame); clipsToBounds = false; setAccessibilityElement(false)
        state.activate = onActivate
        foreground.clipsToBounds = false
        foreground.sizingOptions = []
        light.autoresizingMask = [.width,.height]
        addSubview(light); addSubview(foreground)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    private func ensureOptics() -> NSHostingView<TaskbarControlOptics> {
        if let optics { return optics }
        let host = NSHostingView(rootView: TaskbarControlOptics(state: state))
        host.clipsToBounds = false
        host.wantsLayer = true
        host.sizingOptions = []
        host.frame = bounds
        addSubview(host, positioned: .below, relativeTo: light)
        optics = host
        return host
    }
    private func ensureShortcutBadgeOverlay() -> TaskbarShortcutBadgeOverlay {
        if let shortcutBadgeOverlay { return shortcutBadgeOverlay }
        let overlay = TaskbarShortcutBadgeOverlay(frame: .zero)
        addSubview(overlay)
        shortcutBadgeOverlay = overlay
        return overlay
    }
    private static func needsOpticsHost(value: TaskbarControlPresentation, geometry: TaskbarControlGeometry) -> Bool {
        if geometry.isStandaloneIcon || value.isOrb { return false }
        if value.style.isVista || value.style.usesLiquidGlass || value.style.layout.isFloating { return true }
        return value.selectionVisible || value.pressed || value.hovered ||
            NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }
    func setShortcutBadge(_ number: Int?, animated: Bool) {
        guard number != nil || shortcutBadgeOverlay != nil else { return }
        let overlay = ensureShortcutBadgeOverlay()
        if let value = state.value {
            overlay.updateLayout(iconFrame: value.geometry.icon, containerBounds: bounds, style: value.style)
        }
        overlay.setNumber(number, animated: animated)
    }
    func update(button: TaskButton, animatedWidth: Bool = false) {
        frame = button.bounds; optics?.frame = bounds; light.frame = bounds; foreground.frame = bounds
        appearance = button.style.appearance
        // Normal keeps a steady hover fill under the moving highlight.
        light.alphaValue = button.style.usesLiquidGlass ? 1 : 0.5
        let geometry = TaskbarControlGeometry(size:bounds.size,style:button.style,text:button.text,count:button.count,
            showsSingleCount:button.showsSingleCount,
            notificationBadge:button.notificationBadge,
            compact:button.compactContent,launcher:button.isLaunchpadGrid,appIcon:button.reorderItem != nil,roundedSquare:button.roundedSquare,
            displayScale:button.window?.backingScaleFactor ?? button.layer?.contentsScale ?? 1)
        if let overlay = shortcutBadgeOverlay {
            overlay.updateLayout(iconFrame: geometry.icon, containerBounds: bounds, style: button.style)
            overlay.setNumber(button.shortcutBadgeNumber, animated: false)
        } else if let number = button.shortcutBadgeNumber {
            let overlay = ensureShortcutBadgeOverlay()
            overlay.updateLayout(iconFrame: geometry.icon, containerBounds: bounds, style: button.style)
            overlay.setNumber(number, animated: false)
        }
        let originChanged = outlineOrigin != button.frame.origin
        let geometryChanged = outlineGeometry != geometry
        if geometryChanged {
            needsEdgeFadeMask = geometry.edgeIcon && !geometry.isStandaloneIcon
            edgeFadeStart = geometry.icon.midX
            light.isHidden = geometry.isStandaloneIcon
            outlineGeometry = geometry
            outline = TaskbarPlateShape(geometry:geometry).path(in:CGRect(origin:.zero,size:bounds.size)).cgPath
        }
        outlineOrigin = button.frame.origin
        if (geometryChanged || originChanged), (light.target != nil || light.edgesVisible) {
            if let background = button.superview?.superview as? TaskbarBackground,
               let window = button.window, window.isVisible {
                background.updatePointerLight(at:window.mouseLocationOutsideOfEventStream)
            } else {
                light.clear(animated:false)
            }
        }
        let glassHover = button.style.usesLiquidGlass && !button.style.isVista && !geometry.isStandaloneIcon && PointerLight.enabled(button.style)
        let value = TaskbarControlPresentation(geometry:geometry,style:button.style,
            icon:button.icon,
            template:button.icon?.isTemplate == true || button.isLaunchpadGrid,text:button.text,count:button.count,
            showsSingleCount:button.showsSingleCount,
            notificationBadge:button.notificationBadge,
            label:button.accessibilityLabel() ?? button.text,identifier:button.accessibilityIdentifier(),enabled:button.isEnabled,
            selected:button.selected,launcher:button.isLaunchpadGrid,
            showsRunningIndicator:button.showsRunningIndicator,
            pressed:button.isHighlighted,hovered:button.fileDragActive || (button.hovered && !glassHover))
        if Self.needsOpticsHost(value: value, geometry: geometry) {
            let host = ensureOptics()
            host.frame = bounds
            // Fade only the material and its shadow. Leave room outside the plate for the glass rim.
            if needsEdgeFadeMask {
                let fade = (host.layer?.mask as? CAGradientLayer) ?? CAGradientLayer()
                let maskWidth = max(bounds.width, state.opticalWidth) + 2 * bounds.height
                fade.frame = CGRect(x:-bounds.height,y:-bounds.height,width:maskWidth,height:bounds.height*3)
                let start = edgeFadeStart - fade.frame.minX
                fade.startPoint = CGPoint(x:start/fade.frame.width,y:0.5)
                fade.endPoint = CGPoint(x:(start+3)/fade.frame.width,y:0.5)
                fade.colors = [NSColor.clear.cgColor, NSColor.black.cgColor]
                host.layer?.mask = fade
            } else {
                host.layer?.mask = nil
            }
        } else if let optics {
            optics.removeFromSuperview()
            self.optics = nil
        }
        if value.style.isVista {
            if vistaLight == nil || (!value.isOrb && state.value?.style.vistaEdition != value.style.vistaEdition) {
                vistaLight?.removeFromSuperview()
                light.clear(animated:false)
                let origin = value.style.vistaEdition == .origin && !value.isOrb
                let glow = VistaLightView(orb:value.isOrb, origin:origin)
                // Origin's silver reflection sits over the light inside the glass.
                let anchorView: NSView = (origin ? optics : nil) ?? foreground
                addSubview(glow,positioned:value.isOrb ? .above : .below,relativeTo:anchorView)
                vistaLight = glow
            }
            vistaLight?.configure(value,moved:geometryChanged || originChanged,fileDrag:button.fileDragActive)
        } else if let vistaLight {
            vistaLight.removeFromSuperview()
            self.vistaLight = nil
        }
        state.update(value,animatedWidth:animatedWidth)
    }

}

@MainActor private final class TaskbarBackdropState: ObservableObject {
    @Published var size = CGSize.zero
    @Published var style = TaskbarStyle()
    @Published var marker: CGFloat?
}
@MainActor private struct TaskbarBackdropView: View {
    @ObservedObject var state: TaskbarBackdropState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var body: some View {
        ZStack(alignment:.topLeading) {
            if state.style.isVista, #available(macOS 26, *) {
                VistaBackdrop(style:state.style)
                    .frame(height:state.style.metrics.barHeight)
                    .frame(maxHeight:.infinity,alignment:.bottom)
            } else if !state.style.layout.isFloating {
                if state.style.usesLiquidGlass, #available(macOS 26,*) {
                    Color.clear.glassEffect(.regular,in:Rectangle())
                        .id(colorScheme)
                } else if reduceTransparency { Color(nsColor:.windowBackgroundColor) }
                else { Rectangle().fill(.thinMaterial) }
                Rectangle().fill(Color(nsColor:state.style.tintColor))
            }
        }.frame(width:state.size.width,height:state.size.height).environment(\.appearsActive,true)
    }
}
@MainActor private final class TaskbarReorderMarkerView: NSView {
    private let pill = CALayer()
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(false)
        setAccessibilityHidden(true)
        pill.isHidden = true
        pill.cornerCurve = .continuous
        layer?.addSublayer(pill)
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(x: CGFloat?, style: TaskbarStyle, size: CGSize, appearance: NSAppearance) {
        if frame.size != size { frame.size = size }
        guard let x else {
            if !pill.isHidden {
                CATransaction.begin(); CATransaction.setDisableActions(true)
                pill.isHidden = true
                CATransaction.commit()
            }
            return
        }
        let barHeight = style.metrics.barHeight
        let h = max(0, barHeight - 12)
        var accentCG: CGColor = NSColor.controlAccentColor.cgColor
        appearance.performAsCurrentDrawingAppearance {
            accentCG = NSColor.controlAccentColor.cgColor
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        pill.frame = CGRect(x: x - 1.5, y: (barHeight - h) / 2, width: 3, height: h)
        pill.cornerRadius = 1.5
        pill.backgroundColor = accentCG
        pill.isHidden = false
        CATransaction.commit()
    }
}
@MainActor final class TaskbarBackdrop: NSView {
    private let state = TaskbarBackdropState()
    private let host: NSHostingView<TaskbarBackdropView>
    private let marker = TaskbarReorderMarkerView()
    var markerView: NSView { marker }
    override init(frame: NSRect) {
        host = NSHostingView(rootView:TaskbarBackdropView(state:state))
        super.init(frame:frame); setAccessibilityElement(false); host.sizingOptions = []; addSubview(host)
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(_ style: TaskbarStyle, size: CGSize) {
        frame.size = size; host.frame = bounds; appearance = style.appearance
        marker.configure(x: state.marker, style: style, size: size, appearance: style.appearance ?? effectiveAppearance)
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { if state.style != style { state.style = style }; if state.size != size { state.size = size } }
    }
    func setMarker(_ x: CGFloat?) {
        guard state.marker != x else { return }
        state.marker = x
        marker.configure(x: x, style: state.style, size: state.size, appearance: appearance ?? effectiveAppearance)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor private final class TaskbarPinnedDividerState: ObservableObject {
    @Published var size = CGSize.zero
    @Published var style = TaskbarStyle()
}

@MainActor private struct TaskbarPinnedDividerView: View {
    @ObservedObject var state: TaskbarPinnedDividerState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        Group {
            if state.style.isVista {
                HStack(spacing:0) {
                    Color.black.opacity(state.style.vistaEdition == .modern ? 0.55 : 0.48)
                    Color.white.opacity(0.24)
                }
                .blur(radius: state.style.vistaEdition == .origin ? 0.25 : 0)
            } else if state.style.layout.isFloating {
                Group {
                    if state.style.usesLiquidGlass, #available(macOS 26,*) {
                        Color.clear.glassEffect(.regular,in:Capsule())
                            .id(colorScheme)
                    } else if reduceTransparency {
                        Capsule().fill(Color(nsColor:.windowBackgroundColor))
                    } else {
                        Capsule().fill(.thinMaterial)
                    }
                }
                .overlay(Capsule().fill(Color(nsColor:state.style.tintColor)))
                .overlay {
                    if !state.style.usesLiquidGlass {
                        Capsule().strokeBorder(Color.primary.opacity(contrast == .increased ? 0.28 : 0.14),lineWidth:0.75)
                    }
                }
                .shadow(color:.black.opacity(state.style.usesLiquidGlass ? 0 : Double(state.style.shadowOpacity)),
                        radius:2*state.style.size.scale,y:0.5*state.style.size.scale)
            } else {
                Capsule()
                    .fill((state.style.dark ? Color.white : .black).opacity(contrast == .increased ? 0.45 : 0.28))
            }
        }
        .frame(width:state.size.width,height:state.size.height)
        .environment(\.appearsActive,true)
    }
}

@MainActor final class TaskbarPinnedDivider: NSView {
    struct Metrics: Equatable {
        let width: CGFloat
        let height: CGFloat
        let totalSpan: CGFloat
        let reserve: CGFloat
    }
    static func metrics(for style: TaskbarStyle) -> Metrics {
        let scale = style.size.scale
        let spacing = style.metrics
        let buttonHeight = spacing.controlHeight
        let gap = spacing.spacing
        let height = (buttonHeight * 0.62).rounded()
        let width: CGFloat = style.layout.isFloating
            ? max(3, (3.5 * scale).rounded())
            : max(1.5, (1.5 * scale * 2).rounded() / 2)
        let sideGap = max(6 * scale, gap + 2 * scale)
        let totalSpan = 2 * sideGap + width
        let reserve = max(0, totalSpan - gap)
        return Metrics(width:width,height:height,totalSpan:totalSpan,reserve:reserve)
    }
    private let state = TaskbarPinnedDividerState()
    private let host: NSHostingView<TaskbarPinnedDividerView>
    override init(frame: NSRect) {
        host = PassiveTaskbarHost(rootView:TaskbarPinnedDividerView(state:state))
        host.sizingOptions = []
        super.init(frame:frame)
        clipsToBounds = false
        wantsLayer = true
        setAccessibilityElement(false)
        setAccessibilityHidden(true)
        addSubview(host)
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(_ style: TaskbarStyle, size: CGSize) {
        host.frame = bounds
        appearance = style.appearance
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) {
            if state.style != style { state.style = style }
            if state.size != size { state.size = size }
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}


@MainActor enum TaskbarDragArtwork {
    struct ImagePair {
        let frame: CGRect
        let single: NSImage
        let group: NSImage
    }
    static func render(_ items: [(frame:CGRect,value:TaskbarControlPresentation)], grabbed: String, scale: CGFloat) -> ImagePair? {
        let frame = items.reduce(CGRect.null) { $0.union($1.frame) }
        guard !frame.isNull, frame.width > 0, frame.height > 0 else { return nil }
        func image(group: Bool) -> NSImage? {
            let content = ZStack(alignment:.topLeading) {
                ForEach(Array(items.enumerated()),id:\.offset) { _,item in
                    if group || item.value.identifier == grabbed {
                        ZStack {
                            if !item.value.geometry.isStandaloneIcon {
                                TaskbarControlPlate(value:item.value,dragImage:true)
                            }
                            TaskbarControlContent(value:item.value)
                        }.environment(\.colorScheme,item.value.style.dark ? .dark : .light)
                            .position(x:item.frame.midX-frame.minX,y:frame.maxY-item.frame.midY)
                    }
                }
            }.frame(width:frame.width,height:frame.height,alignment:.topLeading)
            let renderer = ImageRenderer(content:content); renderer.scale = scale
            return renderer.nsImage
        }
        guard let single = image(group:false), let group = image(group:true) else { return nil }
        return ImagePair(frame:frame,single:single,group:group)
    }
}
