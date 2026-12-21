import AppKit
import SwiftUI
import TaskbarCore

private struct ShelfScalarMotion {
    let source: Double
    let target: Double
    let start: Double
    let duration: Double
    let curve: UnitCurve
    var end: Double { start+duration }
    func value(at time:Double) -> Double {
        let progress = curve.value(at:min(1,max(0,(time-start)/duration)))
        return source+(target-source)*progress
    }
}

@MainActor final class ShelfTileMotionState: ObservableObject {
    struct Value: Equatable {
        var offset = CGSize.zero
        var opacity = 1.0
        var folderScale = 1.0
        var flyingPreviews: Set<String>?
        var hidePreviews = false
        var editing = false
        var revision = 0
    }
    @Published private(set) var value = Value()
    var activityChanged: (() -> Void)?
    private var identity = ""
    private var profile: ShelfEditingMotion.Profile?
    private var reduced = ShelfInteractionMotion.reduced
    private var entryStart: Double?
    private var entryPose = ShelfEditingMotion.Pose.zero
    private var exitStart: Double?
    private var exitPose = ShelfEditingMotion.Pose.zero
    private var xMotion: ShelfScalarMotion?
    private var yMotion: ShelfScalarMotion?
    private var opacityMotion: ShelfScalarMotion?
    private var scaleMotion: ShelfScalarMotion?
    private var completion: DispatchWorkItem?
    var animating: Bool { (!reduced && value.editing) || exitStart != nil || xMotion != nil || opacityMotion != nil || scaleMotion != nil }
    func configureIdentity(_ id:String) {
        guard identity != id else { return }
        completion?.cancel(); completion = nil; profile = nil; identity = id
        entryStart = nil; exitStart = nil; xMotion = nil; yMotion = nil; opacityMotion = nil; scaleMotion = nil
        update { $0.editing = false }
    }
    func update(_ change:(inout Value) -> Void) {
        var next = value; change(&next)
        guard next != value else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { value = next }
    }
    func setOffset(_ target:CGSize, animated:Bool, at time:Double = CACurrentMediaTime()) {
        if target == value.offset {
            if !animated, xMotion != nil { xMotion = nil; yMotion = nil; update { $0.revision += 1 }; scheduleCompletion(at:time) }
            return
        }
        let current = offset(at:time)
        let curve = UnitCurve.bezier(startControlPoint:.init(x:0.2,y:0.8),endControlPoint:.init(x:0.2,y:1))
        xMotion = animated ? ShelfScalarMotion(source:current.width,target:target.width,start:time,duration:ShelfInteractionMotion.reflowDuration,curve:curve) : nil
        yMotion = animated ? ShelfScalarMotion(source:current.height,target:target.height,start:time,duration:ShelfInteractionMotion.reflowDuration,curve:curve) : nil
        update { $0.offset = target }
        scheduleCompletion(at:time)
    }
    func setOpacity(_ target:Double, animated:Bool, at time:Double = CACurrentMediaTime()) {
        if target == value.opacity {
            if !animated, opacityMotion != nil { opacityMotion = nil; update { $0.revision += 1 }; scheduleCompletion(at:time) }
            return
        }
        let current = opacity(at:time)
        opacityMotion = animated ? ShelfScalarMotion(source:current,target:target,start:time,duration:0.10,curve:.easeOut) : nil
        update { $0.opacity = target }
        scheduleCompletion(at:time)
    }
    func folderScale(at time:Double) -> CGFloat { scaleMotion?.value(at:time) ?? value.folderScale }
    func setFolderScale(_ target:Double, animated:Bool, at time:Double = CACurrentMediaTime()) {
        if target == value.folderScale {
            if !animated, scaleMotion != nil { scaleMotion = nil; update { $0.revision += 1 }; scheduleCompletion(at:time) }
            return
        }
        let current = folderScale(at:time)
        let curve = UnitCurve.bezier(startControlPoint:.init(x:0.2,y:0.8),endControlPoint:.init(x:0.2,y:1))
        scaleMotion = animated ? ShelfScalarMotion(source:current,target:target,start:time,duration:0.22,curve:curve) : nil
        update { $0.folderScale = target }; scheduleCompletion(at:time)
    }
    func offset(at time:Double) -> CGSize {
        CGSize(width:xMotion?.value(at:time) ?? value.offset.width,height:yMotion?.value(at:time) ?? value.offset.height)
    }
    func opacity(at time:Double) -> Double { opacityMotion?.value(at:time) ?? value.opacity }
    // Glass effects ignore wrapper opacity. Remove them at the start of a lift,
    // even while the foreground is still evaluating its outgoing opacity curve.
    func concealed(at time:Double) -> Bool { value.opacity <= 0.001 || opacity(at:time) <= 0.001 }
    func setEditing(_ enabled:Bool, animated:Bool, at time:Double = CACurrentMediaTime()) {
        let nextReduced = ShelfInteractionMotion.reduced
        guard value.editing != enabled || reduced != nextReduced || (!enabled && !animated && exitStart != nil) else { return }
        let current = pose(at:time)
        reduced = nextReduced
        if enabled && !reduced {
            if profile == nil { profile = ShelfEditingMotion.profile(id:identity) }
            entryPose = animated ? current : profile!.first
            entryStart = time-(animated ? 0 : 0.14); exitStart = nil
        } else if animated && !reduced && entryStart != nil { exitPose = current; exitStart = time }
        else { entryStart = nil; exitStart = nil }
        update { $0.editing = enabled; $0.revision += 1 }
        scheduleCompletion(at:time)
    }
    private func scheduleCompletion(at time:Double) {
        completion?.cancel(); completion = nil
        let endings = [exitStart.map { $0+0.18 },xMotion?.end,opacityMotion?.end,scaleMotion?.end].compactMap { $0 }
        if let last = endings.max() {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let now = CACurrentMediaTime()
                if let exit = self.exitStart, now >= exit+0.18 { self.entryStart = nil; self.exitStart = nil }
                if let motion = self.xMotion, now >= motion.end { self.xMotion = nil; self.yMotion = nil }
                if let motion = self.opacityMotion, now >= motion.end { self.opacityMotion = nil }
                if let motion = self.scaleMotion, now >= motion.end { self.scaleMotion = nil }
                self.completion = nil; self.update { $0.revision += 1 }; self.activityChanged?()
            }
            completion = work; DispatchQueue.main.asyncAfter(deadline:.now()+max(0,last-time),execute:work)
        }
        activityChanged?()
    }
    func pose(at time:Double) -> ShelfEditingMotion.Pose {
        guard !reduced else { return .zero }
        if let exitStart {
            let t = min(1,max(0,(time-exitStart)/0.18))
            return exitPose.interpolated(to:.zero,progress:UnitCurve.easeOut.value(at:t))
        }
        guard let start = entryStart, let profile else { return .zero }
        let elapsed = max(0,time-start)
        if elapsed < 0.14 { return entryPose.interpolated(to:profile.first,progress:UnitCurve.easeOut.value(at:elapsed/0.14)) }
        let phase = (elapsed-0.14).truncatingRemainder(dividingBy:profile.duration)/profile.step
        let index = min(profile.samples.count-2,Int(phase))
        return profile.samples[index].interpolated(to:profile.samples[index+1],progress:phase-Double(index))
    }
}

struct ShelfBadgePaths {
    let circle: CGPath
    let cross: CGPath
}

@MainActor private final class ShelfPageState: ObservableObject {
    struct Entry: Identifiable {
        let index: Int
        let tile: ShelfTile
        let frame: CGRect
        var id: String { tile.content!.id }
    }
    @Published private(set) var entries: [Entry] = []
    @Published var motionActive = false
    @Published var folderLabels: ShelfFolderLabels?
    var animateItems: Bool { presentationActive && (motionActive || folderLabels != nil) }

    func position(_ entry:Entry, factor:CGSize) -> CGPoint {
        let center = CGPoint(x:entry.frame.midX,y:entry.frame.midY)
        guard let labels = folderLabels else { return center }
        return labels.position(center,for:entry.id,factor:factor)
    }

    @Published var plateMotionActive = false
    @Published var presentationActive = true
    @Published var largeContainer = false
    @Published var calibratedGlassBadges = false
    @Published var motionPlateRevision: UInt64 = 0
    var size = CGSize.zero
    @discardableResult func present(_ values:[Entry],size:CGSize) -> Bool {
        guard self.size != size || entries.count != values.count || !zip(entries,values).allSatisfy({ $0.tile === $1.tile && $0.frame == $1.frame }) else { return false }
        self.size = size
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { entries = values }
        return true
    }
}

@MainActor private struct ShelfEditingArtwork<Content:View>: View {
    let pose: ShelfEditingMotion.Pose
    let anchor: UnitPoint
    let content: Content
    var body: some View {
        content.rotationEffect(.radians(pose.rotation),anchor:anchor).offset(x:pose.x,y:pose.y)
    }
}

@MainActor private struct ShelfTileShadowContent: View {
    let face: ShelfTileFace
    var body: some View {
        if face.glass, face.plateVisible, let image = ShelfIconGeometry.shadowImage {
            let reference = face.geometry.folderContour.span
            let scale = 128*ShelfIconGeometry.bodyFraction/reference
            let cap = 63.5/scale
            let frame = face.geometry.visibleArtworkFrame.insetBy(dx:-reference*ShelfIconGeometry.outsetFraction,dy:-reference*ShelfIconGeometry.outsetFraction)
            Image(decorative:image,scale:scale)
                .resizable(capInsets:EdgeInsets(top:cap,leading:cap,bottom:cap,trailing:cap),resizingMode:.stretch)
                .frame(width:frame.width,height:frame.height)
                .position(x:frame.midX,y:frame.midY)
                .opacity(Double(ShelfIconGeometry.glassShadowOpacity(large:face.item.size != .small)))
        }
    }
}

/// Shared geometry preparation for resting and locally animated tile views.
@MainActor enum ShelfOpticalGeometry {
    static func plate(state:ShelfTileFaceState, motion:ShelfTileMotionState,
                      origin:CGPoint, viewport:CGRect?, time:Double) -> CGPath? {
        guard motion.value.flyingPreviews == nil, !motion.concealed(at:time), let face = state.face, face.glass, face.plateVisible, let source = state.opticalOutline else { return nil }
        let art = face.geometry.visibleArtworkFrame, pose = motion.pose(at:time), offset = motion.offset(at:time)
        var transform = CGAffineTransform(translationX:art.midX+pose.x+offset.width,y:art.midY+pose.y+offset.height)
            .rotated(by:pose.rotation).translatedBy(x:-art.midX,y:-art.midY)
            .translatedBy(x:face.size.width/2,y:face.size.height/2).scaledBy(x:motion.folderScale(at:time),y:motion.folderScale(at:time))
            .translatedBy(x:-face.size.width/2,y:-face.size.height/2)
        let path = source.copy(using:&transform)!
        if let viewport, !path.boundingBoxOfPath.offsetBy(dx:origin.x,dy:origin.y).intersects(viewport) { return nil }
        return path
    }
    static func badge(value:ShelfRemovalBadgeState.Value, motion:ShelfTileMotionState,
                      origin:CGPoint, viewport:CGRect?, time:Double) -> ShelfBadgePaths? {
        guard value.visible, !motion.concealed(at:time) else { return nil }
        let offset = motion.offset(at:time)
        let rect = value.frame.insetBy(dx:2,dy:2).offsetBy(dx:offset.width,dy:offset.height)
        if let viewport, !rect.offsetBy(dx:origin.x,dy:origin.y).intersects(viewport) { return nil }
        let circle = CGPath(ellipseIn:rect,transform:nil)
        let cross = CGMutablePath(), half: CGFloat = 3.3
        for direction in [CGFloat(-1),1] {
            let line = CGMutablePath()
            line.move(to:CGPoint(x:rect.midX-half,y:rect.midY-half*direction))
            line.addLine(to:CGPoint(x:rect.midX+half,y:rect.midY+half*direction))
            cross.addPath(line.copy(strokingWithWidth:1.25,lineCap:.round,lineJoin:.round,miterLimit:1))
        }
        return ShelfBadgePaths(circle:circle,cross:cross)
    }
}

/// Renders an editing removal badge above app artwork using either calibrated SDR
/// glass under Genie or native interactive `.glassEffect` in other modes.
@MainActor private struct ShelfSceneRemovalBadge: View {
    @ObservedObject var state: ShelfRemovalBadgeState
    @ObservedObject var motion: ShelfTileMotionState
    let time: Double
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let value = state.value
        if let paths = ShelfOpticalGeometry.badge(value:value,motion:motion,origin:.zero,viewport:nil,time:time) {
            let box = paths.circle.boundingBoxOfPath
            let dark = scheme == .dark
            let shade = dark ? (value.pressed ? 0.26 : value.hovered ? 0.22 : 0.17)
                : (value.pressed ? 0.78 : value.hovered ? 0.84 : 0.90)
            var local = CGAffineTransform(translationX:-box.minX,y:-box.minY)
            let localCircle = ShelfScenePath(outline:Path(paths.circle.copy(using:&local)!))
            let localCross = ShelfScenePath(outline:Path(paths.cross.copy(using:&local)!))
            Group {
                if value.glass, value.calibratedGlass {
                    ZStack {
                        ShelfGlassMotionSurface.button(
                            shape:localCircle,
                            shapeBounds:CGRect(origin:.zero,size:box.size),
                            containerSize:box.size,
                            dark:dark,
                            opaque:opaque
                        )
                        if !opaque, value.pressed || value.hovered {
                            localCircle.fill((dark ? Color.white : Color.black)
                                .opacity(value.pressed ? (dark ? 0.22 : 0.14) : (dark ? 0.12 : 0.07)))
                        }
                        localCross.fill(Color.primary.opacity(0.85))
                    }.frame(width:box.width,height:box.height)
                } else if value.glass, #available(macOS 26.0,*) {
                    localCross.fill(Color.primary.opacity(0.85))
                        .frame(width:box.width,height:box.height)
                        .glassEffect(.regular,in:localCircle)
                } else {
                    ZStack {
                        localCircle.fill(Color(white:shade).opacity(0.96))
                            .overlay(localCircle.stroke(Color.primary.opacity(0.10),lineWidth:0.5))
                        localCross.fill(Color.primary.opacity(0.85))
                    }.frame(width:box.width,height:box.height)
                }
            }.position(x:box.midX,y:box.midY).opacity(motion.opacity(at:time)).accessibilityHidden(true)
        }
    }
}

@MainActor struct ShelfNotificationBadgeView: View {
    let text: String
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let dark = colorScheme == .dark
        let fontSize = NotificationBadgeStyle.shelfBadgeFontSize
        let size = NotificationBadgeStyle.shelfBadgeSize(for: text)
        ZStack {
            Capsule()
                .fill(NotificationBadgeStyle.fill(dark: dark))
                .shadow(color: NotificationBadgeStyle.cornerShadowColor, radius: NotificationBadgeStyle.cornerShadowRadius, y: NotificationBadgeStyle.cornerShadowY)
            BadgeText(text:text,fontSize:fontSize)
                .foregroundStyle(.white)
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
    }
}

@MainActor private struct ShelfSceneTile: View {
    @ObservedObject var state: ShelfTileFaceState
    @ObservedObject var motion: ShelfTileMotionState
    let time: Double
    var body: some View {
        if let face = state.face {
            let art = face.geometry.visibleArtworkFrame
            ZStack(alignment:.topLeading) {
                ShelfEditingArtwork(pose:motion.pose(at:time),
                    anchor:UnitPoint(x:art.midX/face.size.width,y:art.midY/face.size.height),
                    content:ZStack(alignment:.topLeading) {
                        if !motion.concealed(at:time), motion.value.flyingPreviews == nil {
                            ShelfTileShadowContent(face:face)
                        }
                        // Normal plates share the foreground's browse defocus and
                        // leave this slot only while the folder is expanded.
                        if face.item.folder && !face.glass && !motion.concealed(at:time) {
                            ShelfFolderPlateSlot(plate:state.folderPlate(liquidGlass:false),largeShadow:false,
                                                 art:art,contour:face.geometry.folderContour)
                                .frame(width:face.size.width,height:face.size.height)
                                .scaleEffect(motion.folderScale(at:time))
                                .allowsHitTesting(false)
                        }
                        ShelfTileArtworkContent(face:face,includePlate:!face.item.folder,folderScale:motion.folderScale(at:time),flyingPreviews:motion.value.flyingPreviews,hidePreviews:motion.value.hidePreviews)
                        if let badge = face.item.notificationBadge, !badge.isEmpty,
                           !motion.value.editing, !motion.concealed(at:time), !motion.value.hidePreviews,
                           (motion.value.flyingPreviews == nil || !face.item.folder), face.item.presentation == .grid {
                            let badgeFrame = NotificationBadgeStyle.shelfGridBadgeFrame(for: badge, tileSize: face.size, artworkFrame: art)
                            ShelfNotificationBadgeView(text:badge)
                                .position(x: badgeFrame.midX, y: badgeFrame.midY)
                        }
                    }.frame(width:face.size.width,height:face.size.height,alignment:.topLeading))
                ShelfTileLabelContent(face:face)
                if let badge = face.item.notificationBadge, !badge.isEmpty,
                   !motion.value.editing, !motion.concealed(at:time),
                   face.item.presentation == .list {
                    HStack {
                        Spacer(minLength:0)
                        ShelfNotificationBadgeView(text:badge)
                    }
                    .padding(.trailing,14)
                    .frame(width:face.size.width,height:face.size.height)
                }
            }
            .frame(width:face.size.width,height:face.size.height,alignment:.topLeading)
            .offset(motion.offset(at:time)).opacity(motion.opacity(at:time))
        }
    }
}

private struct ShelfScenePath: Shape {
    let outline: Path
    func path(in rect:CGRect) -> Path { outline }
}
struct ShelfFolderMaterial {
    static let expandedRadius: CGFloat = 28
    let contour: ConcentricCapsule
    let style: ShelfFolderPlateStyle
    let opaqueFill: CGColor?

    func path(in rect:CGRect,progress:CGFloat) -> CGPath {
        contour.expanded(toRadius:Self.expandedRadius,progress:progress).path(in:rect)
    }

    func apply(to layer:CAShapeLayer,expanded:Bool) {
        let progress:CGFloat = expanded ? 1 : 0
        layer.path = path(in:layer.bounds,progress:progress)
        layer.fillColor = opaqueFill ?? style.fill(at:progress).cgColor
        layer.strokeColor = style.stroke(at:progress).cgColor
        layer.lineWidth = ShelfFolderPlateStyle.width(at:progress)
    }
}

/// The tile owns the plate. Its SwiftUI slot stays in the retained grid while
/// the same layer travels above the retreating page and back.
@MainActor final class ShelfFolderPlate {
    let layer: CALayer
    init(liquidGlass:Bool) {
        layer = liquidGlass ? CALayer() : CAShapeLayer()
    }

    private(set) var material: ShelfFolderMaterial?
    private weak var slot: CALayer?
    private var thumbnail = CGRect.zero
    private var expanded = false
    private var fadingThumbnail: CALayer?
    private(set) var slice: ShelfFolderGlassSlice?
    var pad: CGFloat { slice?.platePad ?? 0 }

    func configure(contour:ConcentricCapsule, size:CGSize, largeShadow:Bool, dark:Bool, opaque:Bool, scale:CGFloat, appearance:NSAppearance) {
        if layer is CAShapeLayer {
            let style = ShelfFolderPlateStyle(dark:dark,opaque:opaque)
            var opaqueFill: CGColor?
            if opaque {
                appearance.performAsCurrentDrawingAppearance { opaqueFill = style.fill.cgColor }
            }
            material = ShelfFolderMaterial(contour:contour,style:style,opaqueFill:opaqueFill)
            layer.contentsScale = scale
            return
        }
        guard let slice = ShelfFolderGlassSliceCache.slice(contour:contour,minSize:size,largeShadow:largeShadow,dark:dark,opaque:opaque,
                                                          scale:scale,appearance:appearance) else { return }
        self.slice = slice
        layer.contents = slice.plate
        layer.contentsScale = scale
        layer.contentsCenter = slice.plateCenter
        layer.contentsFormat = .RGBA8Uint
        if #available(macOS 26.0,*) { layer.preferredDynamicRange = .standard }
    }

    func mount(in slot:CALayer, frame:CGRect) {
        self.slot = slot
        thumbnail = frame
        if !expanded { restore() }
        else if let fadingThumbnail { placeThumbnail(fadingThumbnail) }
    }

    func expand(in host:CALayer, frame:CGRect) {
        expanded = true
        if layer.superlayer !== host { host.addSublayer(layer) }
        layer.frame = frame.insetBy(dx:-pad,dy:-pad)
        if let shape = layer as? CAShapeLayer { material?.apply(to:shape,expanded:true) }
    }

    // Only Reduce Motion needs a second, stationary plate during the crossfade.
    func keepThumbnailDuringFade() {
        let copy = layer is CAShapeLayer ? CAShapeLayer() : CALayer()
        copy.contents = layer.contents
        copy.contentsCenter = layer.contentsCenter
        copy.contentsScale = layer.contentsScale
        fadingThumbnail = copy
        placeThumbnail(copy)
    }

    func endFade() {
        fadingThumbnail?.removeFromSuperlayer()
        fadingThumbnail = nil
    }

    func restore() {
        endFade()
        expanded = false
        placeThumbnail(layer)
    }

    private func placeThumbnail(_ layer:CALayer) {
        guard let slot else { layer.removeFromSuperlayer(); return }
        if layer.superlayer !== slot { slot.addSublayer(layer) }
        layer.frame = thumbnail.insetBy(dx:-pad,dy:-pad)
        if let shape = layer as? CAShapeLayer { material?.apply(to:shape,expanded:false) }
    }
}

private struct ShelfFolderPlateSlot: NSViewRepresentable {
    let plate: ShelfFolderPlate
    let largeShadow: Bool
    let art: CGRect
    let contour: ConcentricCapsule
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme
    func makeNSView(context:Context) -> ShelfDragOverlay {
        let view = ShelfDragOverlay()
        view.wantsLayer = true
        view.clipsToBounds = false
        return view
    }
    func updateNSView(_ view:ShelfDragOverlay,context:Context) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        plate.configure(contour:contour,size:art.size,largeShadow:largeShadow,dark:scheme == .dark,opaque:opaque,scale:scale,appearance:view.effectiveAppearance)
        plate.mount(in:view.layer!,frame:art)
        CATransaction.commit()
    }
}

@MainActor private struct ShelfSceneMotionTile: View {
    let largeShadow: Bool
    @ObservedObject var state: ShelfTileFaceState
    @ObservedObject var motion: ShelfTileMotionState
    let time: Double
    var body: some View {
        if !motion.concealed(at:time), let face = state.face, face.glass, face.plateVisible {
            let geometry = face.geometry, art = geometry.visibleArtworkFrame
            ShelfEditingArtwork(pose:motion.pose(at:time),
                anchor:UnitPoint(x:art.midX/face.size.width,y:art.midY/face.size.height),
                content:ShelfFolderPlateSlot(plate:state.folderPlate(liquidGlass:true),largeShadow:largeShadow,art:art,contour:geometry.folderContour)
                    .frame(width:face.size.width,height:face.size.height,alignment:.topLeading)
                    .scaleEffect(motion.folderScale(at:time)))
                .frame(width:face.size.width,height:face.size.height,alignment:.topLeading)
                .offset(motion.offset(at:time)).opacity(motion.opacity(at:time))
        }
    }
}

@MainActor private struct ShelfAccessibleTile: View {
    let tile: ShelfTile
    @ObservedObject var semantics: ShelfTileAccessibility
    @ObservedObject var removal: ShelfRemovalBadgeState
    let time: Double
    var body: some View {
        ZStack(alignment:.topLeading) {
            Button { _ = tile.activateItem() } label: {
                ShelfSceneTile(state:tile.visual.state,motion:tile.visual.motion,time:time).accessibilityHidden(true)
            }.buttonStyle(.plain).disabled(!semantics.value.enabled)
                .accessibilityLabel(semantics.value.name).accessibilityIdentifier(semantics.value.identifier)
                .accessibilityHint(semantics.value.help).accessibilityAddTraits(semantics.value.selected ? .isSelected : [])
                .accessibilityAction(.showMenu) { _ = tile.showContextMenu() }
            if removal.value.visible {
                Button { tile.removeApplication() } label: { Color.clear.contentShape(Circle()) }
                    .buttonStyle(.plain).frame(width:removal.value.frame.width,height:removal.value.frame.height)
                    .position(x:removal.value.frame.midX,y:removal.value.frame.midY)
                    .accessibilityLabel("Move to Trash").help(semantics.value.name)
                    .accessibilityIdentifier("shelf-remove-"+(tile.content?.id ?? ""))
            }
        }.accessibilityElement(children:.contain).accessibilityHidden(!semantics.value.visible)
    }
}

@MainActor private struct ShelfRenderedForegroundItems: View {
    @ObservedObject var state: ShelfPageState
    var body: some View {
        TimelineView(.animation(paused:!state.animateItems)) { context in
            let time = CACurrentMediaTime()+context.date.timeIntervalSinceNow
            let factor = state.folderLabels?.factor(at:time) ?? .zero
            ZStack(alignment:.topLeading) {
                ForEach(state.entries) { entry in
                    ShelfAccessibleTile(tile:entry.tile,semantics:entry.tile.semantics,removal:entry.tile.removeButton.presentation,time:entry.tile.visual.motion.animating ? time : 0)
                        .frame(width:entry.frame.width,height:entry.frame.height)
                        .position(state.position(entry,factor:factor))
                }
            }.frame(width:state.size.width,height:state.size.height,alignment:.topLeading)
        }.accessibilityHidden(!state.presentationActive)
    }
}

/// Renders page exterior shadows from the tight-bounded union of full-opacity visible
/// glass plates (matching GlassEffectContainer so neighbor shadows never bleed onto
/// adjacent cards and sparse pages allocate only their occupied bounds), plus per-plate
/// opacity-scaled shadows for any plate mid-fade.
@MainActor private struct ShelfPageMotionShadow: View {
    private struct ShadowShape: Identifiable {
        let id: String
        let outline: Path
        let bounds: CGRect
        let alpha: Double
    }
    @ObservedObject var state: ShelfPageState
    let time: Double
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme
    private func localized(_ path: CGPath, id: String, alpha: Double) -> ShadowShape? {
        let raw = path.boundingBoxOfPath
        guard !raw.isNull, !raw.isEmpty else { return nil }
        let box = raw.integral
        var local = CGAffineTransform(translationX:-box.minX,y:-box.minY)
        guard let shifted = path.copy(using:&local) else { return nil }
        return ShadowShape(id:id,outline:Path(shifted),bounds:box,alpha:alpha)
    }
    private var shapes: (union: ShadowShape?, fading: [ShadowShape]) {
        let union = CGMutablePath()
        var fading: [ShadowShape] = []
        for entry in state.entries {
            let motion = entry.tile.visual.motion
            let tileTime = motion.animating ? time : 0
            let alpha = motion.opacity(at:tileTime)
            guard alpha > 0 else { continue }
            guard let local = ShelfOpticalGeometry.plate(state:entry.tile.visual.state,motion:motion,origin:.zero,viewport:nil,time:tileTime) else { continue }
            var shift = CGAffineTransform(translationX:entry.frame.minX,y:entry.frame.minY)
            if alpha >= 0.999 {
                union.addPath(local,transform:shift)
            } else if let shifted = local.copy(using:&shift), let shape = localized(shifted,id:entry.id,alpha:alpha) {
                fading.append(shape)
            }
        }
        return (union.isEmpty ? nil : localized(union,id:"union",alpha:1), fading)
    }
    var body: some View {
        let _ = state.motionPlateRevision
        if !opaque, state.size.width > 0, state.size.height > 0 {
            let built = shapes
            let dark = scheme == .dark
            let large = state.largeContainer
            let opacity = ShelfGlassMotionSurface<ShelfScenePath>.folderShadowOpacity(dark:dark,large:large)
            let radius = ShelfGlassMotionSurface<ShelfScenePath>.folderShadowRadius(large:large)
            let y = ShelfGlassMotionSurface<ShelfScenePath>.folderShadowY(large:large)
            ZStack(alignment:.topLeading) {
                if let union = built.union {
                    ShelfExteriorShadow(shape:ShelfScenePath(outline:union.outline),opacity:opacity,radius:radius,y:y)
                        .frame(width:union.bounds.width,height:union.bounds.height)
                        .position(x:union.bounds.midX,y:union.bounds.midY)
                }
                ForEach(built.fading) { item in
                    ShelfExteriorShadow(shape:ShelfScenePath(outline:item.outline),opacity:opacity,radius:radius,y:y)
                        .frame(width:item.bounds.width,height:item.bounds.height)
                        .position(x:item.bounds.midX,y:item.bounds.midY)
                        .opacity(item.alpha)
                }
            }.frame(width:state.size.width,height:state.size.height,alignment:.topLeading)
        }
    }
}

@MainActor private struct ShelfRenderedMotionPlates: View {
    @ObservedObject var state: ShelfPageState
    var body: some View {
        TimelineView(.animation(paused:!state.presentationActive || !state.plateMotionActive)) { context in
            let time = state.plateMotionActive ? (CACurrentMediaTime()+context.date.timeIntervalSinceNow) : 0
            ZStack(alignment:.topLeading) {
                ShelfPageMotionShadow(state:state,time:time)
                ForEach(state.entries) { entry in
                    ShelfSceneMotionTile(largeShadow:state.largeContainer,state:entry.tile.visual.state,motion:entry.tile.visual.motion,
                                         time:entry.tile.visual.motion.animating ? time : 0)
                        .frame(width:entry.frame.width,height:entry.frame.height)
                        .position(x:entry.frame.midX,y:entry.frame.midY)
                }
            }.frame(width:state.size.width,height:state.size.height,alignment:.topLeading)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

@MainActor private struct ShelfRenderedBadgePage: View {
    @ObservedObject var state: ShelfPageState
    var body: some View {
        TimelineView(.animation(paused:!state.animateItems)) { context in
            let time = CACurrentMediaTime()+context.date.timeIntervalSinceNow
            Group {
                if !state.calibratedGlassBadges, #available(macOS 26.0,*) { GlassEffectContainer(spacing:0) { content(at:time) } }
                else { content(at:time) }
            }
            .frame(width:state.size.width,height:state.size.height,alignment:.topLeading)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
    private func content(at time:Double) -> some View {
        let factor = state.folderLabels?.factor(at:time) ?? .zero
        return ZStack(alignment:.topLeading) {
            ForEach(state.entries) { entry in
                ShelfSceneRemovalBadge(state:entry.tile.removeButton.presentation,motion:entry.tile.visual.motion,time:time)
                    .frame(width:entry.frame.width,height:entry.frame.height)
                    .position(state.position(entry,factor:factor))
            }
        }.frame(width:state.size.width,height:state.size.height,alignment:.topLeading)
    }
}

/// The native document view owns system input and public outer CA carriers.
/// SwiftUI defines the visible page contents; there are no native collection
/// sections, reusable item controllers or card-sized hosting views.
@MainActor final class ShelfContentSurface: NSView {
    weak var canvas: ShelfCanvas?
    let pageLayout: ShelfPageLayout
    private var values: [ShelfTileContent] = []
    private var indexedTiles: [Int:ShelfTile] = [:]
    @MainActor private final class Page {
        let state: ShelfPageState
        let optical: NSView?
        let foreground: NSView
        var badges: NSView?
        var motionValues: [ShelfTileMotionState.Value] = []
        init(state:ShelfPageState,optical:NSView?,plane:NSView) {
            self.state = state
            self.optical = optical
            let host = NSHostingView(rootView:ShelfRenderedForegroundItems(state:state))
            host.sizingOptions = []; host.wantsLayer = true; host.clipsToBounds = false
            plane.addSubview(host)
            foreground = host
        }
    }
    private struct DefocusSnapshot {
        let image: CGImage
        let frame: CGRect
        let viewport: CGRect
        let dataRevision: Int
        let layoutRevision: Int
        let appearanceName: NSAppearance.Name?
        let selection: String?
    }
    private static let blurContext = CIContext(options:[.cacheIntermediates:false])
    static let defocusMaxRadius: CGFloat = 6
    private static let defocusPad: CGFloat = 18
    private var pages: [Int:Page] = [:]
    private let foregroundPlane = ShelfForegroundPlane()
    private let defocusOverlay = ShelfDefocusOverlay()
    private var cachedDefocus: DefocusSnapshot?
    private(set) var defocusActive = false
    private var defocusAmount: CGFloat = 0
    var foregroundLayer: CALayer { foregroundPlane.layer! }
    var defocusLayer: CALayer { defocusOverlay.layer! }
    var sceneSelection: String?
    private var folderPagesPending = false
    private var folderPagesWork: DispatchWorkItem?
    private var preparing = false
    private var frozen = false
    private var presentationActive = true
    var hasActiveMotion: Bool { pages.values.contains { $0.state.motionActive } }
    private var retiredInputs: [ShelfTile] = []
    private var dataRevision = 0
    private var preparedRevision = -1
    private var preparedDataRevision = -1
    private var preparedSelection: String?
    private var accessiblePage: Int?
    private var lastIndices: Set<Int> = []
    private var preparedListBand: CGRect?
    override var isFlipped: Bool { true }
    var preparedTiles: [ShelfTile] { indexedTiles.keys.sorted().compactMap { indexedTiles[$0] } }
    init(layout:ShelfPageLayout) {
        self.pageLayout = layout
        super.init(frame:.zero); wantsLayer = true; clipsToBounds = false
        foregroundPlane.wantsLayer = true; foregroundPlane.clipsToBounds = false
        foregroundPlane.setAccessibilityElement(false)
        addSubview(foregroundPlane)
        setAccessibilityElement(false); setAccessibilityLabel("Applications")
        registerForDraggedTypes([ShelfCanvas.dragType])
        layout.changed = { [weak self] in self?.needsLayout = true }
    }
    required init?(coder:NSCoder) { fatalError() }
    func updateBadgeVisibility(editing: Bool) {
        for page in pages.values {
            if editing {
                if page.badges == nil {
                    let badges = ShelfPassiveTileHost(rootView:ShelfRenderedBadgePage(state:page.state))
                    badges.sizingOptions = []; badges.wantsLayer = true; badges.clipsToBounds = false
                    badges.setAccessibilityHidden(true)
                    badges.frame = page.foreground.frame
                    addSubview(badges,positioned:.above,relativeTo:nil)
                    page.badges = badges
                }
                if page.badges?.isHidden == true { page.badges?.isHidden = false }
                page.badges?.layoutSubtreeIfNeeded()
            } else if let badges = page.badges {
                badges.removeFromSuperview()
                page.badges = nil
            }
        }
    }
    func present(_ values:[ShelfTileContent]) { self.values = values; dataRevision += 1; cachedDefocus = nil; preparedListBand = nil; needsLayout = true; prepare() }
    /// Keep the retained page snapshot current when later layout prepares its tiles.
    func applyArtwork(_ updates: [Int:[CGImage]]) {
        guard !updates.isEmpty else { return }
        cachedDefocus = nil
        for (index,images) in updates where values.indices.contains(index) {
            values[index].artwork = images
            indexedTiles[index]?.applyArtwork(images)
        }
    }
    func updateRetainedItem(_ item: ShelfTileContent, at index: Int) {
        guard values.indices.contains(index) else { return }
        values[index] = item
        dataRevision += 1
        cachedDefocus = nil
    }
    func tile(at index:Int) -> ShelfTile? { indexedTiles[index] }
    override func layout() {
        super.layout(); prepare()
        if let canvas, canvas.content === self { canvas.reapplyOffset() }
    }
    // Build the closest missing edge first. Re-evaluate the live grid on
    // each turn so an interrupted swipe cannot install stale tiles.
    func warmPageBatch(direction:Int,tracking:Bool,count:Int) -> Bool {
        guard !frozen, presentationActive, let canvas, canvas.content === self,
              window?.isVisible == true, !canvas.verticalList else { return false }
        // A second SwiftUI host competes with the visible page during its fade-in.
        if folderPagesPending || canvas.folderGridAppearing { return true }
        let geometry = pageLayout.geometry
        let center = Int(canvas.offset.rounded())
        // Keep the second page ahead warm for the next swipe, but defer
        // speculative work behind the finger until direct input stops.
        for step in tracking ? [direction,2*direction] : [direction,-direction,2*direction,-2*direction] {
            let page = center+step
            guard page >= 0, page < geometry.pageCount else { continue }
            let missing = geometry.indices(on:page).filter { indexedTiles[$0] == nil }
            guard !missing.isEmpty else { continue }
            let placements = geometry.grid.placements
            let ordered = missing.sorted {
                let a = placements[$0], b = placements[$1]
                return step > 0 ? a.column < b.column : a.column+a.footprint.columns > b.column+b.footprint.columns
            }
            let limit = canvas.folderPresented ? min(count,pages[page] == nil ? 1 : 3) : count
            prepare(warming:Array(ordered.prefix(limit)))
            return true
        }
        return false
    }
    func refreshTileState() {
        guard let canvas, preparedRevision == pageLayout.revision else { return }
        let selected = canvas.content === self ? canvas.selected : sceneSelection
        let accessible = canvas.content === self ? canvas.settledPage : nil
        if preparedSelection != selected {
            preparedSelection = selected
            for tile in indexedTiles.values { tile.chosen = tile.content?.id == selected }
        }
        if accessiblePage != accessible {
            accessiblePage = accessible
            for (index,tile) in indexedTiles {
                tile.setPageAccessible(accessible == pageLayout.geometry.page(for:index))
            }
        }
    }
    private func retire(_ tile:ShelfTile,canvas:ShelfCanvas) {
        if tile === canvas.nativeDragTile { retiredInputs.append(tile) }
        else { tile.removeFromSuperview() }
    }
    var folderLabels: ShelfFolderLabels? {
        get { pages[0]?.state.folderLabels }
        set {
            // Match the flying-preview transaction so publishing label offsets
            // does not flush the entire page during the close request.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { pages[0]?.state.folderLabels = newValue }
        }
    }
    // An empty host can join the window before opening. Attaching it on
    // the first row may block on the in-flight Core Animation transaction.
    func prepareFolderHost() {
        pages[0] = Page(state:ShelfPageState(),optical:nil,plane:foregroundPlane)
    }
    func deferFolderPages() {
        folderPagesPending = true
        scheduleFolderBatch()
    }
    private func scheduleFolderBatch() {
        let work = DispatchWorkItem { [weak self] in self?.mountFolderBatch() }
        folderPagesWork = work
        if indexedTiles.isEmpty {
            // Leave the first two refreshes to the flight layers. The grid
            // is still transparent, and can mount before it fades in.
            let interval = window?.screen?.minimumRefreshInterval ?? 1.0/60
            DispatchQueue.main.asyncAfter(deadline:.now()+min(1.0/30,2*interval),execute:work)
        } else { DispatchQueue.main.async(execute:work) }
    }
    private func mountFolderBatch() {
        guard folderPagesPending else { return }
        let visible = pageLayout.indices(in:enclosingScrollView?.documentVisibleRect ?? bounds)
        let missing = visible.filter { indexedTiles[$0] == nil }
        // Mount a row per turn. Each publication also lays out the previously
        // mounted icons, so short batches delay the last row into the fade.
        let batch = Array(missing.prefix(min(8,pageLayout.geometry.columns)))
        prepare(warming:batch,mountingFolder:true)
        if missing.count > batch.count { scheduleFolderBatch() }
        else { folderPagesPending = false; folderPagesWork = nil }
    }
    func cancelDeferredFolderPages() {
        folderPagesWork?.cancel()
        folderPagesWork = nil
    }
    func mountFolderPages() {
        guard folderPagesPending else { return }
        cancelDeferredFolderPages()
        folderPagesPending = false
        prepare(mountingFolder:true)
    }
    func prepare(warming batch:[Int] = [],mountingFolder:Bool = false) {
        guard (!folderPagesPending || mountingFolder), !preparing, !frozen, let canvas else { return }
        preparing = true; defer { preparing = false }
        if canvas.content === self { values = canvas.items }
        let geometry = pageLayout.geometry
        if foregroundPlane.frame != bounds { foregroundPlane.frame = bounds }
        let viewport = enclosingScrollView?.documentVisibleRect ?? bounds
        let targetListBand: CGRect?
        if geometry.verticalList {
            let minY = max(0, floor(viewport.minY - 240))
            let maxY = min(geometry.contentSize.height, ceil(viewport.maxY + 240))
            targetListBand = CGRect(x: 0, y: minY, width: geometry.width, height: max(1, maxY - minY))
        } else {
            targetListBand = nil
        }
        var indices = folderPagesPending ? Set(batch) : Set(pageLayout.indices(in: targetListBand ?? viewport))
        if !geometry.verticalList && geometry.width > 0 {
            let center = Int((viewport.minX/geometry.width).rounded())
            // Keep complete and partially warmed pages across handoffs. The
            // animation range pins its path independently of this window.
            if !mountingFolder, preparedDataRevision != dataRevision, pageLayout.preparedPageRange == nil {
                for page in [center-1,center+1] where page >= 0 && page < geometry.pageCount {
                    indices.formUnion(geometry.indices(on:page))
                }
            }
            indices.formUnion(indexedTiles.keys.filter { $0 < geometry.count && abs(geometry.page(for:$0)-center) <= 2 })
            indices.formUnion(batch)
        }
        if let id = canvas.dragLiftID, let source = values.firstIndex(where:{$0.id == id}), indexedTiles[source] != nil { indices.insert(source) }
        let unchanged = preparedRevision == pageLayout.revision && preparedDataRevision == dataRevision
        var listBandChanged = false
        if geometry.verticalList {
            let covered: Bool
            if let existingBand = preparedListBand, unchanged {
                let topSafe = existingBand.minY == 0 ? 0 : existingBand.minY + 40
                let bottomSafe = existingBand.maxY >= geometry.contentSize.height ? geometry.contentSize.height : existingBand.maxY - 40
                covered = viewport.minY >= topSafe && viewport.maxY <= bottomSafe
            } else {
                covered = false
            }
            if !covered {
                listBandChanged = preparedListBand != targetListBand
                preparedListBand = targetListBand
            } else if let existingBand = preparedListBand {
                indices = Set(pageLayout.indices(in: existingBand))
            }
        } else if preparedListBand != nil {
            preparedListBand = nil
        }
        let ordered: [Int]
        var previous: [String:ShelfTile] = [:]
        var changedPages = Set<Int>()
        if unchanged {
            refreshTileState()
            guard lastIndices != indices || listBandChanged else { return }
            ordered = indices.subtracting(lastIndices).sorted()
            for index in lastIndices.subtracting(indices) {
                if let tile = indexedTiles.removeValue(forKey:index) { retire(tile,canvas:canvas) }
                changedPages.insert(geometry.verticalList ? 0 : geometry.page(for:index))
            }
            for index in ordered { changedPages.insert(geometry.verticalList ? 0 : geometry.page(for:index)) }
            if listBandChanged { changedPages.insert(0) }
        } else {
            // A repack or reorder must preserve item identity and drag state.
            previous = Dictionary(uniqueKeysWithValues:indexedTiles.values.compactMap { tile in tile.content.map { ($0.id,tile) } })
            indexedTiles.removeAll(keepingCapacity:true)
            ordered = indices.sorted()
            preparedRevision = pageLayout.revision; preparedDataRevision = dataRevision
            preparedSelection = canvas.content === self ? canvas.selected : sceneSelection
            accessiblePage = canvas.content === self ? canvas.settledPage : nil
        }
        lastIndices = indices
        for index in ordered where values.indices.contains(index) {
            guard let frame = geometry.frame(at:index) else { continue }
            let tile = previous.removeValue(forKey:values[index].id) ?? ShelfTile(frame:frame)
            if tile.frame != frame { tile.frame = frame }
            if tile.superview !== self { addSubview(tile) }
            indexedTiles[index] = tile
            tile.visual.motion.activityChanged = { [weak self] in self?.refreshMotionActivity() }
            tile.visual.state.faceChanged = { [weak self] in self?.refreshMotionContainerState() }
            if tile.content != values[index] { tile.configure(values[index],canvas:canvas) }
            tile.chosen = values[index].id == preparedSelection
            tile.setPageAccessible(accessiblePage == geometry.page(for:index))
            // Opening uses the final grid geometry and configure has already
            // built the visual. Let AppKit lay out the row in a single pass.
            if !mountingFolder { tile.layoutSubtreeIfNeeded() }
        }
        for tile in previous.values { retire(tile,canvas:canvas) }
        if mountingFolder { canvas.folderMorph?.hideTargets(in:self) }
        renderPages(in:canvas,changed:unchanged ? changedPages : nil)
    }
    private func renderPages(in canvas:ShelfCanvas,changed:Set<Int>?) {
        let geometry = pageLayout.geometry
        let groups = Dictionary(grouping:lastIndices.filter { values.indices.contains($0) }) { geometry.verticalList ? 0 : geometry.page(for:$0) }
        for page in Array(pages.keys) where groups[page] == nil {
            let removed = pages.removeValue(forKey:page)!
            removed.optical?.removeFromSuperview()
            removed.badges?.removeFromSuperview()
            removed.foreground.removeFromSuperview()
        }
        for (index,indices) in groups {
            if let changed, !changed.contains(index) { continue }
            let page: Page
            if let existing = pages[index] { page = existing }
            else {
                let state = ShelfPageState()
                // Only the root can contain folders or accept a folder drop.
                let optical = canvas.content === self && canvas.folderPresented ? nil : ShelfPassiveTileHost(rootView:ShelfRenderedMotionPlates(state:state))
                if let optical {
                    optical.sizingOptions = []; optical.wantsLayer = true; optical.clipsToBounds = false
                    optical.setAccessibilityHidden(true)
                    addSubview(optical,positioned:.below,relativeTo:foregroundPlane)
                }
                page = Page(state:state,optical:optical,plane:foregroundPlane)
                pages[index] = page
            }
            let bandRect = geometry.verticalList ? (preparedListBand ?? CGRect(x:0,y:0,width:geometry.width,height:max(1,geometry.contentSize.height))) : nil
            let size = CGSize(width:geometry.width,height:bandRect?.height ?? geometry.height)
            let frame = CGRect(x:geometry.verticalList ? 0 : CGFloat(index)*geometry.width,y:bandRect?.minY ?? 0,width:size.width,height:size.height)
            if page.optical?.frame != frame { page.optical?.frame = frame }
            if page.badges?.frame != frame { page.badges?.frame = frame }
            if page.foreground.frame != frame { page.foreground.frame = frame }
            let entries = indices.sorted().compactMap { position -> ShelfPageState.Entry? in
                guard let tile = indexedTiles[position], let itemFrame = geometry.frame(at:position) else { return nil }
                return .init(index:position,tile:tile,frame:itemFrame.offsetBy(dx:geometry.verticalList ? 0 : -CGFloat(index)*geometry.width,dy:-(bandRect?.minY ?? 0)))
            }
            if page.state.presentationActive != presentationActive { page.state.presentationActive = presentationActive }
            let entriesChanged = page.state.present(entries,size:size)
            let active = entries.contains { $0.tile.visual.motion.animating }
            if page.state.motionActive != active { page.state.motionActive = active }
            let plateActive = pageHasActivePlateMotion(page)
            let plateChanged = page.state.plateMotionActive != plateActive
            if plateChanged { page.state.plateMotionActive = plateActive }
            let calibratedBadges = canvas.calibratedGlassControls
            if page.state.calibratedGlassBadges != calibratedBadges { page.state.calibratedGlassBadges = calibratedBadges }
            let largeChanged = updateLargeContainer(for:page)
            if entriesChanged || plateChanged || largeChanged { bumpMotionPlateRevision(for:page) }
            if let optical = page.optical {
                optical.layoutSubtreeIfNeeded()
                page.foreground.layoutSubtreeIfNeeded()
            }
        }
        updateBadgeVisibility(editing:canvas.editingApps)
    }
    private func pageHasActivePlateMotion(_ page: Page) -> Bool {
        page.state.entries.contains {
            let face = $0.tile.visual.state.face
            return face?.glass == true && face?.plateVisible == true && $0.tile.visual.motion.animating
        }
    }
    private func pageHasLargeGlassPlate(_ page: Page) -> Bool {
        page.state.entries.contains {
            let face = $0.tile.visual.state.face
            return face?.glass == true && face?.plateVisible == true && face?.item.size != .small
        }
    }
    @discardableResult private func updateLargeContainer(for page: Page) -> Bool {
        let large = pageHasLargeGlassPlate(page)
        guard page.state.largeContainer != large else { return false }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { page.state.largeContainer = large }
        return true
    }
    private func bumpMotionPlateRevision(for page: Page) {
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { page.state.motionPlateRevision &+= 1 }
    }
    func refreshMotionContainerState() {
        guard !preparing else { return }
        let calibratedBadges = canvas?.calibratedGlassControls == true
        updateBadgeVisibility(editing:canvas?.editingApps == true)
        for page in pages.values {
            if page.state.calibratedGlassBadges != calibratedBadges {
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) { page.state.calibratedGlassBadges = calibratedBadges }
            }
            let plateActive = pageHasActivePlateMotion(page)
            if page.state.plateMotionActive != plateActive { page.state.plateMotionActive = plateActive }
            _ = updateLargeContainer(for:page)
            bumpMotionPlateRevision(for:page)
            page.optical?.layoutSubtreeIfNeeded()
            page.badges?.layoutSubtreeIfNeeded()
        }
    }
    func flushOpticalPages() {
        for page in pages.values {
            _ = updateLargeContainer(for:page)
            bumpMotionPlateRevision(for:page)
            page.optical?.layoutSubtreeIfNeeded()
            page.foreground.layoutSubtreeIfNeeded()
        }
    }
    func usesLargeGlassShadow(for tile: ShelfTile?) -> Bool {
        if let tile, let page = pages.values.first(where: { $0.state.entries.contains { $0.tile === tile } }) {
            return pageHasLargeGlassPlate(page)
        }
        return pages.values.contains { pageHasLargeGlassPlate($0) }
    }
    static func sharpOpacity(for amount: Double) -> Double {
        let b = min(1,max(0,amount))
        return 1-b*b
    }
    static func blurOpacity(for amount: Double) -> Double {
        let b = min(1,max(0,amount))
        let inverse = 1-b
        return 1-inverse*inverse
    }
    var foregroundDefocus: CGFloat {
        guard defocusActive else { return 0 }
        let blurAlpha = Double((defocusLayer.presentation() ?? defocusLayer).opacity)
        let b = 1-sqrt(max(0,1-blurAlpha))
        return CGFloat(b)*Self.defocusMaxRadius
    }
    func warmForegroundDefocus(appearance: NSAppearance) {
        let viewport = (enclosingScrollView?.documentVisibleRect ?? bounds).integral
        guard !viewport.isEmpty else { return }
        let activeSelection = canvas?.content === self ? canvas?.selected : sceneSelection
        if let cached = cachedDefocus,
           cached.viewport == viewport,
           cached.dataRevision == dataRevision,
           cached.layoutRevision == pageLayout.revision,
           cached.appearanceName == appearance.name,
           cached.selection == activeSelection {
            return
        }
        let visiblePages = pages.values.filter { !$0.foreground.frame.intersection(viewport).isEmpty }
        guard let first = visiblePages.first else { return }
        let foreground: NSView = visiblePages.count == 1 ? first.foreground : foregroundPlane
        let rawSample = viewport.insetBy(dx:-20,dy:-20).intersection(foreground.frame).integral
        guard !rawSample.isEmpty else { return }
        let localSample = foreground.convert(rawSample,from:self)
        let sampleScale: CGFloat = 0.5
        let pixelWidth = max(1,Int((rawSample.width*sampleScale).rounded()))
        let pixelHeight = max(1,Int((rawSample.height*sampleScale).rounded()))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:pixelWidth,pixelsHigh:pixelHeight,
                                         bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,
                                         colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0) else { return }
        rep.size = rawSample.size
        appearance.performAsCurrentDrawingAppearance {
            foreground.layoutSubtreeIfNeeded()
            foreground.cacheDisplay(in:localSample,to:rep)
        }
        guard let sharp = rep.cgImage else { return }
        let source = CIImage(cgImage:sharp)
        let filtered = source.applyingFilter("CIGaussianBlur",parameters:[kCIInputRadiusKey:Self.defocusMaxRadius*sampleScale])
        let scaledPad = Self.defocusPad*sampleScale
        let outputExtent = source.extent.insetBy(dx:-scaledPad,dy:-scaledPad)
        guard let blurred = Self.blurContext.createCGImage(filtered,from:outputExtent) else { return }
        cachedDefocus = DefocusSnapshot(image:blurred,frame:rawSample.insetBy(dx:-Self.defocusPad,dy:-Self.defocusPad),
                                        viewport:viewport,dataRevision:dataRevision,layoutRevision:pageLayout.revision,
                                        appearanceName:appearance.name,selection:activeSelection)
    }
    func beginDefocusOverlay(appearance: NSAppearance) {
        warmForegroundDefocus(appearance:appearance)
        guard let snapshot = cachedDefocus else { return }
        foregroundLayer.removeAnimation(forKey:ShelfBrowseTransition.animationKey)
        defocusLayer.removeAnimation(forKey:ShelfBrowseTransition.animationKey)
        defocusOverlay.frame = snapshot.frame
        defocusLayer.contents = snapshot.image
        defocusLayer.contentsGravity = .resize
        defocusLayer.contentsScale = 1
        foregroundLayer.opacity = 1
        defocusLayer.opacity = 0
        if defocusOverlay.superview !== self {
            addSubview(defocusOverlay,positioned:.below,relativeTo:foregroundPlane)
        }
        defocusActive = true
        defocusAmount = 0
    }
    func setForegroundDefocus(_ radius:CGFloat) {
        guard defocusActive else { return }
        let b = radius/Self.defocusMaxRadius
        guard b != defocusAmount else { return }
        defocusAmount = b
        foregroundLayer.opacity = Float(Self.sharpOpacity(for:Double(b)))
        defocusLayer.opacity = Float(Self.blurOpacity(for:Double(b)))
    }
    func applyAnimatedDefocusEnd(amount:Double) {
        guard defocusActive else { return }
        defocusAmount = CGFloat(amount)
        foregroundLayer.opacity = Float(Self.sharpOpacity(for:amount))
        defocusLayer.opacity = Float(Self.blurOpacity(for:amount))
    }
    func invalidateDefocusAmount() {
        defocusAmount = -1
    }
    func restoreForegroundFocus() {
        foregroundLayer.removeAnimation(forKey:ShelfBrowseTransition.animationKey)
        defocusLayer.removeAnimation(forKey:ShelfBrowseTransition.animationKey)
        foregroundLayer.opacity = 1
        defocusLayer.opacity = 0
        defocusOverlay.removeFromSuperview()
        defocusActive = false
        defocusAmount = 0
    }
    func clearDefocusCache() {
        cachedDefocus = nil
    }
    func collapseIdlePages(keeping page: Int, canvas: ShelfCanvas) {
        cachedDefocus = nil
        releaseRetiredInputs()
        guard !pageLayout.geometry.verticalList else { return }
        let geometry = pageLayout.geometry
        for (index, tile) in indexedTiles where geometry.page(for: index) != page {
            indexedTiles.removeValue(forKey: index)
            lastIndices.remove(index)
            retire(tile, canvas: canvas)
        }
        for (pageIndex, removed) in pages where pageIndex != page {
            pages.removeValue(forKey: pageIndex)
            removed.optical?.removeFromSuperview()
            removed.badges?.removeFromSuperview()
            removed.foreground.removeFromSuperview()
        }
        preparedRevision = -1
    }
    func setPresentationActive(_ active:Bool) {
        guard presentationActive != active else { return }
        presentationActive = active
        for page in pages.values { page.state.presentationActive = active }
    }
    private func refreshMotionActivity() {
        guard !preparing else { return }
        for page in pages.values {
            let active = page.state.entries.contains { $0.tile.visual.motion.animating }
            let activeChanged = active != page.state.motionActive
            if activeChanged { page.state.motionActive = active }
            let plateActive = pageHasActivePlateMotion(page)
            let plateChanged = plateActive != page.state.plateMotionActive
            if plateChanged { page.state.plateMotionActive = plateActive }
            let motionValues = page.state.entries.map(\.tile.visual.motion.value)
            let valuesChanged = motionValues != page.motionValues
            if valuesChanged { page.motionValues = motionValues }
            if activeChanged || plateChanged || valuesChanged { bumpMotionPlateRevision(for:page) }
        }
    }
    func freezePresentation() { frozen = true; setAccessibilityHidden(true) }
    func unfreezePresentation() { frozen = false; setAccessibilityHidden(false) }
    func releaseRetiredInputs() { retiredInputs.forEach { $0.removeFromSuperview() }; retiredInputs.removeAll() }
    func prepareForDisplay() {
        prepare()
        for page in pages.values { page.foreground.layoutSubtreeIfNeeded(); page.foreground.displayIfNeeded(); page.optical?.layoutSubtreeIfNeeded(); page.badges?.layoutSubtreeIfNeeded() }
    }
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event:NSEvent) { if canvas?.editingApps == true { canvas?.setEditingApps(false) } }
    override func rightMouseDown(with event:NSEvent) { canvas?.rightMouseDown(with:event) }
    override func keyDown(with event:NSEvent) { if canvas?.key(event) != true { super.keyDown(with:event) } }
    override func scrollWheel(with event:NSEvent) {
        canvas?.suspendPointerLight()
        if canvas?.verticalList == true { enclosingScrollView?.scrollWheel(with:event) } else { canvas?.wheel(event) }
    }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        guard !isHidden, !isAccessibilityHidden(), let window else { return nil }
        let local = convert(window.convertPoint(fromScreen:point),from:nil)
        let visible = enclosingScrollView?.documentVisibleRect ?? bounds
        guard visible.contains(local) else { return nil }
        for page in pages.values where page.state.presentationActive && page.foreground.frame.contains(local) {
            if let hit = page.foreground.accessibilityHitTest(point) { return hit }
        }
        return super.accessibilityHitTest(point)
    }
    override func draggingEntered(_ sender:NSDraggingInfo) -> NSDragOperation { canvas?.dragUpdate(sender) ?? [] }
    override func draggingUpdated(_ sender:NSDraggingInfo) -> NSDragOperation { canvas?.dragUpdate(sender) ?? [] }
    override func draggingExited(_ sender:NSDraggingInfo?) { canvas?.dragExited(sender) }
    override func prepareForDragOperation(_ sender:NSDraggingInfo) -> Bool { canvas?.validDrag(sender) == true }
    override func performDragOperation(_ sender:NSDraggingInfo) -> Bool { _ = canvas?.dragUpdate(sender); return canvas?.drop(sender) == true }
}

private final class ShelfForegroundPlane: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
}

private final class ShelfDefocusOverlay: NSView {
    override var isFlipped: Bool { false }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    override init(frame:NSRect) {
        super.init(frame:frame); wantsLayer = true; clipsToBounds = false
        layer?.contentsFormat = .RGBA8Uint
        if #available(macOS 26.0, *) { layer?.preferredDynamicRange = .standard }
        setAccessibilityElement(false); setAccessibilityHidden(true)
    }
    required init?(coder:NSCoder) { fatalError() }
}
