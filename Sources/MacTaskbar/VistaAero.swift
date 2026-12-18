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
                .overlay(Circle().strokeBorder(.black.opacity(0.85), lineWidth: 0.9))
            Circle().fill(
                RadialGradient(
                    colors: [Color(0xa2f4ff), Color(0x2088cb), Color(0x15427a), Color(0x06162e)],
                    center: UnitPoint(x: 0.48, y: 1.04), startRadius: 0, endRadius: 36)
            ).padding(2)
            Circle().strokeBorder(.white.opacity(0.37), lineWidth: 0.65).padding(2)
            VistaGlyph(choice: choice, custom: custom).offset(y: -1.1)
            Ellipse().fill(vertical(.white.opacity(0.75), .white.opacity(0.21), .white.opacity(0.02)))
                .frame(width: 34, height: 20).rotationEffect(.degrees(-12)).offset(x: -1, y: -9)
            Ellipse().fill(vertical(.white.opacity(0.85), .clear)).frame(width: 17, height: 3.3).offset(
                y: -17)
            Circle().strokeBorder(
                vertical(.white.opacity(0.55), .clear, .cyan.opacity(0.5)), lineWidth: 1
            ).padding(1.3)
        }.frame(width: 42, height: 42)
    }
}

// A single reflection spans the whole bar. Buttons only change local contrast.
struct VistaBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    private let reflection = LinearGradient(
        stops: [
            .init(color: .white.opacity(0.31), location: 0),
            .init(color: .white.opacity(0.24), location: 0.09),
            .init(color: .white.opacity(0.148), location: 0.40),
            .init(color: .white.opacity(0.135), location: 0.472),
            .init(color: .black.opacity(0.04), location: 0.49),
            .init(color: .black.opacity(0.13), location: 0.90),
            .init(color: .black.opacity(0.065), location: 1),
        ], startPoint: .top, endPoint: .bottom)

    var body: some View {
        ZStack {
            if opaque {
                Color(0x303d43)
            } else {
                if #available(macOS 26, *) {
                    Color.clear.glassEffect(.clear, in: Rectangle())
                } else {
                    Rectangle().fill(.ultraThinMaterial)
                }
                Color.black.opacity(0.56)
            }
            Rectangle().fill(reflection)
            VStack(spacing: 0) {
                Color.black.opacity(0.73).frame(height: 0.5)
                Color.white.opacity(0.4).frame(height: 0.5)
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
        let border = RoundedRectangle(
            cornerRadius: 3 * value.style.metrics.controlHeight / 26, style: .circular)
        let plain =
            value.geometry.title.isEmpty && value.geometry.badge.isEmpty
            && value.geometry.notificationBadge.isEmpty
        ZStack {
            if dragImage && !plain { border.fill(vertical(Color(0x505a64), Color(0x151922))) }
            if active || !plain || value.hovered {
                border.fill(active ? Color.black.opacity(0.57) : Color.white.opacity(0.035))
                if active {
                    border.fill(vertical(.black.opacity(0.32), .clear, .clear, .white.opacity(0.06)))
                }
                if value.hovered && !value.pressed {
                    border.fill(
                        RadialGradient(
                            colors: [Color(0x83daff).opacity(0.52), .clear],
                            center: .bottom, startRadius: 0, endRadius: max(32, value.geometry.size.width * 0.62))
                    )
                }
                border.strokeBorder(.black.opacity(active ? 0.9 : 0.64), lineWidth: 0.8)
                border.inset(by: 0.9).strokeBorder(
                    vertical(
                        .white.opacity(active ? 0.12 : 0.51),
                        .white.opacity(0.11), .white.opacity(active ? 0.4 : 0.17)), lineWidth: 0.6)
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
