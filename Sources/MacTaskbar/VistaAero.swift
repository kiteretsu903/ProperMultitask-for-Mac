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

// The broad reflection varies across the bar. Every button uses the same
// vertical light profile, with its rim drawn separately along the actual contour.
@MainActor private enum ModernReflection: Hashable {
    case bar, normal, selected, pressed

    private static var cache: [TaskbarSize: [Self: Image]] = [:]

    func image(for style: TaskbarStyle) -> Image? {
        if let image = Self.cache[style.size]?[self] { return image }
        let plate = self != .bar
        let height = plate ? style.metrics.controlHeight : style.metrics.barHeight
        let w = plate ? 1 : 192
        let h = Int((height * 2).rounded())
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        func bell(_ t: Double) -> Double { exp(-t * t) }
        func byte(_ value: Double) -> UInt8 { UInt8((value * 255).rounded()) }

        for j in 0..<h {
            let v = (Double(j) + 0.5) / Double(h)
            let dark: Double
            switch self {
            case .bar: dark = 0.12 + 0.26 * bell((v - 0.72) / 0.38)
            case .normal: dark = 0.052
            case .selected: dark = 0.43
            case .pressed: dark = 0.58
            }
            for i in 0..<w {
                // A gently curved face reflects a broad overhead light and a lower bounce.
                let u = (Double(i) + 0.5) / Double(w)
                let lateral = plate ? 0 : u - 0.35
                let angle = 2 * atan((0.5 - v) * 0.81 + 0.14 * lateral)
                let panel = bell((angle - 0.60) / 0.46) * (0.65 + 0.35 * bell(lateral / 0.33))
                let bounce = bell((angle + 0.81) / 0.18)
                let broad = panel * (plate ? 0.118 : 0.32) + bounce * (plate ? 0.055 : 0.11)

                var light = broad
                if !plate {
                    let d = min(v, 1 - v) * height
                    let rim = bell((d - 0.95) / 0.44) + 0.32 * bell(d / 2.55)
                    light += rim * (v < 0.5 ? 0.227 : 0.087)
                }
                let spec = min(0.90, light * (self == .selected || self == .pressed ? 0.42 : 1))
                let index = (j * w + i) * 4
                pixels[index] = byte(spec * 0.98)
                pixels[index + 1] = byte(spec * 0.995)
                pixels[index + 2] = byte(spec)
                pixels[index + 3] = byte(spec + (1 - spec) * dark)
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let bitmap = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        let image = Image(decorative: bitmap, scale: 2).resizable()
        Self.cache[style.size, default: [:]][self] = image
        return image
    }
}

private let originReflectionSplit: CGFloat = 0.47

@available(macOS 26, *)
struct VistaBackdrop: View {
    let style: TaskbarStyle
    @Environment(\.accessibilityReduceTransparency) private var opaque
    private var modern: Bool { style.vistaEdition == .modern }

    private var finish: some View {
        let height = style.metrics.barHeight
        let x = style.metrics.leadingInset + style.launcherWidth(showLabel: false) / 2
        let radius = style.orbDiameter / 2
        let rim = 3.5 * style.size.scale
        // Keep the reflection break soft at every bar size without blurring the outline.
        let feather = 0.45 / height
        return ZStack {
            if modern {
                ModernReflection.bar.image(for: style)
            } else {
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
            }
            Circle().fill(vertical(Color(0x01040b), Color(0x080f1c), Color(0x426781)))
                .overlay(Circle().strokeBorder(vertical(.black.opacity(0.64), .white.opacity(0.30),
                                                        .white.opacity(0.68)), lineWidth: 0.85))
                .frame(width: 2 * (radius + rim), height: 2 * (radius + rim))
                .position(x: x, y: height - style.launcherHeight + radius)
        }.clipped()
    }

    var body: some View {
        ZStack {
            if opaque {
                Color(0x303d43)
            } else {
                // Crop away the refracting rim without rasterizing the live backdrop.
                Color.clear.glassEffect(modern ? .clear : .regular, in: Rectangle()).padding(-16).clipped()
                Color.gray.opacity(0.04).blendMode(.saturation)
                Color(0x090a0a).opacity(modern ? 0.24 : 0.22)
            }
            finish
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
        let face: ModernReflection = value.pressed ? .pressed : active ? .selected : .normal
        face.image(for: value.style)?.clipShape(border)
        border.strokeBorder(.black.opacity(0.19), lineWidth: 0.5)
        border.inset(by: 0.5).strokeBorder(LinearGradient(stops: [
            .init(color: .white.opacity(0.33), location: 0),
            .init(color: .white.opacity(0.10), location: 0.20),
            .init(color: .white.opacity(0.015), location: 0.48),
            .init(color: .white.opacity(0.025), location: 0.78),
            .init(color: .white.opacity(0.11), location: 1),
        ], startPoint: .top, endPoint: .bottom), lineWidth: 0.65)
        .opacity(active ? 0.42 : 1)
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
