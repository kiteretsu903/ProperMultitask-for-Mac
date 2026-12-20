import AppKit
import SwiftUI
import TaskbarCore

/// Declarative tile content. AppKit adapters own input and the public outer
/// animation layers; no code reaches into a hosting view's private layer tree.
struct ShelfPreview: Identifiable {
    let id: String
    let image: CGImage?
    let frame: CGRect
    let target: String
    var entrance = false
    var retiring = false
}

extension ShelfTileContent {
    var artworkOpacity: Double { available || folder ? 1 : 0.45 }
}

@MainActor struct ShelfTileFace {
    let item: ShelfTileContent
    let size: CGSize
    var pressed = false
    var pressedID: String?
    var folderTarget = false
    var concealedPreview: String?
    var focus = false
    var glass = false
    var reduced = false
    var insertionOrigin: CGPoint?
    var retiredPreviews: [ShelfPreview] = []
    var displayedPreviews: [ShelfPreview] { previews+retiredPreviews }
    func matches(_ other: Self) -> Bool {
        size == other.size && pressed == other.pressed && pressedID == other.pressedID && folderTarget == other.folderTarget &&
        concealedPreview == other.concealedPreview && focus == other.focus && glass == other.glass && reduced == other.reduced &&
        item == other.item
    }
    var geometry: ShelfTileGeometry { ShelfTileGeometry(content:item,bounds:CGRect(origin:.zero,size:size)) }
    var previews: [ShelfPreview] {
        guard item.presentation == .grid || item.presentation == .list else { return [] }
        if !item.folder {
            return [.init(id:item.id,image:item.artwork.first,frame:geometry.artworkFrame,target:item.id)]
        }
        let count = min(item.artwork.count,item.size == .small ? 9 : item.size.previewCapacity+3)
        var result = (0..<count).map { index -> ShelfPreview in
            let direct = item.size == .small || index < item.directPreviewCount
            let rect = direct ? geometry.previewFrame(index) : geometry.entrancePreviewFrame(index-item.directPreviewCount)
            return .init(id:item.previewIDs[index],image:item.artwork[index],
                         frame:rect.insetBy(dx:-rect.width*ShelfIconGeometry.outsetFraction,dy:-rect.height*ShelfIconGeometry.outsetFraction),
                         target:!direct || item.size == .small ? item.id : item.previewIDs[index])
        }
        if item.size != .small && !item.category && item.miniatureCount == 0 {
            let rect = geometry.previewFrame(item.size.previewCapacity-1)
            result.append(.init(id:"entrance:"+item.id,image:nil,frame:rect.insetBy(dx:rect.width*0.28,dy:rect.height*0.28),target:item.id,entrance:true))
        }
        return result
    }
    var folderScale: CGFloat { item.folder && folderTarget && !reduced ? 1.035 : 1 }
    var plateVisible: Bool { item.folder || folderTarget }
    var captionFrame: CGRect { CGRect(x:4,y:geometry.labelY,width:size.width-8,height:max(14,min(34,size.height-geometry.labelY))) }
    var listSelectionFrame: CGRect {
        let width = (item.name as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:15)]).width
        return CGRect(x:2,y:3,width:min(size.width-4,62+min(max(0,size.width-100),ceil(width))+10),height:size.height-6)
    }
    func selected(_ preview: ShelfPreview) -> Bool { pressed && (item.folder ? pressedID == preview.target : true) }
    func scale(_ preview: ShelfPreview) -> CGFloat {
        if folderTarget && !item.folder && !reduced {
            return geometry.visibleArtworkFrame.width*(1-2*0.15-2*0.07)/3/(preview.frame.width*ShelfIconGeometry.bodyFraction)
        }
        return selected(preview) && !reduced ? 0.96 : 1
    }
    func offset(_ preview: ShelfPreview) -> CGSize {
        guard folderTarget && !item.folder && !reduced else { return .zero }
        let body = geometry.visibleArtworkFrame, side = body.width*(1-2*0.15-2*0.07)/3
        return CGSize(width:body.minX+body.width*0.15+side/2-preview.frame.midX,
                      height:body.minY+body.height*0.15+side/2-preview.frame.midY)
    }
}

struct ShelfFolderPlateStyle {
    let dark: Bool
    let opaque: Bool
    var fill: NSColor { fill(at:0) }
    var stroke: NSColor { stroke(at:0) }
    static let lineWidth: CGFloat = 0.5
    init(dark:Bool, opaque:Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency) {
        self.dark = dark
        self.opaque = opaque
    }
    func fill(at progress:CGFloat) -> NSColor {
        if opaque { return .controlBackgroundColor }
        if !dark { return .white.withAlphaComponent(0.42) }
        return NSColor(white:1-0.90*progress,alpha:0.16+0.20*progress)
    }
    func stroke(at progress:CGFloat) -> NSColor {
        .white.withAlphaComponent(dark ? 0.13+0.12*progress : 0.28+0.34*progress)
    }
    static func width(at progress:CGFloat) -> CGFloat {
        lineWidth+0.25*progress
    }
}

struct ShelfTileOutline: Shape {
    let frame: CGRect
    var contour: ConcentricCapsule
    var animatableData: AnimatablePair<CGFloat,CGFloat> {
        get { AnimatablePair(contour.iconSide,contour.padding) }
        set { contour = ConcentricCapsule(iconSide:newValue.first,padding:newValue.second) }
    }
    func path(in rect: CGRect) -> Path { Path(contour.path(in:frame)) }
}

@MainActor struct ShelfTileCaption: View {
    let item: ShelfTileContent
    let size: CGSize
    var body: some View {
        Text(item.name).font(.system(size:12))
            .foregroundStyle(item.available || item.folder ? Color.primary : Color.secondary)
            .lineLimit(2).truncationMode(.tail).multilineTextAlignment(.center)
            .frame(width:size.width,height:size.height,alignment:.top)
    }
}

private struct ShelfPreviewInsertion: ViewModifier {
    let scale: CGFloat
    let offset: CGSize
    let anchor: UnitPoint
    let opacity: Double
    func body(content:Content) -> some View {
        content.scaleEffect(scale,anchor:anchor).offset(offset).opacity(opacity)
    }
    static func transition(frame:CGRect, origin:CGPoint?, size:CGSize) -> AnyTransition {
        let anchor = UnitPoint(x:frame.midX/size.width,y:frame.midY/size.height)
        return .modifier(active:Self(scale:0.55,offset:CGSize(width:(origin?.x ?? frame.midX)-frame.midX,
                                                            height:(origin?.y ?? frame.midY)-frame.midY),anchor:anchor,opacity:0),
                         identity:Self(scale:1,offset:.zero,anchor:anchor,opacity:1))
    }
}

@MainActor struct ShelfTileArtworkContent: View {
    let face: ShelfTileFace
    var dragSurrogate = false
    var includePlate = true
    var folderScale: CGFloat?
    var flyingPreviews: Set<String>?
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let geometry = face.geometry
        let plate = ShelfFolderPlateStyle(dark:scheme == .dark,opaque:opaque)
        ZStack(alignment:.topLeading) {
            if includePlate && (!face.glass || dragSurrogate) {
                let outline = ShelfTileOutline(frame:geometry.visibleArtworkFrame,contour:geometry.folderContour)
                outline
                    .fill(Color(nsColor:plate.fill))
                    .overlay(outline
                        .stroke(Color(nsColor:plate.stroke),lineWidth:ShelfFolderPlateStyle.lineWidth))
                    .opacity(face.plateVisible ? 1 : 0)
                    .animation(.timingCurve(0.2,0.8,0.2,1,duration:face.reduced ? 0.10 : 0.22),value:face.plateVisible)
            }
            ForEach(face.displayedPreviews) { preview in
                previewImage(preview)
                    .overlay {
                        if face.selected(preview) {
                            Color.black.opacity(0.16).mask { previewImage(preview) }
                        }
                    }
                    .frame(width:preview.frame.width,height:preview.frame.height)
                    .scaleEffect(face.scale(preview))
                    .offset(face.offset(preview))
                    .position(x:preview.frame.midX,y:preview.frame.midY)
                    .transaction { if face.reduced { $0.animation = nil } }
                    .opacity(preview.retiring || preview.id == face.concealedPreview || flyingPreviews?.contains(preview.id) == true ? 0 : face.item.artworkOpacity)
                    .transition(face.reduced ? .opacity : ShelfPreviewInsertion.transition(frame:preview.frame,origin:face.insertionOrigin,size:face.size))
                    .animation(.timingCurve(0.2,0.8,0.2,1,duration:face.reduced ? 0.10 : ShelfTileVisual.previewDuration),value:preview.retiring)
                    .animation(.timingCurve(0.2,0.8,0.2,1,duration:face.reduced ? 0.10 : face.selected(preview) ? 0.09 : 0.22),value:face.selected(preview))
                    .animation(.timingCurve(0.2,0.8,0.2,1,duration:face.reduced ? 0.10 : 0.22),value:face.folderTarget)
            }
        }
        .frame(width:face.size.width,height:face.size.height,alignment:.topLeading)
        .scaleEffect(folderScale ?? face.folderScale)
        .accessibilityHidden(true)
    }
    @ViewBuilder func previewImage(_ preview:ShelfPreview) -> some View {
        if preview.entrance {
            Image(systemName:"square.grid.2x2.fill").resizable().scaledToFit().foregroundStyle(Color.primary.opacity(0.7))
        } else if let image = preview.image, image !== ShelfTileContent.placeholder {
            Image(decorative:image,scale:1).resizable().scaledToFit()
        } else {
            RoundedRectangle(cornerRadius:min(preview.frame.width,preview.frame.height)*0.2).fill(Color(nsColor:.quaternaryLabelColor))
        }
    }
}

@MainActor struct ShelfTileLabelContent: View {
    let face: ShelfTileFace
    var body: some View {
        let item = face.item, size = face.size
        ZStack(alignment:.topLeading) {
            if item.presentation == .grid {
                if face.focus {
                    let contour = face.geometry.folderContour
                    ShelfTileOutline(frame:face.geometry.visibleArtworkFrame.insetBy(dx:-2,dy:-2),
                                     contour:ConcentricCapsule(iconSide:contour.iconSide,padding:contour.padding+2))
                        .stroke(Color(nsColor:.keyboardFocusIndicatorColor),lineWidth:1.5)
                }
                ShelfTileCaption(item:item,size:face.captionFrame.size)
                    .position(x:face.captionFrame.midX,y:face.captionFrame.midY)
            } else {
                let letter = item.presentation == .letterHeader || item.presentation == .letterChoice
                let choice = item.presentation == .letterChoice
                let rect = choice ? CGRect(x:8,y:(size.height-36)/2,width:size.width-16,height:36)
                    : CGRect(x:letter ? 8 : 62,y:(size.height-20)/2,width:size.width-(letter ? 16 : 100),height:20)
                if (choice || face.focus || face.pressed) && !(item.presentation == .list && face.glass) {
                    let selection = item.presentation == .list ? face.listSelectionFrame : CGRect(origin:.zero,size:size).insetBy(dx:choice ? 8 : 2,dy:choice ? 8 : 3)
                    RoundedRectangle(cornerRadius:14).fill(Color.primary.opacity(face.pressed ? 0.13 : 0.055))
                        .frame(width:selection.width,height:selection.height).position(x:selection.midX,y:selection.midY)
                }
                Text(item.name).font(.system(size:choice ? 28 : 15,weight:letter ? .medium : .regular))
                    .foregroundStyle(item.available ? (letter && !choice ? Color.secondary : Color.primary) : Color(nsColor:.tertiaryLabelColor))
                    .lineLimit(1).truncationMode(.tail)
                    .frame(width:max(0,rect.width),height:rect.height,alignment:choice ? .center : .leading)
                    .position(x:rect.midX,y:rect.midY)
            }
        }.frame(width:size.width,height:size.height,alignment:.topLeading).accessibilityHidden(true)
    }
}

@MainActor final class ShelfTileAccessibility: ObservableObject {
    struct Value: Equatable {
        var visible = false
        var enabled = false
        var selected = false
        var name = ""
        var identifier = ""
        var help = ""
    }
    @Published var value = Value()
}
@MainActor final class ShelfTileFaceState: ObservableObject {
    private lazy var glassPlate = ShelfFolderPlate(liquidGlass:true)
    private lazy var plainPlate = ShelfFolderPlate(liquidGlass:false)
    func folderPlate(liquidGlass:Bool) -> ShelfFolderPlate { liquidGlass ? glassPlate : plainPlate }
    @Published var face: ShelfTileFace?
    var faceChanged: (() -> Void)?
    private var sourceOutline: (rect:CGRect,reference:ConcentricCapsule,path:CGPath)?
    var opticalOutline: CGPath? {
        guard let face else { return nil }
        let geometry = face.geometry, rect = geometry.visibleArtworkFrame
        let reference = geometry.folderContour
        if let sourceOutline, sourceOutline.rect == rect, sourceOutline.reference == reference { return sourceOutline.path }
        let path = reference.path(in:rect)
        sourceOutline = (rect,reference,path)
        return path
    }
}
@MainActor final class ShelfPassiveTileHost<Content:View>: NSHostingView<Content> {
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
}
