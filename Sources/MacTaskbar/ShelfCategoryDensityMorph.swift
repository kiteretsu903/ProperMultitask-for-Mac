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
        let plateFillColor: CGColor
        let plateStrokeColor: CGColor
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

/// Pure Core Animation per-card density transition (`4/9 ↔ Adaptive 18`):
/// 9-slice Glass / continuous-path Normal plates morph smoothly across footprints,
/// top-left-anchored 1:1 previews crossfade without horizontal stretching, and
/// cross-page cards slide directionally in or out.
@MainActor final class ShelfCategoryDensityMorph {
    static let duration: Double = 0.32
    static let reducedDuration: Double = 0.10

    private struct ActiveCard {
        let id: String
        let size: ShelfFolderSize
        let fromContour: ConcentricCapsule
        let toContour: ConcentricCapsule
        let fromPreviewImage: CGImage?
        let toPreviewImage: CGImage?
        let fromCaptionImage: CGImage?
        let toCaptionImage: CGImage?
        let plateFillColor: CGColor
        let plateStrokeColor: CGColor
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
    private var activeCards: [ActiveCard] = []
    private var ownedLayers: [CALayer] = []

    init() {
        overlay.wantsLayer = true
        overlay.clipsToBounds = false
        overlay.setAccessibilityElement(false)
        overlay.setAccessibilityHidden(true)
    }

    private func progress(at time: CFTimeInterval = CACurrentMediaTime()) -> Double {
        let fraction = min(1,max(0,(time-start)/activeDuration))
        return reduced ? fraction : ShelfFolderMotion.progress(fraction)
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
                               plateFillColor:card.plateFillColor,plateStrokeColor:card.plateStrokeColor,
                               previewCrossfading:previewCrossfading,captionCrossfading:captionCrossfading,
                               badgeText:resolvedBadgeText,badgeRect:resolvedBadgeRect,
                               badgeImage:resolvedBadgeImage,badgeCrossfading:badgeCrossfading,
                               initialOpacity:groupOpacity,initialScale:groupScale))
        }
        return ShelfCategoryDensitySnapshot(page:page,cards:cards,pageByID:pageByID,fromInterruptedMorph:true)
    }

    func start(in canvas: ShelfCanvas, from before: ShelfCategoryDensitySnapshot, to after: ShelfCategoryDensitySnapshot, completion: @escaping () -> Void) {
        teardown(restoring:canvas.scroll)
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

        var pendingAnimations: [(CALayer, String, CAKeyframeAnimation)] = []

        CATransaction.begin(); CATransaction.setDisableActions(true)
        overlay.frame = canvas.rootBackdrop.bounds
        canvas.rootBackdrop.addSubview(overlay,positioned:.above,relativeTo:canvas.scroll)
        canvas.scroll.wantsLayer = true
        canvas.scroll.layer?.opacity = 0

        func makeCurve(_ key: String, _ values: (Double) -> Any) -> CAKeyframeAnimation {
            let anim = CAKeyframeAnimation(keyPath:key)
            let steps = reduced ? 24 : 120
            anim.values = (0...steps).map { step in
                let fraction = Double(step)/Double(steps)
                return values(reduced ? fraction : ShelfFolderMotion.progress(fraction))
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

        func configuredPreviewLayer(image: CGImage?, size: NSSize) -> CALayer {
            let layer = CALayer()
            layer.contents = image
            layer.contentsScale = scale
            layer.contentsGravity = .resizeAspect
            layer.contentsFormat = .RGBA8Uint
            if #available(macOS 26.0, *) { layer.preferredDynamicRange = .standard }
            layer.bounds = CGRect(origin:.zero,size:size)
            return layer
        }

        func configuredCaptionLayer(image: CGImage?, rect: NSRect) -> CALayer {
            let layer = CALayer()
            layer.contents = image
            layer.contentsScale = scale
            layer.contentsGravity = .resizeAspect
            layer.contentsFormat = .RGBA8Uint
            if #available(macOS 26.0, *) { layer.preferredDynamicRange = .standard }
            layer.bounds = CGRect(origin:.zero,size:rect.size)
            layer.position = CGPoint(x:rect.midX,y:rect.midY)
            return layer
        }

        func configuredBadgeLayer(image: CGImage?, rect: NSRect) -> CALayer {
            let pad = NotificationBadgeStyle.snapshotShadowPad
            let layer = CALayer()
            layer.contents = image
            layer.contentsScale = scale
            layer.contentsGravity = .resizeAspect
            layer.contentsFormat = .RGBA8Uint
            if #available(macOS 26.0, *) { layer.preferredDynamicRange = .standard }
            layer.bounds = CGRect(origin:.zero,size:CGSize(width:rect.width+2*pad,height:rect.height+2*pad))
            layer.position = CGPoint(x:rect.midX,y:rect.midY)
            return layer
        }

        func installCardBackings(in host: CALayer, from oldRect: NSRect, to newRect: NSRect, contour: ConcentricCapsule,
                                 endContour: ConcentricCapsule,
                                 fill: CGColor, stroke: CGColor, shadowSize: ShelfFolderSize, animatedMorph: Bool) {
            if glass && !opaque {
                let minSize = CGSize(width:min(oldRect.width,newRect.width),height:min(oldRect.height,newRect.height))
                if let slice = ShelfFolderGlassSliceCache.slice(contour:contour,minSize:minSize,dark:dark,opaque:opaque,scale:scale,appearance:canvas.effectiveAppearance) {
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
                            queue(shadowLayer,"bounds") {
                                let r = Self.lerp(oldRect,newRect,$0)
                                return NSValue(rect:NSRect(x:0,y:0,width:r.width+2*sp,height:r.height+2*sp))
                            }
                            queue(shadowLayer,"position") {
                                let r = Self.lerp(oldRect,newRect,$0)
                                return NSValue(point:NSPoint(x:r.midX,y:r.midY))
                            }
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
                        queue(plateLayer,"bounds") {
                            let r = Self.lerp(oldRect,newRect,$0)
                            return NSValue(rect:NSRect(x:0,y:0,width:r.width+2*pp,height:r.height+2*pp))
                        }
                        queue(plateLayer,"position") {
                            let r = Self.lerp(oldRect,newRect,$0)
                            return NSValue(point:NSPoint(x:r.midX,y:r.midY))
                        }
                    } else {
                        plateLayer.bounds = NSRect(x:0,y:0,width:oldRect.width+2*pp,height:oldRect.height+2*pp)
                        plateLayer.position = NSPoint(x:oldRect.midX,y:oldRect.midY)
                    }
                    host.addSublayer(plateLayer); ownedLayers.append(plateLayer)
                }
                return
            }
            if !glass {
                let shadowLayer = CALayer()
                ShelfIconGeometry.configureShadow(shadowLayer,body:oldRect,cornerReference:contour.span)
                shadowLayer.opacity = ShelfIconGeometry.shadowOpacity(liquidGlass:false,large:shadowSize != .small)
                if animatedMorph {
                    queue(shadowLayer,"bounds") {
                        let r = Self.lerp(oldRect,newRect,$0)
                        let pad = Self.lerp(contour,endContour,$0).span*ShelfIconGeometry.outsetFraction
                        return NSValue(rect:NSRect(x:0,y:0,width:r.width+2*pad,height:r.height+2*pad))
                    }
                    queue(shadowLayer,"position") {
                        let r = Self.lerp(oldRect,newRect,$0)
                        return NSValue(point:NSPoint(x:r.midX,y:r.midY))
                    }
                }
                host.addSublayer(shadowLayer); ownedLayers.append(shadowLayer)
            }
            let plate = CAShapeLayer()
            plate.fillColor = fill
            plate.strokeColor = glass ? (dark ? NSColor.white : .black).withAlphaComponent(0.18).cgColor : stroke
            plate.lineWidth = ShelfFolderPlateStyle.lineWidth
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
                installCardBackings(in:oldGroup,from:old.artworkRect,to:old.artworkRect,contour:old.contour,endContour:old.contour,
                                    fill:old.plateFillColor,stroke:old.plateStrokeColor,shadowSize:old.size,animatedMorph:false)
                let oldPreview = configuredPreviewLayer(image:old.previewImage,size:old.artworkRect.size)
                oldPreview.position = NSPoint(x:old.artworkRect.midX,y:old.artworkRect.midY)
                let oldCaption = configuredCaptionLayer(image:old.captionImage,rect:old.captionRect)
                oldGroup.addSublayer(oldPreview); oldGroup.addSublayer(oldCaption)
                let oldBadgeLayer = old.badgeImage.flatMap { img in old.badgeRect.map { configuredBadgeLayer(image:img,rect:$0) } }
                if let oldBadgeLayer { oldGroup.addSublayer(oldBadgeLayer) }

                installCardBackings(in:newGroup,from:new.artworkRect,to:new.artworkRect,contour:new.contour,endContour:new.contour,
                                    fill:new.plateFillColor,stroke:new.plateStrokeColor,shadowSize:new.size,animatedMorph:false)
                let newPreview = configuredPreviewLayer(image:new.previewImage,size:new.artworkRect.size)
                newPreview.position = NSPoint(x:new.artworkRect.midX,y:new.artworkRect.midY)
                let newCaption = configuredCaptionLayer(image:new.captionImage,rect:new.captionRect)
                newGroup.addSublayer(newPreview); newGroup.addSublayer(newCaption)
                let newBadgeLayer = new.badgeImage.flatMap { img in new.badgeRect.map { configuredBadgeLayer(image:img,rect:$0) } }
                if let newBadgeLayer { newGroup.addSublayer(newBadgeLayer) }

                queue(oldGroup,"opacity") { Double(old.initialOpacity)*(1-$0) }
                queue(newGroup,"opacity") { $0 }
                rootLayer.addSublayer(oldGroup); rootLayer.addSublayer(newGroup)
                ownedLayers.append(contentsOf:[oldGroup,newGroup])
                activeCards.append(.init(id:new.id,size:new.size,fromContour:old.contour,toContour:new.contour,
                    fromPreviewImage:old.previewImage,toPreviewImage:new.previewImage,
                    fromCaptionImage:old.captionImage,toCaptionImage:new.captionImage,
                    plateFillColor:new.plateFillColor,plateStrokeColor:new.plateStrokeColor,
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
                queue(group,"opacity") { Double(old.initialOpacity)+(1-Double(old.initialOpacity))*$0 }
                queue(group,"transform") { p in
                    let s = old.initialScale+(1-old.initialScale)*CGFloat(p)
                    return NSValue(caTransform3D:CATransform3DMakeScale(s,s,1))
                }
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
                    installCardBackings(in:backing,from:old.artworkRect,to:new.artworkRect,contour:card.contour,endContour:card.contour,
                                        fill:card.plateFillColor,stroke:card.plateStrokeColor,shadowSize:card.size,animatedMorph:true)
                    queue(backing,"opacity") { card.contour == old.contour ? 1-$0 : $0 }
                }
            } else {
                installCardBackings(in:hostLayer,from:old.artworkRect,to:new.artworkRect,contour:old.contour,endContour:new.contour,
                                    fill:new.plateFillColor,stroke:new.plateStrokeColor,shadowSize:new.size,animatedMorph:true)
            }

            let artworkContainer = CALayer()
            artworkContainer.frame = overlay.bounds
            let mask = CAShapeLayer()
            queue(mask,"path") {
                let rect = Self.lerp(old.artworkRect,new.artworkRect,$0)
                return Self.lerp(old.contour,new.contour,$0).path(in:CGRect(origin:.zero,size:rect.size))
            }
            queue(mask,"bounds") { NSValue(rect:NSRect(origin:.zero,size:Self.lerp(old.artworkRect,new.artworkRect,$0).size)) }
            queue(mask,"position") {
                let r = Self.lerp(old.artworkRect,new.artworkRect,$0)
                return NSValue(point:NSPoint(x:r.midX,y:r.midY))
            }
            artworkContainer.mask = mask

            let samePreviewWithoutCrossfade = !old.previewCrossfading && old.size == new.size &&
                abs(old.artworkRect.width-new.artworkRect.width) < 0.5 &&
                abs(old.artworkRect.height-new.artworkRect.height) < 0.5
            let oldPreviewLayer: CALayer?
            let newPreviewLayer: CALayer
            if samePreviewWithoutCrossfade {
                let previewLayer = configuredPreviewLayer(image:new.previewImage ?? old.previewImage,size:new.artworkRect.size)
                queue(previewLayer,"position") {
                    let r = Self.lerp(old.artworkRect,new.artworkRect,$0)
                    return NSValue(point:NSPoint(x:r.minX+new.artworkRect.width/2,y:r.minY+new.artworkRect.height/2))
                }
                artworkContainer.addSublayer(previewLayer)
                oldPreviewLayer = nil; newPreviewLayer = previewLayer
            } else {
                let oldLayer = configuredPreviewLayer(image:old.previewImage,size:old.artworkRect.size)
                queue(oldLayer,"position") {
                    let r = Self.lerp(old.artworkRect,new.artworkRect,$0)
                    return NSValue(point:NSPoint(x:r.minX+old.artworkRect.width/2,y:r.minY+old.artworkRect.height/2))
                }
                queue(oldLayer,"opacity") { 1-ShelfFolderMorph.fade($0,from:0.0,to:0.65) }
                artworkContainer.addSublayer(oldLayer)

                let newLayer = configuredPreviewLayer(image:new.previewImage,size:new.artworkRect.size)
                queue(newLayer,"position") {
                    let r = Self.lerp(old.artworkRect,new.artworkRect,$0)
                    return NSValue(point:NSPoint(x:r.minX+new.artworkRect.width/2,y:r.minY+new.artworkRect.height/2))
                }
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
                let captionLayer = configuredCaptionLayer(image:new.captionImage ?? old.captionImage,rect:new.captionRect)
                queue(captionLayer,"position") {
                    let r = Self.lerp(old.captionRect,new.captionRect,$0)
                    return NSValue(point:NSPoint(x:r.midX,y:r.midY))
                }
                hostLayer.addSublayer(captionLayer)
                if cardGroup == nil { ownedLayers.append(captionLayer) }
                oldCaptionLayer = nil; activeCaption = captionLayer
            } else {
                let oldCaption = configuredCaptionLayer(image:old.captionImage,rect:old.captionRect)
                queue(oldCaption,"position") {
                    let r = Self.lerp(old.captionRect,new.captionRect,$0)
                    return NSValue(point:NSPoint(x:r.midX,y:r.midY))
                }
                queue(oldCaption,"opacity") { 1-ShelfFolderMorph.fade($0,from:0.0,to:0.55) }
                hostLayer.addSublayer(oldCaption)

                let newCaption = configuredCaptionLayer(image:new.captionImage,rect:new.captionRect)
                queue(newCaption,"position") {
                    let r = Self.lerp(old.captionRect,new.captionRect,$0)
                    return NSValue(point:NSPoint(x:r.midX,y:r.midY))
                }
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
                queue(badgeLayer,"position") {
                    let r = Self.lerp(oldRect,newRect,$0)
                    return NSValue(point:NSPoint(x:r.midX,y:r.midY))
                }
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
                plateFillColor:new.plateFillColor,plateStrokeColor:new.plateStrokeColor,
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
            installCardBackings(in:group,from:card.artworkRect,to:card.artworkRect,contour:card.contour,endContour:card.contour,
                                fill:card.plateFillColor,stroke:card.plateStrokeColor,shadowSize:card.size,animatedMorph:false)
            let previewLayer = configuredPreviewLayer(image:card.previewImage,size:card.artworkRect.size)
            previewLayer.position = NSPoint(x:card.artworkRect.midX,y:card.artworkRect.midY)
            let mask = CAShapeLayer()
            mask.bounds = CGRect(origin:.zero,size:card.artworkRect.size)
            mask.path = card.contour.path(in:mask.bounds)
            mask.position = NSPoint(x:card.artworkRect.midX,y:card.artworkRect.midY)
            let artworkContainer = CALayer(); artworkContainer.frame = bounds; artworkContainer.mask = mask
            artworkContainer.addSublayer(previewLayer)
            let captionLayer = configuredCaptionLayer(image:card.captionImage,rect:card.captionRect)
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
                plateFillColor:card.plateFillColor,plateStrokeColor:card.plateStrokeColor,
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
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for layer in ownedLayers {
            layer.removeAllAnimations()
            layer.removeFromSuperlayer()
        }
        ownedLayers.removeAll()
        activeCards.removeAll()
        overlay.removeFromSuperview()
        targetScroll?.layer?.opacity = 1
        CATransaction.commit()
    }
}
