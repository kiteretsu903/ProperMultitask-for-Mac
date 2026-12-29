import AppKit
import SwiftUI
import TaskbarCore

struct ShelfCategoryDensitySnapshot {
    struct Card {
        let id: String
        let size: ShelfFolderSize
        let tileFrame: NSRect
        let artworkRect: NSRect
        let captionRect: NSRect
        let contour: ConcentricCapsule
        let previewImage: CGImage?
        let captionImage: CGImage?
        let previewCrossfading: Bool
        let captionCrossfading: Bool
        let badgeText: String?
        let badgeRect: NSRect?
        let badgeImage: CGImage?
        let badgeCrossfading: Bool
        let initialOpacity: Float
        let initialScale: CGFloat
    }
    let page: Int
    let cards: [Card]
    let pageByID: [String:Int]
    let fromInterruptedMorph: Bool
}

struct ShelfCategoryPreviewDensitySnapshot {
    struct Icon {
        let id: String
        let image: CGImage?
        let frame: NSRect
        let opacity: Float
    }
    struct Card {
        let id: String
        let size: ShelfFolderSize
        let artworkRect: NSRect
        let contour: ConcentricCapsule
        let cornerCenter: CGPoint
        let icons: [Icon]
        let glassSlice: ShelfFolderGlassSlice?
        let badgeText: String?
        let badgeRect: NSRect?
    }
    let page: Int
    let cards: [Card]
}

/// Pure Core Animation category density transitions:
/// - `4/9 ↔ Adaptive 18`: per-card 9-slice Glass / continuous-path Normal plates,
///   top-left-anchored 1:1 preview crossfades, and directional cross-page slides.
/// - `4 ↔ 9`: zero-screenshot per-icon `CALayer` transitions with animated plate
///   contours and deferred SwiftUI rebuilds.
@MainActor final class ShelfCategoryDensityMorph {
    static let duration: Double = 0.32
    static let previewDuration: Double = 0.30
    static let reducedDuration: Double = 0.10
    private static let previewEase = UnitCurve.bezier(startControlPoint:.init(x:0.2,y:0.8),endControlPoint:.init(x:0.2,y:1))
    private static let contourKey = "shelf-density-contour"
    private static let plateOpacityKey = "shelf-density-plate-opacity"

    private enum Mode { case fullCard, previewIcons }

    private struct ActivePreviewIcon {
        let id: String
        let layer: CALayer
        let image: CGImage?
        let fromFrame: NSRect
        let toFrame: NSRect
        let initialOpacity: Float
        let targetOpacity: Float
    }

    private struct ActivePreviewCard {
        let id: String
        let size: ShelfFolderSize
        let artworkRect: NSRect
        let fromContour: ConcentricCapsule
        let toContour: ConcentricCapsule
        let cornerCenter: CGPoint
        let icons: [ActivePreviewIcon]
        let toGlassSlice: ShelfFolderGlassSlice?
        let badgeText: String?
        let badgeRect: NSRect?
    }

    private struct ActiveCard {
        let id: String
        let size: ShelfFolderSize
        let fromContour: ConcentricCapsule
        let toContour: ConcentricCapsule
        let fromPreviewImage: CGImage?
        let toPreviewImage: CGImage?
        let fromCaptionImage: CGImage?
        let toCaptionImage: CGImage?
        let fromTileFrame: NSRect
        let toTileFrame: NSRect
        let fromArtworkRect: NSRect
        let toArtworkRect: NSRect
        let fromCaptionRect: NSRect
        let toCaptionRect: NSRect
        let fromBadgeText: String?
        let toBadgeText: String?
        let fromBadgeRect: NSRect?
        let toBadgeRect: NSRect?
        let fromBadgeImage: CGImage?
        let toBadgeImage: CGImage?
        let initialOpacity: Float
        let initialScale: CGFloat
        let artworkMask: CALayer?
        let oldPreviewLayer: CALayer?
        let newPreviewLayer: CALayer?
        let oldCaptionLayer: CALayer?
        let newCaptionLayer: CALayer
        let oldBadgeLayer: CALayer?
        let newBadgeLayer: CALayer?
        let groupLayer: CALayer?
        let exiting: Bool
        let directional: Bool
    }

    let overlay = ShelfDragOverlay()
    private weak var scroll: ShelfScrollView?
    private var start: CFTimeInterval = 0
    private var activeDuration: Double = duration
    private var reduced = false
    private var scale: CGFloat = 2
    private var completionWork: DispatchWorkItem?
    private var activeMode: Mode?
    private var activeCards: [ActiveCard] = []
    private var activePreviewCards: [ActivePreviewCard] = []
    private var previewIconLayersByID: [String:[CALayer]] = [:]
    private var livePreviewImages: [String:CGImage] = [:]
    private var hiddenPreviewTiles: [ShelfTile] = []
    private var animatedShapeLayers: [CAShapeLayer] = []
    private var animatedGlassPlateLayers: [CALayer] = []
    private var temporaryGlassPlateLayers: [CALayer] = []
    private var ownedLayers: [CALayer] = []

    var isFullCardMorph: Bool { activeMode == .fullCard }
    var isPreviewMorph: Bool { activeMode == .previewIcons }

    init() {
        overlay.wantsLayer = true
        overlay.clipsToBounds = false
        overlay.setAccessibilityElement(false)
        overlay.setAccessibilityHidden(true)
    }

    private static func easeOut(_ t:Double) -> Double {
        let remaining = 1-t
        return 1-remaining*remaining*remaining
    }
    private func progress(at time: CFTimeInterval = CACurrentMediaTime()) -> Double {
        let fraction = min(1,max(0,(time-start)/activeDuration))
        return reduced ? fraction : Self.easeOut(fraction)
    }
    private func previewProgress(at time: CFTimeInterval = CACurrentMediaTime()) -> Double {
        let fraction = min(1,max(0,(time-start)/activeDuration))
        return reduced ? fraction : Self.previewEase.value(at:fraction)
    }

    private static func lerp(_ a: ConcentricCapsule, _ b: ConcentricCapsule, _ t: Double) -> ConcentricCapsule {
        ConcentricCapsule(iconSide:a.iconSide+(b.iconSide-a.iconSide)*t,padding:a.padding+(b.padding-a.padding)*t)
    }

    private static func lerp(_ a: NSRect, _ b: NSRect, _ t: Double) -> NSRect {
        let p = CGFloat(t)
        return NSRect(x:a.minX+(b.minX-a.minX)*p,y:a.minY+(b.minY-a.minY)*p,
                      width:a.width+(b.width-a.width)*p,height:a.height+(b.height-a.height)*p)
    }

    private static func composite(_ layers: [(image: CGImage?, size: NSSize, opacity: Double)],
                                  into canvasSize: NSSize, scale: CGFloat, centered: Bool) -> CGImage? {
        let active = layers.filter { $0.image != nil && $0.opacity > 0.001 }
        guard !active.isEmpty else { return nil }
        if active.count == 1, active[0].opacity >= 0.999,
           abs(active[0].size.width-canvasSize.width) < 0.5,
           abs(active[0].size.height-canvasSize.height) < 0.5 {
            return active[0].image
        }
        let width = max(1,Int((canvasSize.width*scale).rounded()))
        let height = max(1,Int((canvasSize.height*scale).rounded()))
        let ctx = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                            space:CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        for entry in active {
            guard let img = entry.image else { continue }
            ctx.saveGState()
            ctx.setAlpha(CGFloat(min(1,max(0,entry.opacity))))
            let w = entry.size.width*scale, h = entry.size.height*scale
            // Core Graphics origin is bottom-left: previews pin top-left, captions stay centered.
            let x = centered ? (CGFloat(width)-w)/2 : 0
            let y = centered ? (CGFloat(height)-h)/2 : CGFloat(height)-h
            ctx.draw(img,in:CGRect(x:x,y:y,width:w,height:h))
            ctx.restoreGState()
        }
        return ctx.makeImage()
    }

    func currentPresentationSnapshot(page: Int, pageByID: [String:Int]) -> ShelfCategoryDensitySnapshot {
        let p = progress()
        var seen = Set<String>()
        var cards: [ShelfCategoryDensitySnapshot.Card] = []
        for card in activeCards.sorted(by: { !$0.exiting && $1.exiting }) where seen.insert(card.id).inserted {
            let groupOpacity: Float
            let groupScale: CGFloat
            if let group = card.groupLayer {
                if let pres = group.presentation() {
                    groupOpacity = pres.opacity
                    groupScale = hypot(pres.transform.m11,pres.transform.m12)
                } else {
                    let f = card.exiting ? p : (1-p)
                    groupOpacity = card.directional
                        ? (card.exiting ? card.initialOpacity*Float(1-ShelfFolderMorph.fade(p,from:0.0,to:0.65))
                                        : Float(ShelfFolderMorph.fade(p,from:0.25,to:1.0)))
                        : card.initialOpacity
                    groupScale = card.directional
                        ? (card.exiting ? card.initialScale+(0.94-card.initialScale)*CGFloat(p)
                                        : 0.94+(1-0.94)*CGFloat(p))
                        : card.initialScale+(1-card.initialScale)*CGFloat(1-f)
                }
            } else {
                groupOpacity = 1
                groupScale = 1
            }
            if groupOpacity <= 0.05 { continue }

            let tileRect: NSRect
            if let group = card.groupLayer, let pres = group.presentation() {
                let offset = CGPoint(x:pres.transform.m41,y:pres.transform.m42)
                let base = card.exiting ? card.fromTileFrame : card.toTileFrame
                tileRect = base.offsetBy(dx:offset.x,dy:offset.y)
            } else {
                tileRect = Self.lerp(card.fromTileFrame,card.toTileFrame,p)
            }

            let artworkRect: NSRect
            if let mask = card.artworkMask, let pres = mask.presentation() {
                let raw = NSRect(x:pres.position.x-pres.bounds.width/2,y:pres.position.y-pres.bounds.height/2,
                                 width:pres.bounds.width,height:pres.bounds.height)
                if let group = card.groupLayer, let gPres = group.presentation() {
                    artworkRect = raw.offsetBy(dx:gPres.transform.m41,dy:gPres.transform.m42)
                } else {
                    artworkRect = raw
                }
            } else {
                artworkRect = Self.lerp(card.fromArtworkRect,card.toArtworkRect,p)
            }

            let captionCenter: CGPoint
            if let pres = card.newCaptionLayer.presentation() {
                if let group = card.groupLayer, let gPres = group.presentation() {
                    captionCenter = CGPoint(x:pres.position.x+gPres.transform.m41,y:pres.position.y+gPres.transform.m42)
                } else {
                    captionCenter = pres.position
                }
            } else {
                let lerped = Self.lerp(card.fromCaptionRect,card.toCaptionRect,p)
                captionCenter = CGPoint(x:lerped.midX,y:lerped.midY)
            }

            let oldPrevAlpha = Double(card.oldPreviewLayer?.presentation()?.opacity ?? (card.oldPreviewLayer == nil ? 0 : Float(1-ShelfFolderMorph.fade(p,from:0.0,to:0.65))))
            let newPrevAlpha = Double(card.newPreviewLayer?.presentation()?.opacity ?? Float(card.oldPreviewLayer == nil ? 1 : ShelfFolderMorph.fade(p,from:0.20,to:1.0)))
            let previewCrossfading = reduced || (card.oldPreviewLayer != nil && (oldPrevAlpha > 0.001 || newPrevAlpha < 0.999))
            let displayedPreview = Self.composite([
                (card.fromPreviewImage,card.fromArtworkRect.size,oldPrevAlpha),
                (card.toPreviewImage,card.toArtworkRect.size,newPrevAlpha)
            ],into:artworkRect.size,scale:scale,centered:false) ?? card.toPreviewImage ?? card.fromPreviewImage

            let oldCapAlpha = Double(card.oldCaptionLayer?.presentation()?.opacity ?? (card.oldCaptionLayer == nil ? 0 : Float(1-ShelfFolderMorph.fade(p,from:0.0,to:0.55))))
            let newCapAlpha = Double(card.newCaptionLayer.presentation()?.opacity ?? Float(card.oldCaptionLayer == nil ? 1 : ShelfFolderMorph.fade(p,from:0.20,to:1.0)))
            let captionCrossfading = reduced || (card.oldCaptionLayer != nil && (oldCapAlpha > 0.001 || newCapAlpha < 0.999))
            let captionLayers: [(image: CGImage?, size: NSSize, opacity: Double)] = [
                (card.fromCaptionImage,card.fromCaptionRect.size,oldCapAlpha),
                (card.toCaptionImage,card.toCaptionRect.size,newCapAlpha)
            ]
            let activeCaptionSizes = captionLayers.compactMap { $0.image != nil && $0.opacity > 0.001 ? $0.size : nil }
            let captionSize = NSSize(
                width:activeCaptionSizes.map(\.width).max() ?? card.toCaptionRect.width,
                height:activeCaptionSizes.map(\.height).max() ?? card.toCaptionRect.height
            )
            let captionRect = NSRect(x:captionCenter.x-captionSize.width/2,y:captionCenter.y-captionSize.height/2,
                                     width:captionSize.width,height:captionSize.height)
            let displayedCaption = Self.composite(captionLayers,into:captionSize,scale:scale,centered:true) ?? card.toCaptionImage ?? card.fromCaptionImage

            let badgePad = NotificationBadgeStyle.snapshotShadowPad
            let oldBadgeAlpha = Double(card.oldBadgeLayer?.presentation()?.opacity ?? (card.oldBadgeLayer == nil ? 0 : Float(1-ShelfFolderMorph.fade(p,from:0.0,to:0.55))))
            let newBadgeAlpha = Double(card.newBadgeLayer?.presentation()?.opacity ?? (card.newBadgeLayer == nil ? 0 : Float(card.oldBadgeLayer == nil ? 1 : ShelfFolderMorph.fade(p,from:0.20,to:1.0))))
            let badgeCrossfading = reduced || (card.oldBadgeLayer != nil && (oldBadgeAlpha > 0.001 || newBadgeAlpha < 0.999))
            let resolvedBadgeText: String?
            let resolvedBadgeRect: NSRect?
            let resolvedBadgeImage: CGImage?
            if let activeSize = (newBadgeAlpha >= oldBadgeAlpha ? (card.toBadgeRect?.size ?? card.fromBadgeRect?.size) : (card.fromBadgeRect?.size ?? card.toBadgeRect?.size)),
               card.fromBadgeImage != nil || card.toBadgeImage != nil {
                let badgeCenter: CGPoint
                let liveBadgeLayer = (newBadgeAlpha >= oldBadgeAlpha ? card.newBadgeLayer : card.oldBadgeLayer) ?? card.newBadgeLayer ?? card.oldBadgeLayer
                if let pres = liveBadgeLayer?.presentation() {
                    if let group = card.groupLayer, let gPres = group.presentation() {
                        badgeCenter = CGPoint(x:pres.position.x+gPres.transform.m41,y:pres.position.y+gPres.transform.m42)
                    } else {
                        badgeCenter = pres.position
                    }
                } else {
                    let fallbackFrom = card.fromBadgeRect ?? card.toBadgeRect!
                    let fallbackTo = card.toBadgeRect ?? card.fromBadgeRect!
                    let lerped = Self.lerp(fallbackFrom,fallbackTo,p)
                    badgeCenter = CGPoint(x:lerped.midX,y:lerped.midY)
                }
                let badgeRect = NSRect(x:badgeCenter.x-activeSize.width/2,y:badgeCenter.y-activeSize.height/2,
                                       width:activeSize.width,height:activeSize.height)
                let paddedCanvasSize = NSSize(width:activeSize.width+2*badgePad,height:activeSize.height+2*badgePad)
                let badgeLayers: [(image: CGImage?, size: NSSize, opacity: Double)] = [
                    (card.fromBadgeImage, card.fromBadgeRect.map { NSSize(width:$0.width+2*badgePad,height:$0.height+2*badgePad) } ?? paddedCanvasSize, oldBadgeAlpha),
                    (card.toBadgeImage, card.toBadgeRect.map { NSSize(width:$0.width+2*badgePad,height:$0.height+2*badgePad) } ?? paddedCanvasSize, newBadgeAlpha)
                ]
                if let composited = Self.composite(badgeLayers,into:paddedCanvasSize,scale:scale,centered:true) {
                    resolvedBadgeImage = composited
                    resolvedBadgeRect = badgeRect
                    resolvedBadgeText = newBadgeAlpha >= oldBadgeAlpha ? (card.toBadgeText ?? card.fromBadgeText) : (card.fromBadgeText ?? card.toBadgeText)
                } else {
                    resolvedBadgeText = nil
                    resolvedBadgeRect = nil
                    resolvedBadgeImage = nil
                }
            } else {
                resolvedBadgeText = nil
                resolvedBadgeRect = nil
                resolvedBadgeImage = nil
            }

            cards.append(.init(id:card.id,size:card.size,tileFrame:tileRect,artworkRect:artworkRect,captionRect:captionRect,
                               contour:Self.lerp(card.fromContour,card.toContour,p),previewImage:displayedPreview,captionImage:displayedCaption,
                               previewCrossfading:previewCrossfading,captionCrossfading:captionCrossfading,
                               badgeText:resolvedBadgeText,badgeRect:resolvedBadgeRect,
                               badgeImage:resolvedBadgeImage,badgeCrossfading:badgeCrossfading,
                               initialOpacity:groupOpacity,initialScale:groupScale))
        }
        return ShelfCategoryDensitySnapshot(page:page,cards:cards,pageByID:pageByID,fromInterruptedMorph:true)
    }

    func currentPreviewDensitySnapshot(page: Int) -> ShelfCategoryPreviewDensitySnapshot {
        let p = previewProgress()
        let cards = activePreviewCards.map { card -> ShelfCategoryPreviewDensitySnapshot.Card in
            let icons = card.icons.compactMap { icon -> ShelfCategoryPreviewDensitySnapshot.Icon? in
                let pres = icon.layer.presentation()
                let opacity = pres?.opacity ?? (icon.initialOpacity+(icon.targetOpacity-icon.initialOpacity)*Float(p))
                guard opacity > 0.01 else { return nil }
                let frame: NSRect
                if let pres {
                    let sx = hypot(pres.transform.m11,pres.transform.m12)
                    let sy = hypot(pres.transform.m21,pres.transform.m22)
                    let width = pres.bounds.width*sx
                    let height = pres.bounds.height*sy
                    frame = NSRect(x:pres.position.x-width/2,y:pres.position.y-height/2,width:width,height:height)
                } else {
                    frame = Self.lerp(icon.fromFrame,icon.toFrame,p)
                }
                return .init(id:icon.id,image:livePreviewImages[icon.id] ?? icon.image,frame:frame,opacity:opacity)
            }
            return .init(id:card.id,size:card.size,artworkRect:card.artworkRect,
                         contour:Self.lerp(card.fromContour,card.toContour,p),
                         cornerCenter:card.cornerCenter,icons:icons,
                         glassSlice:card.toGlassSlice,badgeText:card.badgeText,badgeRect:card.badgeRect)
        }
        return ShelfCategoryPreviewDensitySnapshot(page:page,cards:cards)
    }

    func refreshArtwork(_ images: [String:CGImage]) {
        guard isPreviewMorph, !images.isEmpty else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (id,image) in images {
            livePreviewImages[id] = image
            guard let layers = previewIconLayersByID[id] else { continue }
            for layer in layers {
                layer.backgroundColor = nil
                layer.cornerRadius = 0
                layer.contents = image
            }
        }
        CATransaction.commit()
    }

    func startPreviewDensity(in canvas: ShelfCanvas, from before: ShelfCategoryPreviewDensitySnapshot,
                             to after: ShelfCategoryPreviewDensitySnapshot, tiles: [String:ShelfTile],
                             completion: @escaping () -> Void) {
        teardown(restoring:canvas.scroll)
        activeMode = .previewIcons
        scroll = canvas.scroll
        reduced = ShelfInteractionMotion.reduced
        activeDuration = reduced ? Self.reducedDuration : Self.previewDuration
        let dark = canvas.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let scale = canvas.window?.backingScaleFactor ?? 2
        self.scale = scale
        let glass = canvas.rendersLiquidGlass
        let beforeMap = Dictionary(uniqueKeysWithValues:before.cards.map { ($0.id,$0) })
        let baseTiming = reduced ? CAMediaTimingFunction(name:.linear) : CAMediaTimingFunction(controlPoints:0.2,0.8,0.2,1)
        var pendingAnimations: [(CALayer, String, CAPropertyAnimation)] = []
        var placeholderColor: CGColor?
        canvas.effectiveAppearance.performAsCurrentDrawingAppearance {
            placeholderColor = NSColor.quaternaryLabelColor.cgColor
        }

        func queueBasic(_ layer: CALayer, _ key: String, animationKey: String? = nil, from: Any, to: Any) {
            let anim = CABasicAnimation(keyPath:key)
            anim.fromValue = from
            anim.toValue = to
            anim.duration = activeDuration
            anim.timingFunction = baseTiming
            anim.fillMode = .both
            anim.isRemovedOnCompletion = false
            ShelfMotionRate.configure(anim)
            pendingAnimations.append((layer,animationKey ?? ("shelf-density-"+key),anim))
        }

        func makePreviewIconLayer(id: String, image: CGImage?, size: NSSize) -> CALayer {
            let layer = CALayer()
            layer.bounds = CGRect(origin:.zero,size:size)
            layer.contentsGravity = .resizeAspect
            layer.contentsScale = scale
            layer.contentsFormat = .RGBA8Uint
            if #available(macOS 26.0, *) { layer.preferredDynamicRange = .standard }
            let resolved = livePreviewImages[id] ?? image
            if let resolved, resolved !== ShelfTileContent.placeholder {
                layer.contents = resolved
                livePreviewImages[id] = resolved
            } else {
                layer.backgroundColor = placeholderColor
                layer.cornerCurve = .continuous
                layer.cornerRadius = min(size.width,size.height)*0.2
            }
            previewIconLayersByID[id,default:[]].append(layer)
            return layer
        }

        CATransaction.begin(); CATransaction.setDisableActions(true)
        overlay.frame = canvas.rootBackdrop.bounds
        canvas.rootBackdrop.addSubview(overlay,positioned:.above,relativeTo:canvas.browseStage)
        let rootLayer = overlay.layer!

        for new in after.cards {
            guard let old = beforeMap[new.id], let tile = tiles[new.id] else { continue }
            tile.visual.motion.update { $0.hidePreviews = true }
            hiddenPreviewTiles.append(tile)

            if old.contour != new.contour {
                if glass {
                    let plate = tile.visual.state.folderPlate(liquidGlass:true)
                    if let oldSlice = old.glassSlice, let slot = plate.layer.superlayer {
                        let oldPlateLayer = CALayer()
                        oldPlateLayer.contents = oldSlice.plate
                        oldPlateLayer.contentsScale = scale
                        oldPlateLayer.contentsCenter = oldSlice.plateCenter
                        oldPlateLayer.contentsGravity = .resize
                        oldPlateLayer.contentsFormat = .RGBA8Uint
                        if #available(macOS 26.0, *) { oldPlateLayer.preferredDynamicRange = .standard }
                        let artInSlot = plate.layer.frame.insetBy(dx:plate.pad,dy:plate.pad)
                        oldPlateLayer.frame = artInSlot.insetBy(dx:-oldSlice.platePad,dy:-oldSlice.platePad)
                        temporaryGlassPlateLayers.append(oldPlateLayer)
                        if opaque {
                            // Keep the smaller-radius (larger-area) layer static underneath so
                            // opaque interior coverage stays 100% throughout the corner transition.
                            if old.contour.cornerExtent >= new.contour.cornerExtent {
                                oldPlateLayer.opacity = 1
                                slot.insertSublayer(oldPlateLayer,below:plate.layer)
                                animatedGlassPlateLayers.append(plate.layer)
                                plate.layer.opacity = 1
                                queueBasic(plate.layer,"opacity",animationKey:Self.plateOpacityKey,from:Double(0),to:Double(1))
                            } else {
                                oldPlateLayer.opacity = 0
                                slot.insertSublayer(oldPlateLayer,above:plate.layer)
                                queueBasic(oldPlateLayer,"opacity",animationKey:Self.plateOpacityKey,from:Double(1),to:Double(0))
                            }
                        } else {
                            oldPlateLayer.opacity = 0
                            slot.insertSublayer(oldPlateLayer,below:plate.layer)
                            animatedGlassPlateLayers.append(plate.layer)
                            plate.layer.opacity = 1
                            queueBasic(plate.layer,"opacity",animationKey:Self.plateOpacityKey,from:Double(0),to:Double(1))
                            let fillAlpha = dark ? 0.345 : 0.465
                            let anim = CAKeyframeAnimation(keyPath:"opacity")
                            let steps = reduced ? 24 : 36
                            anim.values = (0...steps).map { step in
                                let fraction = Double(step)/Double(steps)
                                let t = reduced ? fraction : Self.previewEase.value(at:fraction)
                                return (1-t)/max(0.001,1-t*fillAlpha)
                            }
                            anim.calculationMode = .linear
                            anim.duration = activeDuration
                            anim.fillMode = .both
                            anim.isRemovedOnCompletion = false
                            ShelfMotionRate.configure(anim)
                            pendingAnimations.append((oldPlateLayer,Self.plateOpacityKey,anim))
                        }
                    }
                } else if let shape = tile.visual.state.folderPlate(liquidGlass:false).layer as? CAShapeLayer {
                    let anim = CAKeyframeAnimation(keyPath:"path")
                    let steps = reduced ? 24 : 36
                    anim.values = (0...steps).map { step in
                        let fraction = Double(step)/Double(steps)
                        let t = reduced ? fraction : Self.previewEase.value(at:fraction)
                        return Self.lerp(old.contour,new.contour,t).path(in:shape.bounds)
                    }
                    anim.calculationMode = .linear
                    anim.duration = activeDuration
                    anim.fillMode = .both
                    anim.isRemovedOnCompletion = false
                    ShelfMotionRate.configure(anim)
                    animatedShapeLayers.append(shape)
                    pendingAnimations.append((shape,Self.contourKey,anim))
                }
            }

            let oldIcons = Dictionary(uniqueKeysWithValues:old.icons.map { ($0.id,$0) })
            let newIcons = Dictionary(uniqueKeysWithValues:new.icons.map { ($0.id,$0) })
            var cardIcons: [ActivePreviewIcon] = []
            var retiringLayers: [CALayer] = []
            var enteringLayers: [CALayer] = []
            var sharedLayers: [CALayer] = []

            for oldIcon in old.icons where newIcons[oldIcon.id] == nil {
                let layer = makePreviewIconLayer(id:oldIcon.id,image:oldIcon.image,size:oldIcon.frame.size)
                let endFrame: NSRect
                if reduced {
                    endFrame = oldIcon.frame
                    layer.position = CGPoint(x:oldIcon.frame.midX,y:oldIcon.frame.midY)
                } else {
                    let scaledSize = NSSize(width:oldIcon.frame.width*0.55,height:oldIcon.frame.height*0.55)
                    endFrame = NSRect(x:new.cornerCenter.x-scaledSize.width/2,y:new.cornerCenter.y-scaledSize.height/2,
                                      width:scaledSize.width,height:scaledSize.height)
                    layer.position = new.cornerCenter
                    layer.transform = CATransform3DMakeScale(0.55,0.55,1)
                    queueBasic(layer,"position",
                               from:NSValue(point:NSPoint(x:oldIcon.frame.midX,y:oldIcon.frame.midY)),
                               to:NSValue(point:new.cornerCenter))
                    queueBasic(layer,"transform",
                               from:NSValue(caTransform3D:CATransform3DIdentity),
                               to:NSValue(caTransform3D:CATransform3DMakeScale(0.55,0.55,1)))
                }
                layer.opacity = 0
                queueBasic(layer,"opacity",from:Double(oldIcon.opacity),to:Double(0))
                retiringLayers.append(layer)
                cardIcons.append(.init(id:oldIcon.id,layer:layer,image:oldIcon.image,
                                       fromFrame:oldIcon.frame,toFrame:endFrame,
                                       initialOpacity:oldIcon.opacity,targetOpacity:0))
            }

            for newIcon in new.icons where oldIcons[newIcon.id] == nil {
                let layer = makePreviewIconLayer(id:newIcon.id,image:newIcon.image,size:newIcon.frame.size)
                layer.position = CGPoint(x:newIcon.frame.midX,y:newIcon.frame.midY)
                let startFrame: NSRect
                if reduced {
                    startFrame = newIcon.frame
                } else {
                    let scaledSize = NSSize(width:newIcon.frame.width*0.55,height:newIcon.frame.height*0.55)
                    startFrame = NSRect(x:old.cornerCenter.x-scaledSize.width/2,y:old.cornerCenter.y-scaledSize.height/2,
                                        width:scaledSize.width,height:scaledSize.height)
                    queueBasic(layer,"position",
                               from:NSValue(point:old.cornerCenter),
                               to:NSValue(point:NSPoint(x:newIcon.frame.midX,y:newIcon.frame.midY)))
                    queueBasic(layer,"transform",
                               from:NSValue(caTransform3D:CATransform3DMakeScale(0.55,0.55,1)),
                               to:NSValue(caTransform3D:CATransform3DIdentity))
                }
                layer.opacity = 1
                queueBasic(layer,"opacity",from:Double(0),to:Double(1))
                enteringLayers.append(layer)
                cardIcons.append(.init(id:newIcon.id,layer:layer,image:newIcon.image,
                                       fromFrame:startFrame,toFrame:newIcon.frame,
                                       initialOpacity:0,targetOpacity:1))
            }

            for newIcon in new.icons {
                guard let oldIcon = oldIcons[newIcon.id] else { continue }
                let layer = makePreviewIconLayer(id:newIcon.id,image:newIcon.image ?? oldIcon.image,size:newIcon.frame.size)
                layer.position = CGPoint(x:newIcon.frame.midX,y:newIcon.frame.midY)
                layer.opacity = 1
                if reduced {
                    let startsAt: Float
                    if abs(oldIcon.frame.minX-newIcon.frame.minX) > 0.05 || abs(oldIcon.frame.minY-newIcon.frame.minY) > 0.05 ||
                        abs(oldIcon.frame.width-newIcon.frame.width) > 0.05 || abs(oldIcon.frame.height-newIcon.frame.height) > 0.05 {
                        let oldLayer = makePreviewIconLayer(id:oldIcon.id,image:oldIcon.image ?? newIcon.image,size:oldIcon.frame.size)
                        oldLayer.position = CGPoint(x:oldIcon.frame.midX,y:oldIcon.frame.midY)
                        oldLayer.opacity = 0
                        queueBasic(oldLayer,"opacity",from:Double(oldIcon.opacity),to:Double(0))
                        retiringLayers.append(oldLayer)
                        queueBasic(layer,"opacity",from:Double(0),to:Double(1))
                        startsAt = 0
                    } else {
                        if oldIcon.opacity < 0.999 {
                            queueBasic(layer,"opacity",from:Double(oldIcon.opacity),to:Double(1))
                        }
                        startsAt = oldIcon.opacity
                    }
                    sharedLayers.append(layer)
                    cardIcons.append(.init(id:newIcon.id,layer:layer,image:newIcon.image ?? oldIcon.image,
                                           fromFrame:newIcon.frame,toFrame:newIcon.frame,
                                           initialOpacity:startsAt,targetOpacity:1))
                } else {
                    if abs(oldIcon.frame.midX-newIcon.frame.midX) > 0.05 || abs(oldIcon.frame.midY-newIcon.frame.midY) > 0.05 {
                        queueBasic(layer,"position",
                                   from:NSValue(point:NSPoint(x:oldIcon.frame.midX,y:oldIcon.frame.midY)),
                                   to:NSValue(point:NSPoint(x:newIcon.frame.midX,y:newIcon.frame.midY)))
                    }
                    let sx = oldIcon.frame.width/max(1,newIcon.frame.width)
                    let sy = oldIcon.frame.height/max(1,newIcon.frame.height)
                    if abs(sx-1) > 0.001 || abs(sy-1) > 0.001 {
                        queueBasic(layer,"transform",
                                   from:NSValue(caTransform3D:CATransform3DMakeScale(sx,sy,1)),
                                   to:NSValue(caTransform3D:CATransform3DIdentity))
                    }
                    if oldIcon.opacity < 0.999 {
                        queueBasic(layer,"opacity",from:Double(oldIcon.opacity),to:Double(1))
                    }
                    sharedLayers.append(layer)
                    cardIcons.append(.init(id:newIcon.id,layer:layer,image:newIcon.image ?? oldIcon.image,
                                           fromFrame:oldIcon.frame,toFrame:newIcon.frame,
                                           initialOpacity:oldIcon.opacity,targetOpacity:1))
                }
            }

            for layer in retiringLayers+enteringLayers+sharedLayers {
                rootLayer.addSublayer(layer)
                ownedLayers.append(layer)
            }
            if let badgeText = new.badgeText, let badgeRect = new.badgeRect,
               let badgeImage = NotificationBadgeStyle.renderShelfBadgeImage(text:badgeText,dark:dark,scale:scale) {
                let pad = NotificationBadgeStyle.snapshotShadowPad
                let badgeLayer = CALayer()
                badgeLayer.contents = badgeImage
                badgeLayer.contentsScale = scale
                badgeLayer.contentsGravity = .resizeAspect
                badgeLayer.contentsFormat = .RGBA8Uint
                if #available(macOS 26.0, *) { badgeLayer.preferredDynamicRange = .standard }
                badgeLayer.bounds = CGRect(origin:.zero,size:CGSize(width:badgeRect.width+2*pad,height:badgeRect.height+2*pad))
                badgeLayer.position = CGPoint(x:badgeRect.midX,y:badgeRect.midY)
                rootLayer.addSublayer(badgeLayer)
                ownedLayers.append(badgeLayer)
            }

            activePreviewCards.append(.init(id:new.id,size:new.size,artworkRect:new.artworkRect,
                                            fromContour:old.contour,toContour:new.contour,
                                            cornerCenter:new.cornerCenter,icons:cardIcons,
                                            toGlassSlice:new.glassSlice,badgeText:new.badgeText,badgeRect:new.badgeRect))
        }

        start = CACurrentMediaTime()
        for (layer,key,anim) in pendingAnimations {
            anim.beginTime = layer.convertTime(start,from:nil)
            layer.add(anim,forKey:key)
        }
        CATransaction.commit()

        let elapsed = max(0,CACurrentMediaTime()-start)
        let work = DispatchWorkItem { completion() }
        completionWork = work
        DispatchQueue.main.asyncAfter(deadline:.now()+max(0,activeDuration-elapsed),execute:work)
    }

    func start(in canvas: ShelfCanvas, from before: ShelfCategoryDensitySnapshot, to after: ShelfCategoryDensitySnapshot, completion: @escaping () -> Void) {
        teardown(restoring:canvas.scroll)
        activeMode = .fullCard
        scroll = canvas.scroll
        reduced = ShelfInteractionMotion.reduced
        activeDuration = reduced ? Self.reducedDuration : Self.duration
        let dark = canvas.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let scale = canvas.window?.backingScaleFactor ?? 2
        self.scale = scale
        let glass = canvas.rendersLiquidGlass

        let beforeMap = Dictionary(uniqueKeysWithValues:before.cards.map { ($0.id,$0) })
        let afterMap = Dictionary(uniqueKeysWithValues:after.cards.map { ($0.id,$0) })

        var pendingAnimations: [(CALayer, String, CAPropertyAnimation)] = []
        let baseTiming = reduced ? CAMediaTimingFunction(name:.linear) : CAMediaTimingFunction(controlPoints:1.0/3.0,1.0,2.0/3.0,1.0)

        CATransaction.begin(); CATransaction.setDisableActions(true)
        overlay.frame = canvas.rootBackdrop.bounds
        canvas.rootBackdrop.addSubview(overlay,positioned:.above,relativeTo:canvas.browseStage)
        canvas.scroll.wantsLayer = true
        canvas.scroll.layer?.opacity = 0

        func makeCurve(_ key: String, _ values: (Double) -> Any) -> CAKeyframeAnimation {
            let anim = CAKeyframeAnimation(keyPath:key)
            let steps = reduced ? 24 : 36
            anim.values = (0...steps).map { step in
                let fraction = Double(step)/Double(steps)
                return values(reduced ? fraction : Self.easeOut(fraction))
            }
            anim.calculationMode = .linear
            anim.duration = activeDuration
            anim.fillMode = .both
            anim.isRemovedOnCompletion = false
            ShelfMotionRate.configure(anim)
            return anim
        }

        func queue(_ layer: CALayer, _ key: String, _ values: (Double) -> Any) {
            pendingAnimations.append((layer,key,makeCurve(key,values)))
        }

        func queueLinear(_ layer: CALayer, _ key: String, from: Any, to: Any) {
            let anim = CABasicAnimation(keyPath:key)
            anim.fromValue = from
            anim.toValue = to
            anim.duration = activeDuration
            anim.timingFunction = baseTiming
            anim.fillMode = .both
            anim.isRemovedOnCompletion = false
            ShelfMotionRate.configure(anim)
            pendingAnimations.append((layer,key,anim))
        }

        func configuredImageLayer(image: CGImage?, size: NSSize) -> CALayer {
            let layer = CALayer()
            layer.contents = image
            layer.contentsScale = scale
            layer.contentsGravity = .resizeAspect
            layer.contentsFormat = .RGBA8Uint
            if #available(macOS 26.0, *) { layer.preferredDynamicRange = .standard }
            layer.bounds = CGRect(origin:.zero,size:size)
            return layer
        }

        func positionedImageLayer(image: CGImage?, rect: NSRect, padding: CGFloat = 0) -> CALayer {
            let size = CGSize(width:rect.width+2*padding,height:rect.height+2*padding)
            let layer = configuredImageLayer(image:image,size:size)
            layer.position = CGPoint(x:rect.midX,y:rect.midY)
            return layer
        }

        func configuredBadgeLayer(image: CGImage?, rect: NSRect) -> CALayer {
            positionedImageLayer(image:image,rect:rect,padding:NotificationBadgeStyle.snapshotShadowPad)
        }

        func installCardBackings(in host: CALayer, from oldRect: NSRect, to newRect: NSRect, contour: ConcentricCapsule,
                                 endContour: ConcentricCapsule, shadowSize: ShelfFolderSize, animatedMorph: Bool) {
            if glass && !opaque {
                let minSize = CGSize(width:min(oldRect.width,newRect.width),height:min(oldRect.height,newRect.height))
                if let slice = ShelfFolderGlassSliceCache.slice(contour:contour,minSize:minSize,largeShadow:true,dark:dark,opaque:opaque,scale:scale,appearance:canvas.effectiveAppearance) {
                    if let shadow = slice.shadow {
                        let shadowLayer = CALayer()
                        shadowLayer.contents = shadow
                        shadowLayer.contentsScale = scale
                        shadowLayer.contentsCenter = slice.shadowCenter
                        shadowLayer.contentsGravity = .resize
                        shadowLayer.contentsFormat = .RGBA8Uint
                        if #available(macOS 26.0, *) { shadowLayer.preferredDynamicRange = .standard }
                        let sp = slice.shadowPad
                        if animatedMorph {
                            queueLinear(shadowLayer,"bounds",
                                        from:NSValue(rect:NSRect(x:0,y:0,width:oldRect.width+2*sp,height:oldRect.height+2*sp)),
                                        to:NSValue(rect:NSRect(x:0,y:0,width:newRect.width+2*sp,height:newRect.height+2*sp)))
                            queueLinear(shadowLayer,"position",
                                        from:NSValue(point:NSPoint(x:oldRect.midX,y:oldRect.midY)),
                                        to:NSValue(point:NSPoint(x:newRect.midX,y:newRect.midY)))
                        } else {
                            shadowLayer.bounds = NSRect(x:0,y:0,width:oldRect.width+2*sp,height:oldRect.height+2*sp)
                            shadowLayer.position = NSPoint(x:oldRect.midX,y:oldRect.midY)
                        }
                        host.addSublayer(shadowLayer); ownedLayers.append(shadowLayer)
                    }
                    let plateLayer = CALayer()
                    plateLayer.contents = slice.plate
                    plateLayer.contentsScale = scale
                    plateLayer.contentsCenter = slice.plateCenter
                    plateLayer.contentsGravity = .resize
                    plateLayer.contentsFormat = .RGBA8Uint
                    if #available(macOS 26.0, *) { plateLayer.preferredDynamicRange = .standard }
                    let pp = slice.platePad
                    if animatedMorph {
                        queueLinear(plateLayer,"bounds",
                                    from:NSValue(rect:NSRect(x:0,y:0,width:oldRect.width+2*pp,height:oldRect.height+2*pp)),
                                    to:NSValue(rect:NSRect(x:0,y:0,width:newRect.width+2*pp,height:newRect.height+2*pp)))
                        queueLinear(plateLayer,"position",
                                    from:NSValue(point:NSPoint(x:oldRect.midX,y:oldRect.midY)),
                                    to:NSValue(point:NSPoint(x:newRect.midX,y:newRect.midY)))
                    } else {
                        plateLayer.bounds = NSRect(x:0,y:0,width:oldRect.width+2*pp,height:oldRect.height+2*pp)
                        plateLayer.position = NSPoint(x:oldRect.midX,y:oldRect.midY)
                    }
                    host.addSublayer(plateLayer); ownedLayers.append(plateLayer)
                }
                return
            }
            if !glass, ShelfIconGeometry.shadowImage != nil {
                let shadowLayer = CALayer()
                ShelfIconGeometry.configureShadow(shadowLayer,body:oldRect,cornerReference:contour.shadowReference(in:oldRect.size))
                shadowLayer.opacity = ShelfIconGeometry.shadowOpacity(liquidGlass:false,large:shadowSize != .small)
                if animatedMorph {
                    queue(shadowLayer,"bounds") {
                        let r = Self.lerp(oldRect,newRect,$0)
                        let pad = Self.lerp(contour,endContour,$0).shadowReference(in:r.size)*ShelfIconGeometry.outsetFraction
                        return NSValue(rect:NSRect(x:0,y:0,width:r.width+2*pad,height:r.height+2*pad))
                    }
                    queue(shadowLayer,"position") {
                        let r = Self.lerp(oldRect,newRect,$0)
                        return NSValue(point:NSPoint(x:r.midX,y:r.midY))
                    }
                    queue(shadowLayer,"contentsScale") {
                        let r = Self.lerp(oldRect,newRect,$0)
                        return CGFloat(ShelfIconGeometry.rendition)*ShelfIconGeometry.bodyFraction/max(1,Self.lerp(contour,endContour,$0).shadowReference(in:r.size))
                    }
                }
                host.addSublayer(shadowLayer); ownedLayers.append(shadowLayer)
            }
            let plate = CAShapeLayer()
            let style = ShelfFolderPlateStyle(dark:dark,opaque:opaque)
            canvas.effectiveAppearance.performAsCurrentDrawingAppearance {
                plate.fillColor = style.fill.cgColor
            }
            if glass {
                plate.strokeColor = (dark ? NSColor.white : .black).withAlphaComponent(0.18).cgColor
                plate.lineWidth = 0.5
            } else {
                plate.strokeColor = style.stroke.cgColor
                plate.lineWidth = ShelfFolderPlateStyle.lineWidth
            }
            if animatedMorph {
                queue(plate,"path") { Self.lerp(contour,endContour,$0).path(in:Self.lerp(oldRect,newRect,$0)) }
            } else {
                plate.path = contour.path(in:oldRect)
            }
            host.addSublayer(plate); ownedLayers.append(plate)
        }

        let rootLayer = overlay.layer!

        // 1. Staying cards (present on the displayed page before and after)
        for new in after.cards {
            guard let old = beforeMap[new.id] else { continue }
            if reduced {
                let oldGroup = CALayer(); oldGroup.frame = overlay.bounds
                let newGroup = CALayer(); newGroup.frame = overlay.bounds
                installCardBackings(in:oldGroup,from:old.artworkRect,to:old.artworkRect,contour:old.contour,endContour:old.contour,shadowSize:old.size,animatedMorph:false)
                let oldPreview = configuredImageLayer(image:old.previewImage,size:old.artworkRect.size)
                oldPreview.position = NSPoint(x:old.artworkRect.midX,y:old.artworkRect.midY)
                let oldCaption = positionedImageLayer(image:old.captionImage,rect:old.captionRect)
                oldGroup.addSublayer(oldPreview); oldGroup.addSublayer(oldCaption)
                let oldBadgeLayer = old.badgeImage.flatMap { img in old.badgeRect.map { configuredBadgeLayer(image:img,rect:$0) } }
                if let oldBadgeLayer { oldGroup.addSublayer(oldBadgeLayer) }

                installCardBackings(in:newGroup,from:new.artworkRect,to:new.artworkRect,contour:new.contour,endContour:new.contour,shadowSize:new.size,animatedMorph:false)
                let newPreview = configuredImageLayer(image:new.previewImage,size:new.artworkRect.size)
                newPreview.position = NSPoint(x:new.artworkRect.midX,y:new.artworkRect.midY)
                let newCaption = positionedImageLayer(image:new.captionImage,rect:new.captionRect)
                newGroup.addSublayer(newPreview); newGroup.addSublayer(newCaption)
                let newBadgeLayer = new.badgeImage.flatMap { img in new.badgeRect.map { configuredBadgeLayer(image:img,rect:$0) } }
                if let newBadgeLayer { newGroup.addSublayer(newBadgeLayer) }

                queueLinear(oldGroup,"opacity",from:Double(old.initialOpacity),to:Double(0))
                queueLinear(newGroup,"opacity",from:Double(0),to:Double(1))
                rootLayer.addSublayer(oldGroup); rootLayer.addSublayer(newGroup)
                ownedLayers.append(contentsOf:[oldGroup,newGroup])
                activeCards.append(.init(id:new.id,size:new.size,fromContour:old.contour,toContour:new.contour,
                    fromPreviewImage:old.previewImage,toPreviewImage:new.previewImage,
                    fromCaptionImage:old.captionImage,toCaptionImage:new.captionImage,
                    fromTileFrame:old.tileFrame,toTileFrame:new.tileFrame,fromArtworkRect:old.artworkRect,toArtworkRect:new.artworkRect,
                    fromCaptionRect:old.captionRect,toCaptionRect:new.captionRect,
                    fromBadgeText:old.badgeText,toBadgeText:new.badgeText,
                    fromBadgeRect:old.badgeRect,toBadgeRect:new.badgeRect,
                    fromBadgeImage:old.badgeImage,toBadgeImage:new.badgeImage,
                    initialOpacity:1,initialScale:1,
                    artworkMask:nil,oldPreviewLayer:nil,newPreviewLayer:newPreview,oldCaptionLayer:nil,newCaptionLayer:newCaption,
                    oldBadgeLayer:oldBadgeLayer,newBadgeLayer:newBadgeLayer,
                    groupLayer:newGroup,exiting:false,directional:false))
                continue
            }

            let needsEnvelopeRecovery = old.initialOpacity < 0.999 || abs(old.initialScale-1) > 0.001
            let hostLayer: CALayer
            let cardGroup: CALayer?
            if needsEnvelopeRecovery {
                let group = CALayer()
                let bounds = overlay.bounds
                group.bounds = bounds
                group.anchorPoint = CGPoint(x:new.tileFrame.midX/max(1,bounds.width),y:new.tileFrame.midY/max(1,bounds.height))
                group.position = CGPoint(x:new.tileFrame.midX,y:new.tileFrame.midY)
                queueLinear(group,"opacity",from:Double(old.initialOpacity),to:Double(1))
                queueLinear(group,"transform",
                            from:NSValue(caTransform3D:CATransform3DMakeScale(old.initialScale,old.initialScale,1)),
                            to:NSValue(caTransform3D:CATransform3DIdentity))
                rootLayer.addSublayer(group); ownedLayers.append(group)
                hostLayer = group; cardGroup = group
            } else {
                hostLayer = rootLayer; cardGroup = nil
            }

            // Glass slices have fixed corners. Blend only the backing when the
            // preview size changes, keeping both plates on the same moving frame.
            if glass && !opaque && old.contour != new.contour {
                for card in [old,new] {
                    let backing = CALayer()
                    backing.frame = overlay.bounds
                    hostLayer.addSublayer(backing); ownedLayers.append(backing)
                    installCardBackings(in:backing,from:old.artworkRect,to:new.artworkRect,contour:card.contour,endContour:card.contour,shadowSize:card.size,animatedMorph:true)
                    let isOld = card.contour == old.contour
                    queueLinear(backing,"opacity",from:Double(isOld ? 1 : 0),to:Double(isOld ? 0 : 1))
                }
            } else {
                installCardBackings(in:hostLayer,from:old.artworkRect,to:new.artworkRect,contour:old.contour,endContour:new.contour,shadowSize:new.size,animatedMorph:true)
            }

            let artworkContainer = CALayer()
            artworkContainer.frame = overlay.bounds
            let samePreviewWithoutCrossfade = !old.previewCrossfading && old.size == new.size &&
                abs(old.artworkRect.width-new.artworkRect.width) < 0.5 &&
                abs(old.artworkRect.height-new.artworkRect.height) < 0.5
            let mask: CAShapeLayer?
            if samePreviewWithoutCrossfade && old.contour == new.contour {
                mask = nil
            } else {
                let shapeMask = CAShapeLayer()
                queue(shapeMask,"path") {
                    let rect = Self.lerp(old.artworkRect,new.artworkRect,$0)
                    return Self.lerp(old.contour,new.contour,$0).path(in:CGRect(origin:.zero,size:rect.size))
                }
                queueLinear(shapeMask,"bounds",
                            from:NSValue(rect:NSRect(origin:.zero,size:old.artworkRect.size)),
                            to:NSValue(rect:NSRect(origin:.zero,size:new.artworkRect.size)))
                queueLinear(shapeMask,"position",
                            from:NSValue(point:NSPoint(x:old.artworkRect.midX,y:old.artworkRect.midY)),
                            to:NSValue(point:NSPoint(x:new.artworkRect.midX,y:new.artworkRect.midY)))
                artworkContainer.mask = shapeMask
                mask = shapeMask
            }
            let oldPreviewLayer: CALayer?
            let newPreviewLayer: CALayer
            if samePreviewWithoutCrossfade {
                let previewLayer = configuredImageLayer(image:new.previewImage ?? old.previewImage,size:new.artworkRect.size)
                queueLinear(previewLayer,"position",
                            from:NSValue(point:NSPoint(x:old.artworkRect.minX+new.artworkRect.width/2,y:old.artworkRect.minY+new.artworkRect.height/2)),
                            to:NSValue(point:NSPoint(x:new.artworkRect.minX+new.artworkRect.width/2,y:new.artworkRect.minY+new.artworkRect.height/2)))
                artworkContainer.addSublayer(previewLayer)
                oldPreviewLayer = nil; newPreviewLayer = previewLayer
            } else {
                let oldLayer = configuredImageLayer(image:old.previewImage,size:old.artworkRect.size)
                queueLinear(oldLayer,"position",
                            from:NSValue(point:NSPoint(x:old.artworkRect.minX+old.artworkRect.width/2,y:old.artworkRect.minY+old.artworkRect.height/2)),
                            to:NSValue(point:NSPoint(x:new.artworkRect.minX+old.artworkRect.width/2,y:new.artworkRect.minY+old.artworkRect.height/2)))
                queue(oldLayer,"opacity") { 1-ShelfFolderMorph.fade($0,from:0.0,to:0.65) }
                artworkContainer.addSublayer(oldLayer)

                let newLayer = configuredImageLayer(image:new.previewImage,size:new.artworkRect.size)
                queueLinear(newLayer,"position",
                            from:NSValue(point:NSPoint(x:old.artworkRect.minX+new.artworkRect.width/2,y:old.artworkRect.minY+new.artworkRect.height/2)),
                            to:NSValue(point:NSPoint(x:new.artworkRect.minX+new.artworkRect.width/2,y:new.artworkRect.minY+new.artworkRect.height/2)))
                queue(newLayer,"opacity") { ShelfFolderMorph.fade($0,from:0.20,to:1.0) }
                artworkContainer.addSublayer(newLayer)
                oldPreviewLayer = oldLayer; newPreviewLayer = newLayer
            }
            hostLayer.addSublayer(artworkContainer)
            if cardGroup == nil { ownedLayers.append(artworkContainer) }

            let sameCaptionWithoutCrossfade = !old.captionCrossfading && old.size == new.size &&
                abs(old.captionRect.width-new.captionRect.width) < 0.5 &&
                abs(old.captionRect.height-new.captionRect.height) < 0.5
            let oldCaptionLayer: CALayer?
            let activeCaption: CALayer
            if sameCaptionWithoutCrossfade {
                let captionLayer = positionedImageLayer(image:new.captionImage ?? old.captionImage,rect:new.captionRect)
                queueLinear(captionLayer,"position",
                            from:NSValue(point:NSPoint(x:old.captionRect.midX,y:old.captionRect.midY)),
                            to:NSValue(point:NSPoint(x:new.captionRect.midX,y:new.captionRect.midY)))
                hostLayer.addSublayer(captionLayer)
                if cardGroup == nil { ownedLayers.append(captionLayer) }
                oldCaptionLayer = nil; activeCaption = captionLayer
            } else {
                let oldCaption = positionedImageLayer(image:old.captionImage,rect:old.captionRect)
                queueLinear(oldCaption,"position",
                            from:NSValue(point:NSPoint(x:old.captionRect.midX,y:old.captionRect.midY)),
                            to:NSValue(point:NSPoint(x:new.captionRect.midX,y:new.captionRect.midY)))
                queue(oldCaption,"opacity") { 1-ShelfFolderMorph.fade($0,from:0.0,to:0.55) }
                hostLayer.addSublayer(oldCaption)

                let newCaption = positionedImageLayer(image:new.captionImage,rect:new.captionRect)
                queueLinear(newCaption,"position",
                            from:NSValue(point:NSPoint(x:old.captionRect.midX,y:old.captionRect.midY)),
                            to:NSValue(point:NSPoint(x:new.captionRect.midX,y:new.captionRect.midY)))
                queue(newCaption,"opacity") { ShelfFolderMorph.fade($0,from:0.20,to:1.0) }
                hostLayer.addSublayer(newCaption)
                if cardGroup == nil { ownedLayers.append(contentsOf:[oldCaption,newCaption]) }
                oldCaptionLayer = oldCaption; activeCaption = newCaption
            }

            let oldBadgeLayer: CALayer?
            let newBadgeLayer: CALayer?
            let sameBadgeWithoutCrossfade = !old.badgeCrossfading &&
                old.badgeText == new.badgeText &&
                old.badgeImage != nil && new.badgeImage != nil &&
                old.badgeRect != nil && new.badgeRect != nil
            if sameBadgeWithoutCrossfade, let oldRect = old.badgeRect, let newRect = new.badgeRect {
                let badgeLayer = configuredBadgeLayer(image:new.badgeImage ?? old.badgeImage,rect:newRect)
                queueLinear(badgeLayer,"position",
                            from:NSValue(point:NSPoint(x:oldRect.midX,y:oldRect.midY)),
                            to:NSValue(point:NSPoint(x:newRect.midX,y:newRect.midY)))
                hostLayer.addSublayer(badgeLayer)
                if cardGroup == nil { ownedLayers.append(badgeLayer) }
                oldBadgeLayer = nil; newBadgeLayer = badgeLayer
            } else if old.badgeImage != nil || new.badgeImage != nil {
                func badgeCenter(at progress: Double, fallbackFrom: NSRect?, fallbackTo: NSRect?) -> NSPoint {
                    if let fromR = old.badgeRect, let toR = new.badgeRect {
                        let r = Self.lerp(fromR,toR,progress)
                        return NSPoint(x:r.midX,y:r.midY)
                    }
                    let art = Self.lerp(old.artworkRect,new.artworkRect,progress)
                    if let ref = fallbackTo {
                        let dx = ref.midX - new.artworkRect.maxX
                        let dy = ref.midY - new.artworkRect.minY
                        return NSPoint(x:art.maxX+dx,y:art.minY+dy)
                    }
                    if let ref = fallbackFrom {
                        let dx = ref.midX - old.artworkRect.maxX
                        let dy = ref.midY - old.artworkRect.minY
                        return NSPoint(x:art.maxX+dx,y:art.minY+dy)
                    }
                    return NSPoint(x:art.maxX,y:art.minY)
                }
                if let oldImg = old.badgeImage, let oldRect = old.badgeRect {
                    let layer = configuredBadgeLayer(image:oldImg,rect:oldRect)
                    queue(layer,"position") { NSValue(point:badgeCenter(at:$0,fallbackFrom:oldRect,fallbackTo:new.badgeRect)) }
                    queue(layer,"opacity") { 1-ShelfFolderMorph.fade($0,from:0.0,to:0.55) }
                    hostLayer.addSublayer(layer)
                    if cardGroup == nil { ownedLayers.append(layer) }
                    oldBadgeLayer = layer
                } else {
                    oldBadgeLayer = nil
                }
                if let newImg = new.badgeImage, let newRect = new.badgeRect {
                    let layer = configuredBadgeLayer(image:newImg,rect:newRect)
                    queue(layer,"position") { NSValue(point:badgeCenter(at:$0,fallbackFrom:old.badgeRect,fallbackTo:newRect)) }
                    queue(layer,"opacity") { ShelfFolderMorph.fade($0,from:0.20,to:1.0) }
                    hostLayer.addSublayer(layer)
                    if cardGroup == nil { ownedLayers.append(layer) }
                    newBadgeLayer = layer
                } else {
                    newBadgeLayer = nil
                }
            } else {
                oldBadgeLayer = nil; newBadgeLayer = nil
            }

            activeCards.append(.init(id:new.id,size:new.size,fromContour:old.contour,toContour:new.contour,
                fromPreviewImage:old.previewImage,toPreviewImage:new.previewImage,
                fromCaptionImage:old.captionImage,toCaptionImage:new.captionImage,
                fromTileFrame:old.tileFrame,toTileFrame:new.tileFrame,fromArtworkRect:old.artworkRect,toArtworkRect:new.artworkRect,
                fromCaptionRect:old.captionRect,toCaptionRect:new.captionRect,
                fromBadgeText:old.badgeText,toBadgeText:new.badgeText,
                fromBadgeRect:old.badgeRect,toBadgeRect:new.badgeRect,
                fromBadgeImage:old.badgeImage,toBadgeImage:new.badgeImage,
                initialOpacity:old.initialOpacity,initialScale:old.initialScale,
                artworkMask:mask,oldPreviewLayer:oldPreviewLayer,newPreviewLayer:newPreviewLayer,
                oldCaptionLayer:oldCaptionLayer,newCaptionLayer:activeCaption,
                oldBadgeLayer:oldBadgeLayer,newBadgeLayer:newBadgeLayer,
                groupLayer:cardGroup,exiting:false,directional:false))
        }

        func makeDirectionalCard(_ card: ShelfCategoryDensitySnapshot.Card, entering: Bool, direction: CGFloat) {
            let group = CALayer()
            let bounds = overlay.bounds
            group.bounds = bounds
            group.anchorPoint = CGPoint(x:card.tileFrame.midX/max(1,bounds.width),y:card.tileFrame.midY/max(1,bounds.height))
            group.position = CGPoint(x:card.tileFrame.midX,y:card.tileFrame.midY)
            installCardBackings(in:group,from:card.artworkRect,to:card.artworkRect,contour:card.contour,endContour:card.contour,shadowSize:card.size,animatedMorph:false)
            let previewLayer = configuredImageLayer(image:card.previewImage,size:card.artworkRect.size)
            previewLayer.position = NSPoint(x:card.artworkRect.midX,y:card.artworkRect.midY)
            let mask = CAShapeLayer()
            mask.bounds = CGRect(origin:.zero,size:card.artworkRect.size)
            mask.path = card.contour.path(in:mask.bounds)
            mask.position = NSPoint(x:card.artworkRect.midX,y:card.artworkRect.midY)
            let artworkContainer = CALayer(); artworkContainer.frame = bounds; artworkContainer.mask = mask
            artworkContainer.addSublayer(previewLayer)
            let captionLayer = positionedImageLayer(image:card.captionImage,rect:card.captionRect)
            group.addSublayer(artworkContainer); group.addSublayer(captionLayer)
            let badgeLayer: CALayer?
            if let badgeImage = card.badgeImage, let badgeRect = card.badgeRect {
                let layer = configuredBadgeLayer(image:badgeImage,rect:badgeRect)
                group.addSublayer(layer)
                badgeLayer = layer
            } else {
                badgeLayer = nil
            }

            let startOpacity = entering ? Double(0) : Double(card.initialOpacity)
            let startScale = entering ? CGFloat(0.94) : card.initialScale
            if reduced {
                queue(group,"opacity") { entering ? $0 : startOpacity*(1-$0) }
            } else {
                let offset = direction*24
                queue(group,"transform") { p in
                    let dx = entering ? offset*CGFloat(1-p) : offset*CGFloat(p)
                    let s = entering ? (startScale+(1-startScale)*CGFloat(p)) : (startScale+(0.94-startScale)*CGFloat(p))
                    return NSValue(caTransform3D:CATransform3DScale(CATransform3DMakeTranslation(dx,0,0),s,s,1))
                }
                queue(group,"opacity") { p in
                    entering ? ShelfFolderMorph.fade(p,from:0.25,to:1.0)
                             : startOpacity*(1-ShelfFolderMorph.fade(p,from:0.0,to:0.65))
                }
            }
            rootLayer.addSublayer(group); ownedLayers.append(group)
            activeCards.append(.init(id:card.id,size:card.size,fromContour:card.contour,toContour:card.contour,
                fromPreviewImage:card.previewImage,toPreviewImage:card.previewImage,
                fromCaptionImage:card.captionImage,toCaptionImage:card.captionImage,
                fromTileFrame:card.tileFrame,toTileFrame:card.tileFrame,fromArtworkRect:card.artworkRect,toArtworkRect:card.artworkRect,
                fromCaptionRect:card.captionRect,toCaptionRect:card.captionRect,
                fromBadgeText:card.badgeText,toBadgeText:card.badgeText,
                fromBadgeRect:card.badgeRect,toBadgeRect:card.badgeRect,
                fromBadgeImage:card.badgeImage,toBadgeImage:card.badgeImage,
                initialOpacity:Float(startOpacity),initialScale:startScale,
                artworkMask:mask,oldPreviewLayer:nil,newPreviewLayer:previewLayer,
                oldCaptionLayer:nil,newCaptionLayer:captionLayer,
                oldBadgeLayer:nil,newBadgeLayer:badgeLayer,
                groupLayer:group,exiting:!entering,directional:true))
        }

        // 2. Exiting cards (moved off displayed page)
        for old in before.cards where afterMap[old.id] == nil {
            let destPage = after.pageByID[old.id] ?? (after.page+1)
            makeDirectionalCard(old,entering:false,direction:destPage >= after.page ? 1 : -1)
        }

        // 3. Entering cards (pulled onto displayed page)
        for new in after.cards where beforeMap[new.id] == nil {
            let srcPage = before.pageByID[new.id] ?? (before.page+1)
            makeDirectionalCard(new,entering:true,direction:srcPage >= before.page ? 1 : -1)
        }

        start = CACurrentMediaTime()
        for (layer,key,anim) in pendingAnimations {
            anim.beginTime = layer.convertTime(start,from:nil)
            layer.add(anim,forKey:"shelf-density-"+key)
        }
        CATransaction.commit()

        let elapsed = max(0,CACurrentMediaTime()-start)
        let work = DispatchWorkItem {
            completion()
        }
        completionWork = work
        DispatchQueue.main.asyncAfter(deadline:.now()+max(0,activeDuration-elapsed),execute:work)
    }

    func teardown(restoring scroll: ShelfScrollView?) {
        completionWork?.cancel(); completionWork = nil
        let targetScroll = scroll ?? self.scroll
        self.scroll = nil
        activeMode = nil
        for tile in hiddenPreviewTiles {
            tile.visual.motion.update { $0.hidePreviews = false }
        }
        hiddenPreviewTiles.removeAll()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for shape in animatedShapeLayers {
            shape.removeAnimation(forKey:Self.contourKey)
        }
        animatedShapeLayers.removeAll()
        for layer in animatedGlassPlateLayers {
            layer.removeAnimation(forKey:Self.plateOpacityKey)
            layer.opacity = 1
        }
        animatedGlassPlateLayers.removeAll()
        for layer in temporaryGlassPlateLayers {
            layer.removeAllAnimations()
            layer.removeFromSuperlayer()
        }
        temporaryGlassPlateLayers.removeAll()
        for layer in ownedLayers {
            layer.removeAllAnimations()
            layer.removeFromSuperlayer()
        }
        ownedLayers.removeAll()
        activeCards.removeAll()
        activePreviewCards.removeAll()
        previewIconLayersByID.removeAll()
        livePreviewImages.removeAll()
        overlay.removeFromSuperview()
        targetScroll?.layer?.opacity = 1
        CATransaction.commit()
    }
}
