import AppKit
import SwiftUI
import UniformTypeIdentifiers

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

// Keep the glass horizon at the same height on the bar and its inset buttons.
private let glassHorizon: CGFloat = 0.42

struct VistaBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    private let reflection = LinearGradient(
        stops: [
            .init(color: .white.opacity(0.30), location: 0),
            .init(color: .white.opacity(0.20), location: 0.10),
            .init(color: .white.opacity(0.12), location: glassHorizon - 0.055),
            .init(color: .white.opacity(0.10), location: glassHorizon - 0.015),
            .init(color: .black.opacity(0.04), location: glassHorizon + 0.015),
            .init(color: .black.opacity(0.15), location: 0.83),
            .init(color: Color(0x1b3957).opacity(0.12), location: 1),
        ], startPoint: .top, endPoint: .bottom)

    var body: some View {
        ZStack {
            if opaque {
                Color(0x303d43)
            } else {
                if #available(macOS 26, *) {
                    // Crop away the refracting rim without rasterizing the live backdrop.
                    Color.clear.glassEffect(.clear, in: Rectangle()).padding(-16).clipped()
                } else {
                    Rectangle().fill(.ultraThinMaterial)
                }
                Color(0x101b29).opacity(0.74)
            }
            Rectangle().fill(reflection)
            VStack(spacing: 0) {
                Color.black.opacity(0.73).frame(height: 0.5)
                Color.white.opacity(0.52).frame(height: 0.5)
                Spacer(minLength: 0)
                Color.black.opacity(0.65).frame(height: 0.5)
            }
        }
    }
}

struct VistaButtonPlate: View {
    let value: TaskbarControlPresentation
    let dragImage: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let active = value.pressed || (value.selected && !value.inactive)
        let metrics = value.style.metrics
        let horizon = (metrics.barHeight * glassHorizon - metrics.controlY) / metrics.controlHeight
        let border = RoundedRectangle(cornerRadius: 3 * metrics.controlHeight / 26, style: .circular)
        let plain =
            value.geometry.title.isEmpty && value.geometry.badge.isEmpty
            && value.geometry.notificationBadge.isEmpty
        ZStack {
            if dragImage && !plain { border.fill(vertical(Color(0x505a64), Color(0x151922))) }
            if active || !plain {
                if active {
                    border.fill(Color.black.opacity(0.49))
                    border.fill(vertical(.black.opacity(0.48), .clear, .clear, .clear, .white.opacity(0.07)))
                } else {
                    border.fill(LinearGradient(stops: [
                        .init(color: .white.opacity(0.55), location: 0),
                        .init(color: .white.opacity(0.40), location: 0.14),
                        .init(color: Color(0xc6e3f2).opacity(0.15), location: horizon - 0.02),
                        .init(color: .white.opacity(0.022), location: horizon + 0.015),
                    ], startPoint: .top, endPoint: .bottom))
                }
                border.strokeBorder(
                    active ? vertical(.black.opacity(0.80), .black.opacity(0.66)) :
                        vertical(.black.opacity(0.66), .black.opacity(0.58), .black.opacity(0.74)), lineWidth: 1)
                border.inset(by: 1).strokeBorder(
                    vertical(.white.opacity(active ? 0.08 : 0.56), .white.opacity(active ? 0.08 : 0.20),
                             .white.opacity(active ? 0.36 : 0.14)), lineWidth: 0.75)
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
