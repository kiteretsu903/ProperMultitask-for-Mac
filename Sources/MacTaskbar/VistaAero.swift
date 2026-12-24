import AppKit
import CoreImage
import SwiftUI
import UniformTypeIdentifiers

enum VistaEdition: String, CaseIterable {
    case modern, origin

    var title: String {
        switch self {
        case .modern: return "Vista Aero Modern"
        case .origin: return "Vista Aero Origin"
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
    fileprivate init(_ hex: Int, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 255) / 255,
            green: Double((hex >> 8) & 255) / 255,
            blue: Double(hex & 255) / 255,
            opacity: opacity
        )
    }
}

private let spectrum = [0x8ad742, 0xffda30, 0xff8a22, 0xf33956, 0xab56ec, 0x20bbff].map {
    Color($0)
}

private func vertical(_ colors: Color...) -> LinearGradient {
    LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
}

private func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
    let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
    return t * t * (3 - 2 * t)
}

private func opticalSigmoid(_ x: Double, center: Double, widthPt: Double) -> Double {
    let k = 4.0 / max(0.3, widthPt)
    return 1.0 / (1.0 + exp(-k * (x - center)))
}

private func gauss(_ x: Double, _ mu: Double, _ sigma: Double) -> Double {
    let d = (x - mu) / sigma
    return exp(-0.5 * d * d)
}

private func colorByte(_ value: Double) -> UInt8 {
    UInt8(min(255, max(0, (value * 255).rounded())))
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
            Circle()
                .fill(vertical(Color(0x2c4760), Color(0x07101d), Color(0x030812), Color(0x1a3852)))
                .overlay(Circle().strokeBorder(.black.opacity(0.82), lineWidth: 0.85))
            // Anchor the turquoise caustic just below the 34pt bottom crop so its cyan glow blooms cleanly up the lower edge.
            Circle()
                .fill(
                    RadialGradient(
                        stops: [
                            .init(color: Color(0x9cfcff), location: 0.0),
                            .init(color: Color(0x16caef), location: 0.24),
                            .init(color: Color(0x094e88), location: 0.54),
                            .init(color: Color(0x041734), location: 0.82),
                            .init(color: Color(0x020a18), location: 1.0),
                        ],
                        center: UnitPoint(x: 0.5, y: 0.84),
                        startRadius: 0.5,
                        endRadius: 31
                    )
                )
                .padding(1.4)
            Circle()
                .strokeBorder(
                    RadialGradient(
                        colors: [.clear, .black.opacity(0.50)],
                        center: .center,
                        startRadius: 13.5,
                        endRadius: 20
                    ),
                    lineWidth: 2.6
                )
                .padding(1.4)
            VistaGlyph(choice: choice, custom: custom)
                .scaleEffect(0.95)
                .offset(y: -0.5)
            // Symmetrical pearl-ice upper dome lens reflection conforming to the sphere.
            Circle()
                .fill(
                    LinearGradient(
                        stops: [
                            .init(color: Color(0xf4fbff, opacity: 0.78), location: 0.0),
                            .init(color: Color(0xd8eef9, opacity: 0.42), location: 0.24),
                            .init(color: Color(0xaad4ec, opacity: 0.14), location: 0.44),
                            .init(color: .clear, location: 0.50),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .mask {
                    Ellipse()
                        .frame(width: 38.5, height: 24.5)
                        .offset(y: -8.2)
                }
                .padding(1.6)
                .blur(radius: 0.35)
                .blendMode(.screen)
            Circle()
                .strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: .white.opacity(0.80), location: 0.0),
                            .init(color: .white.opacity(0.24), location: 0.26),
                            .init(color: .clear, location: 0.52),
                            .init(color: Color(0x45e8ff, opacity: 0.22), location: 0.78),
                            .init(color: Color(0x9cfcff, opacity: 0.66), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.9
                )
                .padding(1.5)
                .blur(radius: 0.3)
        }
        .frame(width: 42, height: 42)
    }
}

private enum OriginPlateState: Hashable {
    case idle, hovered, selected, pressed
}

private struct OriginBarKey: Hashable {
    let heightPx: Int
    let scaleMilli: Int
}

private struct OriginPlateKey: Hashable {
    let contour: ConcentricCapsule
    let heightPx: Int
    let barHeightPx: Int
    let controlYPx: Int
    let scaleMilli: Int
    let state: OriginPlateState
}

private struct BakedOriginPlate {
    let image: Image
    let padPt: CGFloat
    let capPt: CGFloat
}

// Pre-baked optical textures for both editions so normal frames do no per-frame filtering.
@MainActor private enum VistaOptics {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let originHorizonSplit = 0.48
    private static let originHorizonBasePt = 4.6

    private static var modernBarCache: [Int: Image] = [:]
    private static var originBarCache: [OriginBarKey: Image] = [:]
    private static var originPlateCache: [OriginPlateKey: BakedOriginPlate] = [:]

    static func modernBarSpecular(for style: TaskbarStyle) -> Image? {
        let height = style.metrics.barHeight
        let h = max(1, Int((height * 2).rounded()))
        if let cached = modernBarCache[h] { return cached }
        let w = 512
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let shoulderGain = 0.27
        let diagonalGain = 0.11

        for j in 0..<h {
            let v = (Double(j) + 0.5) / Double(h)
            let yPt = v * Double(height)
            let shoulderBase = pow(max(0, 1.0 - v / 0.36), 2.35)
            let upperLipGlint = gauss(yPt, 1.0, 1.15) * 0.55
            let verticalSpec = (shoulderBase * 0.72 + upperLipGlint * 0.42) * shoulderGain
            let diagVert = 0.28 + 0.72 * (1.0 - smoothstep(0.05, 0.72, v))

            for i in 0..<w {
                let u = (Double(i) + 0.5) / Double(w)
                let horizMod = 0.84 + 0.16 * gauss(u, 0.32, 0.38) + 0.08 * gauss(u, 0.78, 0.28)
                let diagCoord = u - v * 0.041
                let band1 = gauss(diagCoord, 0.19, 0.042) * 0.95
                let band2 = gauss(diagCoord, 0.255, 0.013) * 0.82
                let band3 = gauss(diagCoord, 0.54, 0.058) * 0.72
                let band4 = gauss(diagCoord, 0.82, 0.038) * 0.68
                let diagonalSpec = (band1 + band2 + band3 + band4) * diagVert * diagonalGain

                let total = min(0.85, verticalSpec * horizMod + diagonalSpec)
                let idx = (j * w + i) * 4
                pixels[idx] = colorByte(total * 0.94)
                pixels[idx + 1] = colorByte(total * 0.97)
                pixels[idx + 2] = colorByte(total)
                pixels[idx + 3] = colorByte(total)
            }
        }

        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let bitmap = CGImage(
                  width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: w * 4, space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        let image = Image(decorative: bitmap, scale: 2).resizable()
        modernBarCache[h] = image
        return image
    }

    static func originBarSpecular(for style: TaskbarStyle) -> Image? {
        let height = style.metrics.barHeight
        let h = max(1, Int((height * 2).rounded()))
        let scaleMilli = Int((style.size.scale * 1000).rounded())
        let key = OriginBarKey(heightPx: h, scaleMilli: scaleMilli)
        if let cached = originBarCache[key] { return cached }

        let sNorm = Double(style.size.scale) / 0.8
        let horizonY = originHorizonSplit * Double(height)
        let horizonWidthPt = originHorizonBasePt * sNorm
        var pixels = [UInt8](repeating: 0, count: h * 4)

        for j in 0..<h {
            let v = (Double(j) + 0.5) / Double(h)
            let yPt = v * Double(height)
            let upperMask = 1.0 - opticalSigmoid(yPt, center: horizonY, widthPt: horizonWidthPt)
            let tUpper = min(1.0, max(0.0, yPt / max(1.0, horizonY)))

            let rUpper = 0.175 + (0.470 - 0.175) * pow(1.0 - tUpper, 1.15)
            let gUpper = 0.180 + (0.505 - 0.180) * pow(1.0 - tUpper, 1.15)
            let bUpper = 0.220 + (0.525 - 0.220) * pow(1.0 - tUpper, 1.10)

            let topChamfer = gauss(yPt, 1.05 * sNorm, 0.55 * sNorm) * 0.10
            let topEdgeFade = smoothstep(0.0, 0.85 * sNorm, yPt)
            let bottomBounce = pow(smoothstep(0.84, 0.96, v), 1.6) * 0.03 * (1.0 - smoothstep(0.95, 1.0, v))

            let r = min(1.0, ((rUpper + topChamfer) * upperMask * topEdgeFade + bottomBounce * 0.85) * 0.96)
            let g = min(1.0, ((gUpper + topChamfer) * upperMask * topEdgeFade + bottomBounce * 0.95) * 0.96)
            let b = min(1.0, ((bUpper + topChamfer) * upperMask * topEdgeFade + bottomBounce * 1.10) * 0.96)

            let idx = j * 4
            pixels[idx] = colorByte(r)
            pixels[idx + 1] = colorByte(g)
            pixels[idx + 2] = colorByte(b)
            pixels[idx + 3] = colorByte(max(r, max(g, b)))
        }

        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let bitmap = CGImage(
                  width: 1, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: 4, space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        let image = Image(decorative: bitmap, scale: 2).resizable()
        originBarCache[key] = image
        return image
    }

    static func originButtonPlate(
        contour: ConcentricCapsule,
        height: CGFloat,
        style: TaskbarStyle,
        state: OriginPlateState
    ) -> BakedOriginPlate? {
        guard height > 2 else { return nil }
        let metrics = style.metrics
        let key = OriginPlateKey(
            contour: contour,
            heightPx: Int((height * 2).rounded()),
            barHeightPx: Int((metrics.barHeight * 2).rounded()),
            controlYPx: Int((metrics.controlY * 2).rounded()),
            scaleMilli: Int((style.size.scale * 1000).rounded()),
            state: state
        )
        if let cached = originPlateCache[key] { return cached }

        let padPt: CGFloat = 3.0
        let scale: CGFloat = 2.0
        let capPt = max(1.0, min(floor(height) / 2 - 0.5, ceil((contour.cornerExtent + 1.5) * 2) / 2))
        let bakeWidth = max(ceil(contour.span), 2 * capPt + 4.0)
        let totalW = bakeWidth + 2 * padPt
        let totalH = height + 2 * padPt
        let pxW = max(1, Int((totalW * scale).rounded()))
        let pxH = max(1, Int((totalH * scale).rounded()))

        guard let ctx = CGContext(
            data: nil, width: pxW, height: pxH, bitsPerComponent: 8, bytesPerRow: pxW * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.translateBy(x: 0, y: CGFloat(pxH))
        ctx.scaleBy(x: scale, y: -scale)
        let verticalOffset = (CGFloat(pxH) / scale - height) / 2
        ctx.translateBy(x: padPt, y: verticalOffset)

        let rect = CGRect(x: 0, y: 0, width: bakeWidth, height: height)
        let outerPath = contour.path(in: rect)
        let innerInset: CGFloat = 0.85
        let innerPath = contour.inset(by: innerInset).path(in: rect.insetBy(dx: innerInset, dy: innerInset))

        switch state {
        case .selected, .pressed:
            let pressed = state == .pressed
            ctx.saveGState()
            ctx.addPath(outerPath)
            ctx.clip()
            ctx.setFillColor(
                CGColor(
                    srgbRed: pressed ? 0.008 : 0.015,
                    green: pressed ? 0.014 : 0.022,
                    blue: pressed ? 0.024 : 0.035,
                    alpha: pressed ? 0.72 : 0.56
                )
            )
            ctx.fill(rect)
            let cavityColors = [
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: pressed ? 0.70 : 0.58),
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: pressed ? 0.36 : 0.24),
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: pressed ? 0.24 : 0.16),
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: pressed ? 0.14 : 0.08),
            ] as CFArray
            if let grad = CGGradient(colorsSpace: colorSpace, colors: cavityColors, locations: [0, 0.20, 0.52, 1]) {
                ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 0, y: height), options: [])
            }
            ctx.restoreGState()

            ctx.saveGState()
            ctx.addPath(outerPath)
            ctx.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: pressed ? 0.80 : 0.72))
            ctx.setLineWidth(0.9)
            ctx.strokePath()
            ctx.restoreGState()

            ctx.saveGState()
            ctx.addPath(innerPath)
            ctx.setLineWidth(0.85)
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            let rimColors = [
                CGColor(srgbRed: 0.75, green: 0.80, blue: 0.85, alpha: pressed ? 0.05 : 0.08),
                CGColor(srgbRed: 0.75, green: 0.80, blue: 0.85, alpha: pressed ? 0.03 : 0.05),
                CGColor(srgbRed: 0.80, green: 0.87, blue: 0.93, alpha: pressed ? 0.15 : 0.25),
            ] as CFArray
            if let grad = CGGradient(colorsSpace: colorSpace, colors: rimColors, locations: [0, 0.5, 1]) {
                ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 0, y: height), options: [])
            }
            ctx.restoreGState()

        case .idle, .hovered:
            let hovered = state == .hovered
            let sNorm = Double(style.size.scale) / 0.8
            let horizonWidthPt = originHorizonBasePt * sNorm
            let barBreak = Double(metrics.barHeight) * originHorizonSplit - Double(metrics.controlY)
            let btnBreak = barBreak - 0.9 * sNorm
            let btnBend = max(1.8, horizonWidthPt * 0.95)
            let steps = 48
            var gColors: [CGColor] = []
            var gLocs: [CGFloat] = []
            gColors.reserveCapacity(steps + 1)
            gLocs.reserveCapacity(steps + 1)
            for s in 0...steps {
                let v = Double(s) / Double(steps)
                let yPt = v * Double(height)
                let lowerBtn = opticalSigmoid(yPt, center: btnBreak, widthPt: btnBend)
                let tUpper = min(1.0, max(0.0, yPt / max(1.0, btnBreak)))
                let capAlpha = 0.14 * (0.35 + 0.65 * pow(1.0 - tUpper, 1.3))
                let aboveBar = 1.0 - smoothstep(barBreak - 0.5 * sNorm, barBreak + horizonWidthPt * 0.8, yPt)
                let darkAlpha = 0.15 * (0.35 + 0.65 * aboveBar)
                if lowerBtn < 0.5 {
                    let alpha = capAlpha * (1.0 - lowerBtn * 2.0)
                    gColors.append(CGColor(srgbRed: 0.88, green: 0.91, blue: 0.95, alpha: alpha))
                } else {
                    let alpha = darkAlpha * ((lowerBtn - 0.5) * 2.0)
                    gColors.append(CGColor(srgbRed: 0.01, green: 0.02, blue: 0.03, alpha: alpha))
                }
                gLocs.append(CGFloat(v))
            }

            ctx.saveGState()
            ctx.addPath(outerPath)
            ctx.clip()
            if let grad = CGGradient(colorsSpace: colorSpace, colors: gColors as CFArray, locations: gLocs) {
                ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 0, y: height), options: [])
            }
            ctx.restoreGState()

            ctx.saveGState()
            ctx.addPath(outerPath)
            ctx.setLineWidth(0.85)
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            let outerRimColors = [
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.42),
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.52),
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.60),
            ] as CFArray
            if let grad = CGGradient(colorsSpace: colorSpace, colors: outerRimColors, locations: [0, 0.55, 1]) {
                ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 0, y: height), options: [])
            }
            ctx.restoreGState()

            ctx.saveGState()
            ctx.addPath(innerPath)
            ctx.setLineWidth(0.90)
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            let boost: CGFloat = hovered ? 1.45 : 1.0
            let innerRimColors = [
                CGColor(srgbRed: 0.92, green: 0.95, blue: 0.98, alpha: min(0.72, 0.42 * boost)),
                CGColor(srgbRed: 0.84, green: 0.88, blue: 0.92, alpha: 0.22 * boost),
                CGColor(srgbRed: 0.74, green: 0.79, blue: 0.84, alpha: 0.10),
                CGColor(srgbRed: 0.74, green: 0.79, blue: 0.84, alpha: 0.08),
                hovered
                    ? CGColor(srgbRed: 0.55, green: 0.94, blue: 1.0, alpha: 0.62)
                    : CGColor(srgbRed: 0.84, green: 0.89, blue: 0.94, alpha: 0.18),
            ] as CFArray
            if let grad = CGGradient(colorsSpace: colorSpace, colors: innerRimColors, locations: [0.0, 0.28, 0.54, 0.80, 1.0]) {
                ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 0, y: height), options: [])
            }
            ctx.restoreGState()
        }

        guard var finalCG = ctx.makeImage() else { return nil }
        let ciExtent = CGRect(x: 0, y: 0, width: pxW, height: pxH)
        let blurred = CIImage(cgImage: finalCG).applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 0.35 * scale]).cropped(to: ciExtent)
        if let rendered = ciContext.createCGImage(blurred, from: ciExtent, format: .RGBA8, colorSpace: colorSpace) {
            finalCG = rendered
        }

        let baked = BakedOriginPlate(image: Image(decorative: finalCG, scale: scale), padPt: padPt, capPt: capPt)
        originPlateCache[key] = baked
        return baked
    }
}

private struct OriginOrbSocket: View {
    let orbX: CGFloat
    let orbCenterY: CGFloat
    let orbRadius: CGFloat
    let scale: CGFloat

    var body: some View {
        let sNorm = scale / 0.8
        let wellRadius = orbRadius + 2.4 * scale
        let lipRadius = wellRadius + 1.25 * sNorm
        ZStack {
            Circle()
                .strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(0.62), location: 0.0),
                            .init(color: .black.opacity(0.42), location: 0.36),
                            .init(color: Color(0x7a8a98, opacity: 0.34), location: 0.56),
                            .init(color: Color(0xb6c8d8, opacity: 0.58), location: 0.78),
                            .init(color: Color(0xcfe0ee, opacity: 0.65), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: max(1.0, 1.35 * sNorm)
                )
                .frame(width: lipRadius * 2, height: lipRadius * 2)

            Circle()
                .fill(
                    RadialGradient(
                        stops: [
                            .init(color: Color(0x010307, opacity: 0.96), location: 0.0),
                            .init(color: Color(0x02050c, opacity: 0.92), location: 0.84),
                            .init(color: Color(0x060b14, opacity: 0.78), location: 0.96),
                            .init(color: Color(0x0a111c, opacity: 0.45), location: 1.0),
                        ],
                        center: .center,
                        startRadius: orbRadius * 0.70,
                        endRadius: wellRadius
                    )
                )
                .frame(width: wellRadius * 2, height: wellRadius * 2)

            Circle()
                .strokeBorder(.black.opacity(0.75), lineWidth: max(0.8, 0.95 * sNorm))
                .frame(width: wellRadius * 2, height: wellRadius * 2)
        }
        .blur(radius: 0.30)
        .position(x: orbX, y: orbCenterY)
    }
}

@available(macOS 26, *)
struct VistaBackdrop: View {
    let style: TaskbarStyle
    @Environment(\.accessibilityReduceTransparency) private var opaque
    private var modern: Bool { style.vistaEdition == .modern }

    private var finish: some View {
        let height = style.metrics.barHeight
        let x = style.metrics.leadingInset + style.launcherWidth(showLabel: false) / 2
        let radius = style.orbDiameter / 2
        let orbCenterY = height - style.launcherHeight + radius
        let rim = 3.5 * style.size.scale
        return ZStack {
            if modern {
                VistaOptics.modernBarSpecular(for: style)?
                    .blendMode(.screen)
                VStack(spacing: 0) {
                    Color.black.opacity(0.72).frame(height: 0.5)
                    LinearGradient(
                        stops: [
                            .init(color: .white.opacity(0.24), location: 0.0),
                            .init(color: .white.opacity(0.38), location: 0.32),
                            .init(color: .white.opacity(0.28), location: 0.68),
                            .init(color: .white.opacity(0.22), location: 1.0),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(height: 0.5)
                    .blendMode(.screen)
                    Spacer(minLength: 0)
                }
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [.black.opacity(0.75), Color(0x040912, opacity: 0.55), .clear],
                            center: .center,
                            startRadius: radius * 0.78,
                            endRadius: radius + rim + 1.5
                        )
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                vertical(.black.opacity(0.60), .white.opacity(0.14), Color(0x90d8ff, opacity: 0.28)),
                                lineWidth: 0.7
                            )
                            .padding(1.5)
                    )
                    .frame(width: 2 * (radius + rim), height: 2 * (radius + rim))
                    .position(x: x, y: orbCenterY)
            } else {
                VistaOptics.originBarSpecular(for: style)?
                    .blendMode(.plusLighter)
                VStack(spacing: 0) {
                    Color.black.opacity(0.45).frame(height: 0.65)
                    Spacer(minLength: 0)
                }
                OriginOrbSocket(orbX: x, orbCenterY: orbCenterY, orbRadius: radius, scale: style.size.scale)
            }
        }.clipped()
    }

    var body: some View {
        ZStack {
            if opaque {
                Color(modern ? 0x0c1119 : 0x141b24)
            } else {
                // Crop away the refracting rim without rasterizing the live clear glass.
                Color.clear.glassEffect(.clear, in: Rectangle()).padding(-16).clipped()
                if modern {
                    LinearGradient(
                        stops: [
                            .init(color: Color(0x04070d, opacity: 0.50), location: 0.0),
                            .init(color: Color(0x03060b, opacity: 0.58), location: 0.50),
                            .init(color: Color(0x020408, opacity: 0.66), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else {
                    Color(0x04070d, opacity: 0.72)
                }
            }
            finish
        }
    }
}

struct VistaButtonPlate: View {
    let value: TaskbarControlPresentation
    let dragImage: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    private var active: Bool { value.pressed || value.selected }

    @ViewBuilder private func originPlate() -> some View {
        let state: OriginPlateState = value.pressed ? .pressed : value.selected ? .selected : value.hovered ? .hovered : .idle
        if let baked = VistaOptics.originButtonPlate(
            contour: value.geometry.contour,
            height: value.geometry.size.height,
            style: value.style,
            state: state
        ) {
            let cap = baked.padPt + baked.capPt
            baked.image
                .resizable(capInsets: EdgeInsets(top: 0, leading: cap, bottom: 0, trailing: cap), resizingMode: .stretch)
                .padding(-baked.padPt)
        }
    }

    @ViewBuilder private func modernPlate(_ border: TaskbarControlShape) -> some View {
        if active {
            let pressed = value.pressed
            border.fill(Color(pressed ? 0x010307 : 0x02050a, opacity: pressed ? 0.68 : 0.52))
            border.fill(
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(pressed ? 0.74 : 0.62), location: 0.0),
                        .init(color: .black.opacity(pressed ? 0.34 : 0.22), location: 0.18),
                        .init(color: .black.opacity(pressed ? 0.10 : 0.0), location: 0.42),
                        .init(color: Color(0x6ab4ff, opacity: pressed ? 0.02 : 0.05), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            border.strokeBorder(.black.opacity(pressed ? 0.55 : 0.45), lineWidth: 1.5)
                .blur(radius: 1.0)
                .clipShape(border)
            border.strokeBorder(.black.opacity(pressed ? 0.76 : 0.68), lineWidth: 0.6)
            border.inset(by: 0.55).strokeBorder(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(pressed ? 0.02 : 0.04), location: 0.0),
                        .init(color: .clear, location: 0.25),
                        .init(color: .clear, location: 0.74),
                        .init(color: Color(0xcce8ff, opacity: pressed ? 0.16 : 0.28), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.75
            )
        } else {
            border.fill(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .clear, location: 0.52),
                        .init(color: .black.opacity(0.14), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            border.fill(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.15), location: 0.0),
                        .init(color: .white.opacity(0.06), location: 0.14),
                        .init(color: .clear, location: 0.28),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .blendMode(.screen)
            border.strokeBorder(
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.32), location: 0.0),
                        .init(color: .black.opacity(0.46), location: 0.55),
                        .init(color: .black.opacity(0.62), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.55
            )
            border.inset(by: 0.55).strokeBorder(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(value.hovered ? 0.56 : 0.40), location: 0.0),
                        .init(color: .white.opacity(value.hovered ? 0.22 : 0.14), location: 0.18),
                        .init(color: .white.opacity(0.025), location: 0.46),
                        .init(color: .white.opacity(0.03), location: 0.78),
                        .init(
                            color: Color(value.hovered ? 0x8ef2ff : 0xd6ecff, opacity: value.hovered ? 0.62 : 0.16),
                            location: 1.0
                        ),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.7
            )
            .blendMode(.screen)
        }
    }

    var body: some View {
        let border = TaskbarControlShape(geometry: value.geometry)
        let plain =
            value.geometry.title.isEmpty && value.geometry.badge.isEmpty
            && value.geometry.notificationBadge.isEmpty
        ZStack {
            if dragImage && !plain {
                if value.style.vistaEdition == .modern {
                    border.fill(vertical(Color(0x28323e), Color(0x0c1119), Color(0x070a10)))
                } else {
                    border.fill(vertical(Color(0x4b5560), Color(0x2e3640), Color(0x10151d), Color(0x0c1118)))
                }
            }
            if active || !plain {
                if value.style.vistaEdition == .modern {
                    modernPlate(border)
                } else {
                    originPlate()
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
