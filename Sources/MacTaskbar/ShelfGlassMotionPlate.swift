import AppKit
import SwiftUI

/// Renders an exterior drop shadow strictly outside `shape` via destinationOut masking.
struct ShelfExteriorShadow<S: Shape>: View {
    let shape: S
    let opacity: Double
    let radius: CGFloat
    let y: CGFloat

    static func padding(opacity: Double, radius: CGFloat, y: CGFloat) -> CGFloat? {
        guard opacity > 0, opacity.isFinite,
              radius > 0, radius.isFinite,
              y.isFinite else {
            return nil
        }
        let pad = ceil(radius * 2 + abs(y))
        return pad.isFinite ? pad : nil
    }

    var body: some View {
        if let pad = Self.padding(opacity: opacity, radius: radius, y: y) {
            shape.fill(Color.black)
                .shadow(color: Color.black.opacity(opacity), radius: radius, y: y)
                .overlay {
                    ZStack {
                        shape.fill(Color.black)
                        // Slight stroke clears the antialiased edge seam left by destinationOut.
                        shape.stroke(Color.black, lineWidth: 0.8)
                    }.blendMode(.destinationOut)
                }
                .padding(pad)
                .compositingGroup()
                .padding(-pad)
        }
    }
}

enum ShelfGlassVerticalSpan {
    static func normalized(shapeBounds: CGRect, containerSize: CGSize) -> (start: UnitPoint, end: UnitPoint)? {
        guard !shapeBounds.isNull, !shapeBounds.isEmpty,
              shapeBounds.minY.isFinite, shapeBounds.maxY.isFinite,
              containerSize.height > 0, containerSize.height.isFinite else {
            return nil
        }
        return (
            UnitPoint(x: 0.5, y: shapeBounds.minY / containerSize.height),
            UnitPoint(x: 0.5, y: shapeBounds.maxY / containerSize.height)
        )
    }
}

private struct ShelfGlassOuterRim<S: Shape>: View {
    let shape: S
    let top: Double
    let side: Double
    let bottom: Double
    let shapeBounds: CGRect
    let containerSize: CGSize

    var body: some View {
        if top > 0 || side > 0 || bottom > 0,
           let span = ShelfGlassVerticalSpan.normalized(shapeBounds: shapeBounds, containerSize: containerSize) {
            let sideStart = min(0.22, Double(16 / shapeBounds.height))
            let rimGradient = LinearGradient(
                stops: [
                    .init(color: .black.opacity(top), location: 0.00),
                    .init(color: .black.opacity(side), location: sideStart),
                    .init(color: .black.opacity(side), location: 1.0 - sideStart),
                    .init(color: .black.opacity(bottom), location: 1.00),
                ],
                startPoint: span.start,
                endPoint: span.end
            )
            shape.stroke(rimGradient, lineWidth: 1.0)
                .overlay { shape.fill(Color.black).blendMode(.destinationOut) }
                .compositingGroup()
        }
    }
}

struct ShelfGlassBevelProfile {
    let crestTop: Double
    let crestBottom: Double
    let crestWidth: CGFloat
    let bloomTop: Double
    let bloomBottom: Double
    let bloomDepth: CGFloat
}

private struct ShelfGlassSoftBevel<S: Shape>: View {
    let shape: S
    let profile: ShelfGlassBevelProfile
    let shapeBounds: CGRect
    let containerSize: CGSize

    var body: some View {
        if let span = ShelfGlassVerticalSpan.normalized(shapeBounds: shapeBounds, containerSize: containerSize) {
            ZStack {
                if profile.bloomTop > 0 || profile.bloomBottom > 0, profile.bloomDepth > 0 {
                    let d = min(0.28, Double(profile.bloomDepth / shapeBounds.height))
                    let bloom = LinearGradient(
                        stops: [
                            .init(color: .white.opacity(profile.bloomTop), location: 0.00),
                            .init(color: .white.opacity(profile.bloomTop * 0.62), location: d * 0.25),
                            .init(color: .white.opacity(profile.bloomTop * 0.25), location: d * 0.55),
                            .init(color: .clear, location: d),
                            .init(color: .clear, location: 1.0 - d),
                            .init(color: .white.opacity(profile.bloomBottom * 0.25), location: 1.0 - d * 0.55),
                            .init(color: .white.opacity(profile.bloomBottom * 0.62), location: 1.0 - d * 0.25),
                            .init(color: .white.opacity(profile.bloomBottom), location: 1.00),
                        ],
                        startPoint: span.start,
                        endPoint: span.end
                    )
                    shape.fill(bloom)
                }
                if profile.crestWidth > 0, profile.crestTop > 0 || profile.crestBottom > 0 {
                    let roll = min(0.38, Double(28 / shapeBounds.height))
                    let crest = LinearGradient(
                        stops: [
                            .init(color: .white.opacity(profile.crestTop), location: 0.00),
                            .init(color: .white.opacity(profile.crestTop * 0.72), location: roll * (10.0 / 38.0)),
                            .init(color: .white.opacity(profile.crestTop * 0.22), location: roll * (24.0 / 38.0)),
                            .init(color: .clear, location: roll),
                            .init(color: .clear, location: 1.0 - roll),
                            .init(color: .white.opacity(profile.crestBottom * 0.22), location: 1.0 - roll * (24.0 / 38.0)),
                            .init(color: .white.opacity(profile.crestBottom * 0.72), location: 1.0 - roll * (10.0 / 38.0)),
                            .init(color: .white.opacity(profile.crestBottom), location: 1.00),
                        ],
                        startPoint: span.start,
                        endPoint: span.end
                    )
                    shape.stroke(crest, lineWidth: profile.crestWidth)
                        .clipShape(shape)
                }
            }
        }
    }
}

/// Calibrated SDR substitute for native active `.glassEffect(.regular)` inside the
/// rasterized Genie mesh, matching its luminance, vertical-weighted outer hairline,
/// soft inner top/bottom glass bloom, surface-normal specular crest, and calibrated
/// exterior elevation shadow (matching the native Glass drop shadow hidden during
/// Genie) without duplicating persistent shadows or introducing inner/backdrop blur filters.
struct ShelfGlassMotionSurface<S: Shape>: View {
    let shape: S
    let opaque: Bool
    let fillWhite: Double
    let fillOpacity: Double
    let shapeBounds: CGRect
    let containerSize: CGSize
    var outerRimTop: Double = 0
    var outerRimSide: Double = 0
    var outerRimBottom: Double = 0
    var shadowOpacity: Double = 0
    var shadowRadius: CGFloat = 0
    var shadowY: CGFloat = 0
    var bevel: ShelfGlassBevelProfile = .init(crestTop: 0, crestBottom: 0, crestWidth: 0, bloomTop: 0, bloomBottom: 0, bloomDepth: 0)

    var body: some View {
        if opaque {
            shape.fill(Color(nsColor: .controlBackgroundColor))
                .overlay(shape.stroke(Color.primary.opacity(0.18), lineWidth: 0.5))
        } else {
            ZStack {
                if ShelfGlassVerticalSpan.normalized(shapeBounds: shapeBounds, containerSize: containerSize) != nil,
                   ShelfExteriorShadow<S>.padding(opacity: shadowOpacity, radius: shadowRadius, y: shadowY) != nil {
                    ShelfExteriorShadow(
                        shape: shape,
                        opacity: shadowOpacity,
                        radius: shadowRadius,
                        y: shadowY
                    )
                }
                if outerRimTop > 0 || outerRimSide > 0 || outerRimBottom > 0 {
                    ShelfGlassOuterRim(
                        shape: shape,
                        top: outerRimTop,
                        side: outerRimSide,
                        bottom: outerRimBottom,
                        shapeBounds: shapeBounds,
                        containerSize: containerSize
                    )
                }
                if fillOpacity > 0 {
                    shape.fill(Color(white: fillWhite).opacity(fillOpacity))
                }
                ShelfGlassSoftBevel(
                    shape: shape,
                    profile: bevel,
                    shapeBounds: shapeBounds,
                    containerSize: containerSize
                )
            }
        }
    }

    static func button(shape: S, shapeBounds: CGRect, containerSize: CGSize, dark: Bool, opaque: Bool) -> Self {
        let wide = shapeBounds.width > shapeBounds.height * 2
        let bevel: ShelfGlassBevelProfile = wide
            ? (dark
                ? .init(crestTop: 0.165, crestBottom: 0.175, crestWidth: 1.85, bloomTop: 0.068, bloomBottom: 0.072, bloomDepth: 6.5)
                : .init(crestTop: 0.39, crestBottom: 0.41, crestWidth: 1.9, bloomTop: 0.135, bloomBottom: 0.145, bloomDepth: 6.5))
            : (dark
                ? .init(crestTop: 0.15, crestBottom: 0.14, crestWidth: 1.8, bloomTop: 0.055, bloomBottom: 0.055, bloomDepth: 6.0)
                : .init(crestTop: 0.42, crestBottom: 0.36, crestWidth: 1.8, bloomTop: 0.11, bloomBottom: 0.10, bloomDepth: 6.0))
        return Self(
            shape: shape,
            opaque: opaque,
            fillWhite: dark ? 0.525 : 0.968,
            fillOpacity: dark ? 0.334 : 0.433,
            shapeBounds: shapeBounds,
            containerSize: containerSize,
            outerRimTop: dark ? 0.00 : 0.10,
            outerRimSide: dark ? 0.28 : 0.28,
            outerRimBottom: dark ? 0.00 : 0.13,
            shadowOpacity: dark ? 0.024 : 0.022,
            shadowRadius: 6.5,
            shadowY: 4.0,
            bevel: bevel
        )
    }

    static var folderShadowRadius: CGFloat { folderShadowRadius(large: true) }
    static var folderShadowY: CGFloat { folderShadowY(large: true) }
    static func folderShadowRadius(large: Bool) -> CGFloat { large ? 14.5 : 7.5 }
    static func folderShadowY(large: Bool) -> CGFloat { large ? 7.0 : 4.5 }
    static func folderShadowOpacity(dark: Bool, large: Bool = true) -> Double {
        large ? (dark ? 0.232 : 0.142) : (dark ? 0.055 : 0.048)
    }

    static func folder(shape: S, shapeBounds: CGRect, containerSize: CGSize, dark: Bool, opaque: Bool, includeShadow: Bool = false) -> Self {
        let bevel: ShelfGlassBevelProfile = dark
            ? .init(crestTop: 0.16, crestBottom: 0.10, crestWidth: 1.7, bloomTop: 0.055, bloomBottom: 0.045, bloomDepth: 7.5)
            : .init(crestTop: 0.38, crestBottom: 0.32, crestWidth: 1.8, bloomTop: 0.12, bloomBottom: 0.105, bloomDepth: 7.5)
        return Self(
            shape: shape,
            opaque: opaque,
            fillWhite: dark ? 0.425 : 0.995,
            fillOpacity: dark ? 0.345 : 0.465,
            shapeBounds: shapeBounds,
            containerSize: containerSize,
            outerRimTop: dark ? 0.00 : 0.09,
            outerRimSide: dark ? 0.36 : 0.34,
            outerRimBottom: dark ? 0.00 : 0.12,
            shadowOpacity: includeShadow ? folderShadowOpacity(dark: dark) : 0,
            shadowRadius: includeShadow ? folderShadowRadius : 0,
            shadowY: includeShadow ? folderShadowY : 0,
            bevel: bevel
        )
    }
}

private struct ShelfFolderSliceShape: Shape {
    let path: Path
    func path(in rect: CGRect) -> Path { path }
}

struct ShelfFolderGlassSlice {
    let plate: CGImage
    let platePad: CGFloat
    let plateCenter: CGRect
    let shadow: CGImage?
    let shadowPad: CGFloat
    let shadowCenter: CGRect
}

/// Renders one unstretched 9-slice plate and optional exterior shadow matching
/// `ShelfGlassMotionSurface.folder` for pure Core Animation folder transitions.
@MainActor enum ShelfFolderGlassSliceCache {
    private struct Key: Hashable {
        let dark: Bool
        let opaque: Bool
        let scaleTenths: Int
        let refHundredths: Int
        let capX: Int
        let capY: Int
        let sideW: Int
        let sideH: Int
    }
    private static var entries: [Key: ShelfFolderGlassSlice] = [:]

    static func slice(cornerReference: CGFloat, minSize: CGSize = CGSize(width: 80, height: 80), dark: Bool, opaque: Bool, scale: CGFloat, appearance: NSAppearance) -> ShelfFolderGlassSlice? {
        let safeScale = scale.isFinite && scale > 0 ? scale : 2
        let safeRef = cornerReference.isFinite && cornerReference > 0 ? cornerReference : 72
        let safeW = minSize.width.isFinite && minSize.width > 0 ? minSize.width : max(80, safeRef)
        let safeH = minSize.height.isFinite && minSize.height > 0 ? minSize.height : max(80, safeRef)
        let effectiveRef = min(safeRef, min(safeW, safeH))
        let cornerCap = ceil(effectiveRef * (373.0 / 1024.0)) + 1
        let maxCapX = max(CGFloat(1), floor(safeW / 2) - 1)
        let maxCapY = max(CGFloat(1), floor(safeH / 2) - 1)
        let capX = min(maxCapX, cornerCap)
        let capY = min(maxCapY, max(CGFloat(29), cornerCap))
        let sideW = max(CGFloat(80), 2 * capX + 16)
        // Shrink sideH below 80 only for sub-60pt dense folders so the clamped 0.38 crest
        // rolloff stays strictly inside capY and leaves the stretched middle strip clear.
        let sideH = capY >= 29 ? max(CGFloat(80), 2 * capY + 16) : max(2 * capY + 4, ceil(safeH))
        let key = Key(
            dark: dark,
            opaque: opaque,
            scaleTenths: Int((safeScale * 10).rounded()),
            refHundredths: Int((effectiveRef * 100).rounded()),
            capX: Int(capX),
            capY: Int(capY),
            sideW: Int(sideW),
            sideH: Int(sideH)
        )
        if let cached = entries[key] { return cached }
        let platePad: CGFloat = 1 // Preserves 0.5pt outer dark hairline outside body bounds.
        let plateCanvasW = sideW + 2 * platePad
        let plateCanvasH = sideH + 2 * platePad
        let bodyRect = CGRect(x: platePad, y: platePad, width: sideW, height: sideH)
        let plateShape = ShelfFolderSliceShape(path: Path(TemplateCapsule.path(in: bodyRect, cornerReferenceSize: effectiveRef)))
        let plateView = ShelfGlassMotionSurface.folder(
            shape: plateShape,
            shapeBounds: bodyRect,
            containerSize: CGSize(width: plateCanvasW, height: plateCanvasH),
            dark: dark,
            opaque: opaque,
            includeShadow: false
        )
        .frame(width: plateCanvasW, height: plateCanvasH)
        .environment(\.colorScheme, dark ? .dark : .light)

        var plateImage: CGImage?
        var shadowImage: CGImage?
        let shadowOpacity = ShelfGlassMotionSurface<ShelfFolderSliceShape>.folderShadowOpacity(dark: dark)
        let shadowRadius = ShelfGlassMotionSurface<ShelfFolderSliceShape>.folderShadowRadius
        let shadowY = ShelfGlassMotionSurface<ShelfFolderSliceShape>.folderShadowY
        let shadowPad = ShelfExteriorShadow<ShelfFolderSliceShape>.padding(opacity: shadowOpacity, radius: shadowRadius, y: shadowY) ?? 36
        let shadowCanvasW = sideW + 2 * shadowPad
        let shadowCanvasH = sideH + 2 * shadowPad

        appearance.performAsCurrentDrawingAppearance {
            let plateRenderer = ImageRenderer(content: plateView)
            plateRenderer.scale = safeScale
            plateImage = plateRenderer.cgImage
            if !opaque {
                let localShape = ShelfFolderSliceShape(path: Path(TemplateCapsule.path(in: CGRect(origin: .zero, size: CGSize(width: sideW, height: sideH)), cornerReferenceSize: effectiveRef)))
                let shadowView = ShelfExteriorShadow(
                    shape: localShape,
                    opacity: shadowOpacity,
                    radius: shadowRadius,
                    y: shadowY
                )
                .frame(width: sideW, height: sideH)
                .padding(shadowPad)
                .frame(width: shadowCanvasW, height: shadowCanvasH)
                let shadowRenderer = ImageRenderer(content: shadowView)
                shadowRenderer.scale = safeScale
                shadowImage = shadowRenderer.cgImage
            }
        }
        guard let plate = plateImage else { return nil }
        let plateCapX = capX + platePad
        let plateCapY = capY + platePad
        let plateCenter = CGRect(
            x: plateCapX / plateCanvasW,
            y: plateCapY / plateCanvasH,
            width: (plateCanvasW - 2 * plateCapX) / plateCanvasW,
            height: (plateCanvasH - 2 * plateCapY) / plateCanvasH
        )
        let shadowCapX = capX + shadowPad
        let shadowCapY = capY + shadowPad
        let shadowCenter = CGRect(
            x: shadowCapX / shadowCanvasW,
            y: shadowCapY / shadowCanvasH,
            width: (shadowCanvasW - 2 * shadowCapX) / shadowCanvasW,
            height: (shadowCanvasH - 2 * shadowCapY) / shadowCanvasH
        )
        let result = ShelfFolderGlassSlice(
            plate: plate,
            platePad: platePad,
            plateCenter: plateCenter,
            shadow: shadowImage,
            shadowPad: shadowPad,
            shadowCenter: shadowCenter
        )
        if entries.count >= 16 { entries.removeAll(keepingCapacity: true) }
        entries[key] = result
        return result
    }
}

/// Animates Core Animation hover and press feedback for App Panel header controls.
@MainActor enum ShelfHeaderHover {
    static let animationKey = "shelf-header-hover"
    static let pressAnimationKey = "shelf-header-press"
    static let enterDuration: TimeInterval = 0.09
    static let exitDuration: TimeInterval = 0.15

    static func setOpacity(_ target: Float, on layer: CALayer, animated: Bool) {
        let current = layer.presentation()?.opacity ?? layer.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: animationKey)
        layer.opacity = target
        if animated, !ShelfInteractionMotion.reduced, abs(current - target) > 0.001 {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = current
            fade.toValue = target
            fade.duration = target > current ? enterDuration : exitDuration
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ShelfMotionRate.configure(fade)
            layer.add(fade, forKey: animationKey)
        }
        CATransaction.commit()
    }

    static func pressTransform(scale: CGFloat, for layer: CALayer) -> CATransform3D {
        guard abs(scale - 1) > 0.0001 else { return CATransform3DIdentity }
        let dx = layer.bounds.width * (0.5 - layer.anchorPoint.x)
        let dy = layer.bounds.height * (0.5 - layer.anchorPoint.y)
        return CATransform3D(
            m11: scale, m12: 0, m13: 0, m14: 0,
            m21: 0, m22: scale, m23: 0, m24: 0,
            m31: 0, m32: 0, m33: 1, m34: 0,
            m41: dx * (1 - scale), m42: dy * (1 - scale), m43: 0, m44: 1
        )
    }

    static func setPressScale(_ scale: CGFloat, on layer: CALayer, animated: Bool) {
        let effective: CGFloat = ShelfInteractionMotion.reduced ? 1 : scale
        let target = pressTransform(scale: effective, for: layer)
        let current = layer.presentation()?.transform ?? layer.transform
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: pressAnimationKey)
        layer.transform = target
        if animated, !ShelfInteractionMotion.reduced, !CATransform3DEqualToTransform(current, target) {
            let spring = CASpringAnimation(keyPath: "transform")
            spring.mass = 1
            spring.stiffness = 520
            spring.damping = 28
            spring.initialVelocity = 0
            spring.fromValue = NSValue(caTransform3D: current)
            spring.toValue = NSValue(caTransform3D: target)
            spring.duration = spring.settlingDuration
            ShelfMotionRate.configure(spring)
            layer.add(spring, forKey: pressAnimationKey)
        }
        CATransaction.commit()
    }
}
