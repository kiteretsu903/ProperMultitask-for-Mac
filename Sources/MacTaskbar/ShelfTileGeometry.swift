import AppKit
import TaskbarCore

/// Product-space geometry, independent of the native or SwiftUI renderer.
/// Shadow outsets never take part in layout or hit coordinates.
@MainActor struct ShelfTileGeometry {
    let content: ShelfTileContent?
    let bounds: CGRect
    var cellSize: NSSize {
        let size = content?.folder == true ? content!.size.footprint : .unit
        return NSSize(width:bounds.width/CGFloat(size.columns),height:bounds.height/CGFloat(size.rows))
    }
    var appArtworkFrame: NSRect {
        if content?.presentation == .list { return NSRect(x:8,y:(bounds.height-40)/2,width:40,height:40) }
        return Self.gridArtworkFrame(cellSize,category:false)
    }
    static func gridArtworkFrame(_ size:NSSize,category:Bool) -> NSRect {
        let side = category ? max(1,min(size.width-24,size.height-32)) : max(1,min(94,size.width-12,size.height-28))
        return NSRect(x:(size.width-side)/2,y:category ? 4 : 5,width:side,height:side)
    }
    private static let smallFolderOpticalOutset: CGFloat = 0.019
    private static func folderFrame(cell: CGSize, size: ShelfFolderSize, category: Bool) -> CGRect {
        let span = CGFloat(size.squareColumnSpan)
        if category {
            let card = CGSize(width:cell.width*2,height:cell.height*2)
            var frame = gridArtworkFrame(card,category:true)
            frame.size.width += card.width*(span-1)
            return frame
        }
        let appBody = ShelfIconGeometry.body(in:gridArtworkFrame(cell,category:false))
        if size == .small {
            let outset = appBody.width*smallFolderOpticalOutset
            return appBody.insetBy(dx:-outset,dy:-outset)
        }
        let bandHeight = appBody.height+cell.height
        let side = min(appBody.width+cell.width,bandHeight)
        let x = (cell.width*2-side)/2
        let y = appBody.minY+(bandHeight-side)/2
        return CGRect(x:x,y:y,width:side+cell.width*2*(span-1),height:side)
    }
    var artworkFrame: NSRect {
        guard let content, content.folder else { return appArtworkFrame }
        if content.presentation == .list { return ShelfIconGeometry.body(in:appArtworkFrame) }
        return Self.folderFrame(cell:cellSize,size:content.size,category:content.category)
    }
    var visibleArtworkFrame: NSRect {
        content?.folder == true ? artworkFrame : ShelfIconGeometry.body(in:artworkFrame)
    }
    var labelY: CGFloat { content?.category == true ? artworkFrame.maxY+6 : appArtworkFrame.maxY+4+cellSize.height*CGFloat((content?.folder == true ? content!.size.footprint.rows : 1)-1) }
    nonisolated static func previewColumns(size:ShelfFolderSize,count:Int) -> Int {
        if size == .small && count > 1 { return min(3,Int(ceil(sqrt(Double(count))))) }
        return size.previewColumns
    }
    func previewFrame(_ index: Int) -> NSRect {
        let art = artworkFrame
        let small = content?.size == .small
        let stride = content?.previewRowWidth ?? Self.previewColumns(size:content?.size ?? .four,count:content?.previewIDs.count ?? 0)
        let columns = max(2,stride)
        let rows = small ? columns : (content?.size.previewRows ?? 2)
        let side: CGFloat
        let inset: CGFloat
        if small {
            let length = min(art.width,art.height)
            inset = length*0.15
            side = (length-2*inset-CGFloat(columns-1)*length*0.07)/CGFloat(columns)
        } else {
            let contour = folderContour
            inset = contour.padding
            side = contour.iconSide
        }
        // Leave equal margins on all four edges. Extra width belongs between columns.
        let dx = (art.width-2*inset-side)/CGFloat(columns-1)
        let dy = (art.height-2*inset-side)/CGFloat(rows-1)
        // On narrow screens the expanded grid may have fewer columns than
        // the card. The overflow entrance stays in the card's last corner.
        let corner = index == (content?.size.previewCapacity ?? 0)-1
        let index = corner ? stride*rows-1 : index
        return NSRect(x:art.minX+inset+CGFloat(index%stride)*dx,
                      y:art.minY+inset+CGFloat(index/stride)*dy,width:side,height:side)
    }

    func entrancePreviewFrame(_ index: Int) -> NSRect {
        let more = previewFrame((content?.size.previewCapacity ?? 4)-1)
        let gap = more.width*0.08, side = (more.width-gap)/2
        return NSRect(x:more.minX+CGFloat(index%2)*(side+gap),y:more.minY+CGFloat(index/2)*(side+gap),width:side,height:side)
    }
    static func folderContour(cell: CGSize, size: ShelfFolderSize, category: Bool) -> ConcentricCapsule {
        guard size != .small else {
            return ConcentricCapsule(iconSide:folderFrame(cell:cell,size:.small,category:category).width,padding:0)
        }
        let appSide = ShelfIconGeometry.body(in:gridArtworkFrame(cell,category:false)).width
        // Wide cards repeat the nine-grid pitch without growing their corner icons.
        let unit = folderFrame(cell:cell,size:size == .four ? .four : .nine,category:category)
        let length = min(unit.width,unit.height)
        let inset = min(appSide*0.18,length*0.15)
        let rows = CGFloat(size.previewRows)
        let side = (length-2*inset-(rows-1)*length*0.055)/rows
        return ConcentricCapsule(iconSide:side,padding:inset)
    }
    var folderContour: ConcentricCapsule {
        guard let content, content.folder, content.size != .small else {
            return ConcentricCapsule(iconSide:visibleArtworkFrame.width,padding:0)
        }
        return Self.folderContour(cell:cellSize,size:content.size,category:content.category)
    }
}
