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

/// Foreground-only defocus. Optics never subscribe to this clock.
@MainActor private final class ShelfForegroundEffects: ObservableObject {
    @Published private(set) var revision = 0
    private var target = 0.0
    private var motion: ShelfScalarMotion?
    private var completion: DispatchWorkItem?
    var animating: Bool { motion != nil }
    func value(at time:Double) -> CGFloat { motion?.value(at:time) ?? target }
    func set(_ value:Double,duration:Double) {
        if value == target, duration > 0 || motion == nil { return }
        let time = CACurrentMediaTime(), current = self.value(at:time)
        completion?.cancel(); completion = nil
        motion = duration > 0 ? ShelfScalarMotion(source:current,target:value,start:time,duration:duration,
            curve:.bezier(startControlPoint:.init(x:0.2,y:0.8),endControlPoint:.init(x:0.2,y:1))) : nil
        target = value
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { revision &+= 1 }
        if duration > 0 {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.motion = nil; self.completion = nil
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) { self.revision &+= 1 }
            }
            completion = work; DispatchQueue.main.asyncAfter(deadline:.now()+duration,execute:work)
        }
    }
}

@MainActor final class ShelfTileMotionState: ObservableObject {
    struct Value: Equatable {
        var offset = CGSize.zero
        var opacity = 1.0
        var folderScale = 1.0
        var artworkHidden = false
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

struct ShelfOpticalWarp {
    let map: (CGPath) -> CGPath
    let time: Double
}
@MainActor final class ShelfPageOpticalPlayback {
    struct Plane { let view: NSView; let aboveForeground: Bool }
    let planes: [Plane]
    private let apply: (ShelfOpticalWarp,Bool) -> Void
    private let finish: () -> Void
    init(planes:[Plane],apply:@escaping (ShelfOpticalWarp,Bool) -> Void,finish:@escaping () -> Void) {
        self.planes = planes; self.apply = apply; self.finish = finish
    }
    func present(_ warp:ShelfOpticalWarp, visible:Bool) { apply(warp,visible) }
    func restore() { finish() }
}
private struct ShelfBadgePaths {
    let circle: CGPath
    let cross: CGPath
}
private struct ShelfPageOpticalFrame {
    let time: Double
    let canvasSize: CGSize
    let visible: Bool
    let plates: [String:CGPath]
    let badges: [String:ShelfBadgePaths]
}
@MainActor private final class ShelfPageOpticsState: ObservableObject {
    @Published var frame: ShelfPageOpticalFrame?
}

@MainActor private final class ShelfPageState: ObservableObject {
    struct Entry: Identifiable {
        let index: Int
        let tile: ShelfTile
        let frame: CGRect
        var id: String { tile.content!.id }
    }
    @Published private(set) var entries: [Entry] = []
    let optics = ShelfPageOpticsState()
    let badgeOptics = ShelfPageOpticsState()
    var opticsBorrowed = false
    @Published var motionActive = false
    @Published var presentationActive = true
    @Published var macroTime: Double?
    var size = CGSize.zero
    func present(_ values:[Entry],size:CGSize) {
        guard self.size != size || entries.count != values.count || !zip(entries,values).allSatisfy({ $0.tile === $1.tile && $0.frame == $1.frame }) else { return }
        self.size = size
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { entries = values }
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
        if face.plateVisible, let image = ShelfIconGeometry.shadowImage {
            let reference = face.geometry.folderCornerReferenceSize
            let scale = 128*ShelfIconGeometry.bodyFraction/reference
            let cap = 63.5/scale
            let frame = face.geometry.visibleArtworkFrame.insetBy(dx:-reference*ShelfIconGeometry.outsetFraction,dy:-reference*ShelfIconGeometry.outsetFraction)
            Image(decorative:image,scale:scale)
                .resizable(capInsets:EdgeInsets(top:cap,leading:cap,bottom:cap,trailing:cap),resizingMode:.stretch)
                .frame(width:frame.width,height:frame.height)
                .position(x:frame.midX,y:frame.midY)
                .opacity(Double(ShelfIconGeometry.shadowOpacity(liquidGlass:face.glass,large:face.item.size != .small)))
        }
    }
}

/// Shared geometry preparation for resting views and a complete live pose.
/// During Genie the views consume the prepared paths without invoking the warp.
@MainActor private enum ShelfOpticalGeometry {
    static func mapped(_ path:CGPath, origin:CGPoint, warp:ShelfOpticalWarp?) -> CGPath {
        guard let warp else { return path }
        var source = CGAffineTransform(translationX:origin.x,y:origin.y)
        var local = CGAffineTransform(translationX:-origin.x,y:-origin.y)
        return warp.map(path.copy(using:&source)!).copy(using:&local)!
    }
    static func plate(state:ShelfTileFaceState, motion:ShelfTileMotionState, warp:ShelfOpticalWarp?,
                      origin:CGPoint, viewport:CGRect?, time:Double) -> CGPath? {
        guard let face = state.face, face.glass, face.plateVisible, let source = state.opticalOutline else { return nil }
        let art = face.geometry.visibleArtworkFrame, pose = motion.pose(at:time), offset = motion.offset(at:time)
        var transform = CGAffineTransform(translationX:art.midX+pose.x+offset.width,y:art.midY+pose.y+offset.height)
            .rotated(by:pose.rotation).translatedBy(x:-art.midX,y:-art.midY)
            .translatedBy(x:face.size.width/2,y:face.size.height/2).scaledBy(x:motion.folderScale(at:time),y:motion.folderScale(at:time))
            .translatedBy(x:-face.size.width/2,y:-face.size.height/2)
        let path = source.copy(using:&transform)!
        if let viewport, !path.boundingBoxOfPath.offsetBy(dx:origin.x,dy:origin.y).intersects(viewport) { return nil }
        return mapped(path,origin:origin,warp:warp)
    }
    static func badge(value:ShelfRemovalBadgeState.Value, motion:ShelfTileMotionState, warp:ShelfOpticalWarp?,
                      origin:CGPoint, viewport:CGRect?, time:Double) -> ShelfBadgePaths? {
        guard value.visible else { return nil }
        let offset = motion.offset(at:time)
        let rect = value.frame.insetBy(dx:2,dy:2).offsetBy(dx:offset.width,dy:offset.height)
        if let viewport, !rect.offsetBy(dx:origin.x,dy:origin.y).intersects(viewport) { return nil }
        let circle = mapped(CGPath(ellipseIn:rect,transform:nil),origin:origin,warp:warp)
        // Each stroked diagonal is one closed contour for the material fitter.
        let cross = CGMutablePath(), half: CGFloat = 3.3
        for direction in [CGFloat(-1),1] {
            let line = CGMutablePath()
            line.move(to:CGPoint(x:rect.midX-half,y:rect.midY-half*direction))
            line.addLine(to:CGPoint(x:rect.midX+half,y:rect.midY+half*direction))
            cross.addPath(mapped(line.copy(strokingWithWidth:1.25,lineCap:.round,lineJoin:.round,miterLimit:1),origin:origin,warp:warp))
        }
        return ShelfBadgePaths(circle:circle,cross:cross)
    }
}

/// A complete badge lives above app artwork. Its public vector glyph and
/// material contour share the same nonlinear map during macro playback.
@MainActor private struct ShelfSceneRemovalBadge: View {
    @ObservedObject var state: ShelfRemovalBadgeState
    @ObservedObject var motion: ShelfTileMotionState
    let id: String
    let playback: ShelfPageOpticalFrame?
    let time: Double
    @Environment(\.colorScheme) private var scheme
    private var paths: ShelfBadgePaths? {
        if let playback { return playback.badges[id] }
        return ShelfOpticalGeometry.badge(value:state.value,motion:motion,warp:nil,origin:.zero,viewport:nil,time:time)
    }
    var body: some View {
        let value = state.value
        if value.visible, let paths {
            let box = paths.circle.boundingBoxOfPath
            let shade = scheme == .dark ? (value.pressed ? 0.26 : value.hovered ? 0.22 : 0.17)
                : (value.pressed ? 0.78 : value.hovered ? 0.84 : 0.90)
            var local = CGAffineTransform(translationX:-box.minX,y:-box.minY)
            let localCircle = ShelfScenePath(outline:Path(paths.circle.copy(using:&local)!))
            let localCross = ShelfScenePath(outline:Path(paths.cross.copy(using:&local)!))
            Group {
                if value.glass, #available(macOS 26.0,*) {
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
                        ShelfTileShadowContent(face:face)
                        ShelfTileArtworkContent(face:face,folderScale:motion.folderScale(at:time))
                    }.frame(width:face.size.width,height:face.size.height,alignment:.topLeading))
                    .opacity(motion.value.artworkHidden ? 0 : 1)
                ShelfTileLabelContent(face:face)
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
@MainActor private struct ShelfSceneOpticalTile: View {
    @ObservedObject var state: ShelfTileFaceState
    @ObservedObject var motion: ShelfTileMotionState
    let playback: ShelfPageOpticalFrame?
    let time: Double
    private var outline: CGPath? {
        if let playback, let face = state.face { return playback.plates[face.item.id] }
        return ShelfOpticalGeometry.plate(state:state,motion:motion,warp:nil,origin:.zero,viewport:nil,time:time)
    }
    var body: some View {
        if let face = state.face, #available(macOS 26.0,*) {
            ZStack(alignment:.topLeading) {
                if face.glass, face.plateVisible, let outline { plate(outline) }
            }.frame(width:face.size.width,height:face.size.height,alignment:.topLeading)
                .opacity(motion.value.artworkHidden ? 0 : motion.opacity(at:time))
        }
    }
    @available(macOS 26.0,*) private func plate(_ mapped:CGPath) -> some View {
        let box = mapped.boundingBoxOfPath
        var local = CGAffineTransform(translationX:-box.minX,y:-box.minY)
        return Color.clear.frame(width:box.width,height:box.height)
            .glassEffect(.regular,in:ShelfScenePath(outline:Path(mapped.copy(using:&local)!)))
            .position(x:box.midX,y:box.midY)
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
                .help(semantics.value.help).accessibilityAddTraits(semantics.value.selected ? .isSelected : [])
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
        TimelineView(.animation(paused:!state.presentationActive || !state.motionActive || state.macroTime != nil)) { context in
            let time = state.macroTime ?? (CACurrentMediaTime()+context.date.timeIntervalSinceNow)
            ZStack(alignment:.topLeading) {
                ForEach(state.entries) { entry in
                    ShelfAccessibleTile(tile:entry.tile,semantics:entry.tile.semantics,removal:entry.tile.removeButton.presentation,time:entry.tile.visual.motion.animating ? time : 0)
                        .frame(width:entry.frame.width,height:entry.frame.height)
                        .position(x:entry.frame.midX,y:entry.frame.midY)
                }
            }.frame(width:state.size.width,height:state.size.height,alignment:.topLeading)
        }
    }
}

/// Blur samples change the effect around an unchanged content value. The item
/// timeline runs only for local motion; defocus alone does not drive that clock.
@MainActor private struct ShelfRenderedForegroundPage: View {
    @ObservedObject var state: ShelfPageState
    @ObservedObject var effects: ShelfForegroundEffects
    private let content: ShelfRenderedForegroundItems
    init(state:ShelfPageState,effects:ShelfForegroundEffects) {
        self.state = state; self.effects = effects
        content = ShelfRenderedForegroundItems(state:state)
    }
    var body: some View {
        TimelineView(.animation(paused:!state.presentationActive || !effects.animating || state.macroTime != nil)) { context in
            let time = state.macroTime ?? (CACurrentMediaTime()+context.date.timeIntervalSinceNow)
            content.blur(radius:effects.value(at:time))
        }.accessibilityHidden(!state.presentationActive)
    }
}
@MainActor private struct ShelfRenderedOpticalPage: View {
    @ObservedObject var state: ShelfPageState
    @ObservedObject var optics: ShelfPageOpticsState
    var badges = false
    var body: some View {
        TimelineView(.animation(paused:!state.presentationActive || !state.motionActive || optics.frame != nil)) { context in
            let time = optics.frame?.time ?? (CACurrentMediaTime()+context.date.timeIntervalSinceNow)
            Group {
                if #available(macOS 26.0,*) { GlassEffectContainer(spacing:0) { content(at:time) } }
                else if badges { content(at:time) }
                else { Color.clear }
            }
            .frame(width:optics.frame?.canvasSize.width ?? state.size.width,height:optics.frame?.canvasSize.height ?? state.size.height,alignment:.topLeading)
            .opacity(optics.frame?.visible == false ? 0 : 1)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
    private func content(at time:Double) -> some View {
        ZStack(alignment:.topLeading) {
            ForEach(state.entries) { entry in
                Group {
                    if badges {
                        ShelfSceneRemovalBadge(state:entry.tile.removeButton.presentation,motion:entry.tile.visual.motion,
                            id:entry.id,playback:optics.frame,time:time)
                    } else {
                        ShelfSceneOpticalTile(state:entry.tile.visual.state,motion:entry.tile.visual.motion,
                            playback:optics.frame,time:time)
                    }
                }
                .frame(width:entry.frame.width,height:entry.frame.height)
                .position(x:entry.frame.midX,y:entry.frame.midY)
            }
        }.frame(width:optics.frame?.canvasSize.width ?? state.size.width,height:optics.frame?.canvasSize.height ?? state.size.height,alignment:.topLeading)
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
    private struct Page {
        let state: ShelfPageState
        let optical: NSView
        let foreground: NSView
        let badges: NSView
    }
    private var pages: [Int:Page] = [:]
    private let foregroundEffects = ShelfForegroundEffects()
    private var preparing = false
    private var frozen = false
    private var presentationActive = true
    private var retiredInputs: [ShelfTile] = []
    private var dataRevision = 0
    private var preparedRevision = -1
    private var preparedDataRevision = -1
    private var preparedSelection: String?
    private var preparedSettled = -1
    private var lastIndices: [Int] = []
    override var isFlipped: Bool { true }
    var preparedTiles: [ShelfTile] { indexedTiles.keys.sorted().compactMap { indexedTiles[$0] } }
    var preparedIndices: [Int] { indexedTiles.keys.sorted() }
    var hostingViewCount: Int { pages.count*3 }
    var hostingViewIdentities: [ObjectIdentifier] { pages.keys.sorted().flatMap { index in [ObjectIdentifier(pages[index]!.optical),ObjectIdentifier(pages[index]!.foreground),ObjectIdentifier(pages[index]!.badges)] } }
    var itemCount: Int { values.count }
    var borrowedOpticalPageCount: Int { pages.values.filter { $0.state.opticsBorrowed }.count }
    init(layout:ShelfPageLayout) {
        self.pageLayout = layout
        super.init(frame:.zero); wantsLayer = true; clipsToBounds = false
        setAccessibilityElement(false); setAccessibilityLabel("Applications")
        registerForDraggedTypes([ShelfCanvas.dragType])
        layout.changed = { [weak self] in self?.needsLayout = true }
    }
    required init?(coder:NSCoder) { fatalError() }
    func present(_ values:[ShelfTileContent]) { self.values = values; dataRevision += 1; needsLayout = true; prepare() }
    func tile(at index:Int) -> ShelfTile? { indexedTiles[index] }
    override func layout() {
        super.layout(); prepare()
        if let canvas, canvas.content === self { canvas.setOffset(canvas.offset) }
    }
    func prepare() {
        guard !preparing, !frozen, let canvas else { return }
        preparing = true; defer { preparing = false }
        if canvas.content === self { values = canvas.items }
        let geometry = pageLayout.geometry
        let viewport = enclosingScrollView?.documentVisibleRect ?? bounds
        var indices = Set(pageLayout.indices(in:viewport))
        if let id = canvas.dragLiftID, let source = values.firstIndex(where:{$0.id == id}), indexedTiles[source] != nil { indices.insert(source) }
        let ordered = indices.sorted()
        guard preparedRevision != pageLayout.revision || preparedDataRevision != dataRevision ||
              preparedSelection != canvas.selected || preparedSettled != canvas.settledPage || lastIndices != ordered else { return }
        preparedRevision = pageLayout.revision; preparedDataRevision = dataRevision
        preparedSelection = canvas.selected; preparedSettled = canvas.settledPage; lastIndices = ordered
        // Identity follows the item across packing/reorder, rather than its
        // old slot. This also preserves the editing epoch during drag reflow.
        var previous = Dictionary(uniqueKeysWithValues:indexedTiles.values.compactMap { tile in tile.content.map { ($0.id,tile) } })
        indexedTiles.removeAll(keepingCapacity:true)
        for index in ordered where values.indices.contains(index) {
            guard let frame = geometry.frame(at:index) else { continue }
            let tile = previous.removeValue(forKey:values[index].id) ?? ShelfTile(frame:frame)
            if tile.frame != frame { tile.frame = frame }
            if tile.superview !== self { addSubview(tile) }
            indexedTiles[index] = tile
            tile.visual.motion.activityChanged = { [weak self] in self?.refreshMotionActivity() }
            if tile.content != values[index] { tile.configure(values[index],canvas:canvas) }
            tile.chosen = values[index].id == canvas.selected
            tile.setPageAccessible(canvas.content === self && geometry.page(for:index) == canvas.settledPage)
            tile.layoutSubtreeIfNeeded()
        }
        for tile in previous.values {
            if tile === canvas.nativeDragTile { retiredInputs.append(tile) }
            else { tile.removeFromSuperview() }
        }
        let groups = Dictionary(grouping:indices.filter { values.indices.contains($0) }) { geometry.verticalList ? 0 : geometry.page(for:$0) }
        for page in Array(pages.keys) where groups[page] == nil {
            let removed = pages.removeValue(forKey:page)!
            if !removed.state.opticsBorrowed { removed.optical.removeFromSuperview(); removed.badges.removeFromSuperview() }
            removed.foreground.removeFromSuperview()
        }
        for (index,indices) in groups {
            let page: Page
            if let existing = pages[index] { page = existing }
            else {
                let state = ShelfPageState()
                let optical = ShelfPassiveTileHost(rootView:ShelfRenderedOpticalPage(state:state,optics:state.optics))
                let foreground = ShelfPassiveTileHost(rootView:ShelfRenderedForegroundPage(state:state,effects:foregroundEffects))
                let badges = ShelfPassiveTileHost(rootView:ShelfRenderedOpticalPage(state:state,optics:state.badgeOptics,badges:true))
                optical.sizingOptions = []; foreground.sizingOptions = []; badges.sizingOptions = []
                for host in [optical,foreground,badges] { host.wantsLayer = true; host.clipsToBounds = false }
                optical.setAccessibilityHidden(true); badges.setAccessibilityHidden(true)
                addSubview(optical,positioned:.below,relativeTo:nil)
                let topForeground = subviews.last { view in pages.values.contains { $0.foreground === view } }
                addSubview(foreground,positioned:.above,relativeTo:topForeground ?? optical)
                addSubview(badges,positioned:.above,relativeTo:nil)
                page = Page(state:state,optical:optical,foreground:foreground,badges:badges); pages[index] = page
            }
            let size = CGSize(width:geometry.width,height:geometry.verticalList ? geometry.contentSize.height : geometry.height)
            let frame = CGRect(x:geometry.verticalList ? 0 : CGFloat(index)*geometry.width,y:0,width:size.width,height:size.height)
            if !page.state.opticsBorrowed {
                if page.optical.frame != frame { page.optical.frame = frame }
                if page.badges.frame != frame { page.badges.frame = frame }
            }
            if page.foreground.frame != frame { page.foreground.frame = frame }
            let entries = indices.sorted().compactMap { position -> ShelfPageState.Entry? in
                guard let tile = indexedTiles[position], let frame = geometry.frame(at:position) else { return nil }
                return .init(index:position,tile:tile,frame:frame.offsetBy(dx:-CGFloat(index)*geometry.width,dy:0))
            }
            if page.state.presentationActive != presentationActive { page.state.presentationActive = presentationActive }
            page.state.present(entries,size:size)
            let active = entries.contains { $0.tile.visual.motion.animating }
            if page.state.motionActive != active { page.state.motionActive = active }
            page.optical.layoutSubtreeIfNeeded(); page.foreground.layoutSubtreeIfNeeded(); page.badges.layoutSubtreeIfNeeded()
        }
    }
    func beginOpticalPlayback(in destination:NSView, sourcePlane:NSView, sourceFrame:CGRect) -> [ShelfPageOpticalPlayback] {
        let viewport = enclosingScrollView?.documentVisibleRect ?? bounds
        return pages.values.compactMap { page in
            guard !page.state.opticsBorrowed, page.optical.frame.intersects(viewport), page.state.entries.contains(where:{ ($0.tile.visual.face?.glass == true && $0.tile.visual.face?.plateVisible == true) || ($0.tile.removeButton.presentation.value.visible && $0.tile.removeButton.presentation.value.glass) }) else { return nil }
            let originalFrame = page.optical.frame
            let origin = page.optical.convert(CGPoint.zero,to:sourcePlane)
            let sourceOrigin = CGPoint(x:origin.x-sourceFrame.minX,y:origin.y-sourceFrame.minY)
            let clip = viewport.offsetBy(dx:-originalFrame.minX,dy:-originalFrame.minY)
            let mask = CAShapeLayer(); mask.fillColor = NSColor.black.cgColor; mask.frame = destination.bounds
            let originals = [page.optical,page.badges].map { ($0,$0.layer?.mask,$0.appearance) }
            let badgeMask = CAShapeLayer(); badgeMask.fillColor = NSColor.black.cgColor; badgeMask.frame = destination.bounds
            page.state.opticsBorrowed = true
            for view in [page.optical,page.badges] {
                view.appearance = canvas?.effectiveAppearance; destination.addSubview(view); view.frame = destination.bounds
            }
            page.optical.layer?.mask = mask; page.badges.layer?.mask = badgeMask
            var clipSource = CGAffineTransform(translationX:sourceOrigin.x,y:sourceOrigin.y)
            let sourceClip = CGPath(rect:clip,transform:&clipSource)
            @MainActor func prepareFrame(_ warp:ShelfOpticalWarp, visible:Bool) -> ShelfPageOpticalFrame {
                let localWarp = ShelfOpticalWarp(map:{ path in
                    var transform = CGAffineTransform(translationX:sourceOrigin.x,y:sourceOrigin.y)
                    return warp.map(path.copy(using:&transform)!)
                },time:warp.time)
                var plates: [String:CGPath] = [:], badges: [String:ShelfBadgePaths] = [:]
                for entry in page.state.entries {
                    let tile = entry.tile
                    plates[entry.id] = ShelfOpticalGeometry.plate(state:tile.visual.state,motion:tile.visual.motion,
                        warp:localWarp,origin:entry.frame.origin,viewport:clip,time:warp.time)
                    badges[entry.id] = ShelfOpticalGeometry.badge(value:tile.removeButton.presentation.value,motion:tile.visual.motion,
                        warp:localWarp,origin:entry.frame.origin,viewport:clip,time:warp.time)
                }
                return ShelfPageOpticalFrame(time:warp.time,canvasSize:destination.bounds.size,visible:visible,plates:plates,badges:badges)
            }
            var transaction = Transaction(); transaction.disablesAnimations = true
            let initial = prepareFrame(ShelfOpticalWarp(map:{ $0 },time:CACurrentMediaTime()),visible:true)
            withTransaction(transaction) { page.state.optics.frame = initial; page.state.badgeOptics.frame = initial }
            return ShelfPageOpticalPlayback(planes:[.init(view:page.optical,aboveForeground:false),.init(view:page.badges,aboveForeground:true)],apply:{ warp,visible in
                let frame = prepareFrame(warp,visible:visible)
                let updatePlates = !frame.plates.isEmpty || page.state.optics.frame?.plates.isEmpty == false
                let updateBadges = !frame.badges.isEmpty || page.state.badgeOptics.frame?.badges.isEmpty == false
                if updatePlates || updateBadges {
                    let mappedClip = warp.map(sourceClip)
                    if updatePlates { mask.path = mappedClip }
                    if updateBadges { badgeMask.path = mappedClip }
                }
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) {
                    if page.state.motionActive { page.state.macroTime = warp.time }
                    if updatePlates { page.state.optics.frame = frame }
                    if updateBadges { page.state.badgeOptics.frame = frame }
                }
                if page.state.motionActive { page.foreground.layoutSubtreeIfNeeded(); page.foreground.displayIfNeeded() }
                if updatePlates { page.optical.layoutSubtreeIfNeeded() }
                if updateBadges { page.badges.layoutSubtreeIfNeeded() }
            },finish:{ [weak self] in
                guard page.state.opticsBorrowed else { return }
                for (view,mask,appearance) in originals { view.layer?.mask = mask; view.appearance = appearance }
                page.state.opticsBorrowed = false
                if let self, self.pages.values.contains(where:{ $0.optical === page.optical }) {
                    self.addSubview(page.optical,positioned:.below,relativeTo:nil); page.optical.frame = originalFrame
                    self.addSubview(page.badges,positioned:.above,relativeTo:nil); page.badges.frame = originalFrame
                }
                else { page.optical.removeFromSuperview(); page.badges.removeFromSuperview() }
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) {
                    page.state.macroTime = nil; page.state.optics.frame = nil; page.state.badgeOptics.frame = nil
                }
                page.optical.layoutSubtreeIfNeeded(); page.foreground.layoutSubtreeIfNeeded(); page.badges.layoutSubtreeIfNeeded()
            })
        }
    }
    var foregroundDefocus: CGFloat { foregroundEffects.value(at:CACurrentMediaTime()) }
    func setForegroundDefocus(_ radius:CGFloat,duration:Double = 0) { foregroundEffects.set(Double(radius),duration:duration) }
    func setPresentationActive(_ active:Bool) {
        guard presentationActive != active else { return }
        presentationActive = active
        for page in pages.values { page.state.presentationActive = active }
    }
    private func refreshMotionActivity() {
        for page in pages.values {
            let active = page.state.entries.contains { $0.tile.visual.motion.animating }
            if active != page.state.motionActive { page.state.motionActive = active }
        }
    }
    func freezePresentation() { frozen = true; setAccessibilityHidden(true) }
    func releaseRetiredInputs() { retiredInputs.forEach { $0.removeFromSuperview() }; retiredInputs.removeAll() }
    func prepareForDisplay() {
        prepare()
        for page in pages.values { page.foreground.layoutSubtreeIfNeeded(); page.foreground.displayIfNeeded(); page.optical.layoutSubtreeIfNeeded(); page.badges.layoutSubtreeIfNeeded() }
    }
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event:NSEvent) { if canvas?.editingApps == true { canvas?.setEditingApps(false) } }
    override func rightMouseDown(with event:NSEvent) { canvas?.rightMouseDown(with:event) }
    override func keyDown(with event:NSEvent) { if canvas?.key(event) != true { super.keyDown(with:event) } }
    override func scrollWheel(with event:NSEvent) { if canvas?.verticalList == true { enclosingScrollView?.scrollWheel(with:event) } else { canvas?.wheel(event) } }
    override func draggingEntered(_ sender:NSDraggingInfo) -> NSDragOperation { canvas?.dragUpdate(sender) ?? [] }
    override func draggingUpdated(_ sender:NSDraggingInfo) -> NSDragOperation { canvas?.dragUpdate(sender) ?? [] }
    override func draggingExited(_ sender:NSDraggingInfo?) { canvas?.dragExited(sender) }
    override func prepareForDragOperation(_ sender:NSDraggingInfo) -> Bool { canvas?.validDrag(sender) == true }
    override func performDragOperation(_ sender:NSDraggingInfo) -> Bool { _ = canvas?.dragUpdate(sender); return canvas?.drop(sender) == true }
}
