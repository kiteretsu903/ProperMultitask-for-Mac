import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum VistaEdition: String, CaseIterable {
    case origin, modern

    var title: String {
        switch self {
        case .origin: return "Vista Aero Origin"
        case .modern: return "Vista Aero Modern"
        }
    }
}

enum VistaMark: String, CaseIterable {
    case rainbow, petals, grid, custom

    var title: String {
        switch self {
        case .rainbow: return "Rainbow M"
        case .petals: return "Petals"
        case .grid: return "App Grid"
        case .custom: return "Custom"
        }
    }
}

extension Color {
    fileprivate init(_ hex: Int) {
        self.init(
            .sRGB, red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255,
            blue: Double(hex & 255) / 255)
    }
}
private let spectrum = [0x8ad742, 0xffda30, 0xff8a22, 0xf33956, 0xab56ec, 0x20bbff].map {
    Color($0)
}
private func vertical(_ colors: Color...) -> LinearGradient {
    LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
}
private struct VistaGlyph: View {
    let choice: VistaMark
    let custom: NSImage?
    var body: some View {
        ZStack {
            if choice == .custom, let custom {
                Image(nsImage: custom).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(width: 25, height: 25)
            } else if choice == .rainbow {
                VStack(spacing: 0) {
                    ForEach(0..<6) { i in
                        spectrum[i].frame(height: 3.4)
                    }
                }.frame(width: 24).mask {
                    Path { p in
                        p.move(to: CGPoint(x: 3, y: 17.4))
                        p.addLine(to: CGPoint(x: 3, y: 3))
                        p.addLine(to: CGPoint(x: 12, y: 12.3))
                        p.addLine(to: CGPoint(x: 21, y: 3))
                        p.addLine(to: CGPoint(x: 21, y: 17.4))
                    }.stroke(style: StrokeStyle(lineWidth: 5.5, lineCap: .round, lineJoin: .round))
                }
            } else if choice == .petals {
                ForEach(0..<6) { i in
                    let petal = Path { p in
                        p.move(to: CGPoint(x: 1.2, y: -3.8))
                        p.addCurve(
                            to: CGPoint(x: -5.4, y: -12.1), control1: CGPoint(x: 4.2, y: -5.5),
                            control2: CGPoint(x: 1.6, y: -11.2))
                        p.addCurve(
                            to: CGPoint(x: 1.2, y: -3.8), control1: CGPoint(x: -5.8, y: -6.8),
                            control2: CGPoint(x: -2.5, y: -2.2))
                    }.offsetBy(dx: 14, dy: 14)
                    petal.fill(spectrum[i])
                        .overlay(petal.stroke(.black.opacity(0.24), lineWidth: 0.4))
                        .rotationEffect(.degrees(Double(i) * 60 + 12))
                }.frame(width: 28, height: 28)
            } else {
                VStack(spacing: 1.25) {
                    ForEach(0..<3) { r in
                        HStack(spacing: 1.25) {
                            ForEach(0..<3) { c in
                                let col = spectrum[[0, 1, 2, 5, 0, 3, 5, 4, 3][r * 3 + c]]
                                RoundedRectangle(cornerRadius: 1.55).fill(col)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 1.55).strokeBorder(
                                            .white.opacity(0.23), lineWidth: 0.5)
                                    )
                                    .frame(width: 6.2, height: 6.2)
                            }
                        }
                    }
                }
            }
        }.compositingGroup().shadow(color: .black.opacity(0.62), radius: 0.85, y: 0.55)
    }
}
struct VistaOrb: View {
    let choice: VistaMark
    let custom: NSImage?
    var body: some View {
        ZStack {
            Circle().fill(vertical(Color(0xc7ebff), Color(0x275382), Color(0x051128), Color(0x478ec3)))
                .overlay(Circle().strokeBorder(.black.opacity(0.62), lineWidth: 0.72))
            Circle().fill(
                RadialGradient(
                    colors: [Color(0xc9fcff), Color(0x128dda), Color(0x093970), Color(0x040f25)],
                    center: UnitPoint(x: 0.48, y: 1.04), startRadius: 0, endRadius: 36)
            ).padding(2)
            Circle().strokeBorder(.white.opacity(0.37), lineWidth: 0.65).padding(2)
            VistaGlyph(choice: choice, custom: custom).offset(y: -1.1)
            Circle().strokeBorder(vertical(.black.opacity(0.4), .clear, Color(0x8ce8ff).opacity(0.44)), lineWidth: 2.4)
                .padding(2).blur(radius: 1.2)
            Ellipse().fill(vertical(.white.opacity(0.74), .white.opacity(0.23), .white.opacity(0.015)))
                .frame(width: 33, height: 19).rotationEffect(.degrees(-15)).offset(x: -1, y: -9).blur(radius: 0.45)
            Ellipse().fill(vertical(.white.opacity(0.85), .clear)).frame(width: 15, height: 3.3).blur(radius: 0.6).offset(
                y: -17)
            Circle().strokeBorder(
                vertical(.white.opacity(0.55), .clear, .cyan.opacity(0.5)), lineWidth: 1
            ).padding(1.3)
        }.frame(width: 42, height: 42)
    }
}

private let originReflectionSplit: CGFloat = 0.47

struct VistaBackdrop: View {
    let style: TaskbarStyle
    @Environment(\.accessibilityReduceTransparency) private var opaque
    private var modern: Bool { style.vistaEdition == .modern }

    private var originFinish: some View {
        let height = style.metrics.barHeight
        let x = style.metrics.leadingInset + style.launcherWidth(showLabel: false) / 2
        let radius = style.orbDiameter / 2
        let rim = 3.5 * style.size.scale
        // Keep the reflection break soft at every bar size without blurring the outline.
        let feather = 0.45 / height
        return ZStack {
            Rectangle().fill(LinearGradient(stops: [
                .init(color: Color.white.opacity(0.55), location: 0),
                .init(color: Color.white.opacity(0.42), location: 0.15),
                .init(color: Color.white.opacity(0.28), location: originReflectionSplit - feather),
                .init(color: Color.black.opacity(0.37), location: originReflectionSplit + feather),
                .init(color: Color.black.opacity(0.43), location: 0.66),
                .init(color: Color.black.opacity(0.30), location: 1),
            ], startPoint: .top, endPoint: .bottom))
            VStack(spacing: 0) {
                Color.black.opacity(0.45).frame(height: 0.5)
                Spacer(minLength: 0)
                Color.white.opacity(0.16).frame(height: 0.5)
            }
            Circle().fill(vertical(Color(0x01040b), Color(0x080f1c), Color(0x426781)))
                .overlay(Circle().strokeBorder(vertical(.black.opacity(0.64), .white.opacity(0.30),
                                                        .white.opacity(0.68)), lineWidth: 0.85))
                .frame(width: 2 * (radius + rim), height: 2 * (radius + rim))
                .position(x: x, y: height - style.launcherHeight + radius)
        }.clipped()
    }

    private static let modernReflection = LinearGradient(
        stops: [
            .init(color: Color(0xe4f6ff).opacity(0.275), location: 0),
            .init(color: Color(0xe7faff).opacity(0.142), location: 0.095),
            .init(color: Color(0xe5f4ff).opacity(0.068), location: 0.32),
            .init(color: Color(0xd4ebff).opacity(0.055), location: 0.39),
            .init(color: Color(0x193455).opacity(0.04), location: 0.502),
            .init(color: Color(0x021932).opacity(0.17), location: 0.735),
            .init(color: Color(0x1c587e).opacity(0.054), location: 0.89),
            .init(color: Color(0x97edff).opacity(0.11), location: 1),
        ], startPoint: .top, endPoint: .bottom)

    var body: some View {
        ZStack {
            if opaque {
                Color(0x303d43)
            } else {
                if #available(macOS 26, *) {
                    // Crop away the refracting rim without rasterizing the live backdrop.
                    Color.clear.glassEffect(.regular, in: Rectangle()).padding(-16).clipped()
                } else {
                    Rectangle().fill(.ultraThinMaterial)
                }
                Color.gray.opacity(modern ? 0.07 : 0.04).blendMode(.saturation)
                Color(modern ? 0x081927 : 0x090a0a).opacity(modern ? 0.26 : 0.22)
            }
            if modern {
                Rectangle().fill(Self.modernReflection)
                VStack(spacing: 0) {
                    Color.black.opacity(0.29).frame(height: 0.5)
                    Color.white.opacity(0.48).frame(height: 0.5)
                    Spacer(minLength: 0)
                    Color.black.opacity(0.21).frame(height: 0.5)
                }
            } else {
                originFinish
            }
        }
    }
}

struct VistaButtonPlate: View {
    let value: TaskbarControlPresentation
    let dragImage: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    private var active: Bool { value.pressed || (value.selected && !value.inactive) }

    @ViewBuilder private func originPlate(_ border: TaskbarControlShape) -> some View {
        let metrics = value.style.metrics
        let h = metrics.controlHeight
        let barBreak = metrics.barHeight * originReflectionSplit - metrics.controlY
        let lift: CGFloat = active ? 0.5 : 1
        if active {
            border.fill(Color.black.opacity(value.pressed ? 0.60 : 0.42))
            border.fill(vertical(.black.opacity(0.32), .clear, .clear, .white.opacity(0.045)))
        }
        // Shade the exposed strip of the bar's highlight, then taper as the bar itself darkens.
        border.fill(LinearGradient(stops: [
            .init(color: Color.white.opacity(active ? 0 : 0.26), location: 0),
            .init(color: Color.white.opacity(active ? 0 : 0.12), location: (barBreak - lift - 0.4) / h),
            .init(color: Color.black.opacity(active ? 0.32 : 0.52), location: (barBreak - lift + 0.4) / h),
            .init(color: Color.black.opacity(active ? 0 : 0.19), location: (barBreak + 0.45) / h),
            .init(color: Color.black.opacity(active ? 0 : 0.10), location: 1),
        ], startPoint: .top, endPoint: .bottom))
        border.strokeBorder(.black.opacity(active ? 0.54 : 0.27), lineWidth: 0.8)
        border.inset(by: 0.85).strokeBorder(
            vertical(.white.opacity(active ? 0.04 : 0.32), .white.opacity(0.10),
                     .white.opacity(active ? 0.30 : 0.15)), lineWidth: 0.7)
            .blur(radius: 0.32)
    }

    @ViewBuilder private func modernPlate(_ border: TaskbarControlShape) -> some View {
        if active {
            border.fill(Color(0x01152a).opacity(value.pressed ? 0.47 : 0.29))
            border.fill(LinearGradient(stops: [
                .init(color: Color(0x000719).opacity(0.23), location: 0),
                .init(color: Color(0x001222).opacity(0.06), location: 0.22),
                .init(color: Color(0x122a53).opacity(0.015), location: 0.66),
                .init(color: Color(0x7fd9ff).opacity(0.14), location: 1),
            ], startPoint: .top, endPoint: .bottom))
            border.strokeBorder(vertical(.black.opacity(0.23), .black.opacity(0.12), .white.opacity(0.27)), lineWidth: 0.5)
            border.inset(by: 0.5).strokeBorder(vertical(.clear, .clear, .white.opacity(0.07)), lineWidth: 0.5)
        } else {
            border.fill(vertical(Color(0xf2fcff).opacity(0.071), Color(0xcdedff).opacity(0.018), Color(0xd3f1ff).opacity(0.047)))
            border.strokeBorder(
                vertical(.white.opacity(0.295), .white.opacity(0.102), .white.opacity(0.035), .black.opacity(0.135)),
                lineWidth: 0.55)
        }
    }

    var body: some View {
        let border = TaskbarControlShape(geometry: value.geometry)
        let plain =
            value.geometry.title.isEmpty && value.geometry.badge.isEmpty
            && value.geometry.notificationBadge.isEmpty
        ZStack {
            if dragImage && !plain { border.fill(vertical(Color(0x505a64), Color(0x151922))) }
            if active || !plain {
                if value.style.vistaEdition == .modern {
                    modernPlate(border)
                } else {
                    originPlate(border)
                }
                if contrast == .increased { border.strokeBorder(.white.opacity(0.7), lineWidth: 1) }
            }
        }
    }
}

struct VistaOrbSettings: View {
    @ObservedObject var model: SettingsPanelModel
    @State private var failed = false

    var body: some View {
        let settings = model.settings
        HStack(spacing: 12) {
            VistaOrb(choice: settings.vistaMark, custom: settings.vistaImage)
            Picker("Start button", selection: model.binding(\Settings.vistaMark)) {
                ForEach(VistaMark.allCases, id: \.self) { mark in
                    if mark != .custom || settings.vistaImage != nil { Text(mark.title).tag(mark) }
                }
            }.accessibilityIdentifier("vista-mark")
            Button("Import…") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .icns, .svg]
                guard panel.runModal() == .OK, let url = panel.url else { return }
                guard let image = NSImage(contentsOf: url), settings.importVistaImage(image) else {
                    failed = true
                    return
                }
            }
            if settings.vistaImage != nil {
                Button("Remove", action: settings.removeVistaImage)
                    .help("Remove the saved copy of your custom image")
            }
        }
        .alert("Couldn’t read the selected image", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        }
    }
}
