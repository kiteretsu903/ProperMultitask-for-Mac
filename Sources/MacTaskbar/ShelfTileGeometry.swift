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
    var artworkFrame: NSRect {
        if content?.category == true {
            let span = CGFloat(content?.size.squareColumnSpan ?? 1)
            var size = bounds.size
            size.width /= span
            var frame = Self.gridArtworkFrame(size,category:true)
            if span > 1 { frame.size.width += size.width*(span-1) }
            return frame
        }
        let app = appArtworkFrame
        guard content?.folder == true else { return app }
        // Match the workspace icon's opaque body, then extend straight edges
        // by one cell pitch for a 2 × 2 folder.
        var body = ShelfIconGeometry.body(in:app)
        let size = content!.size.footprint
        body.size.width += cellSize.width*CGFloat(size.columns-1)
        body.size.height += cellSize.height*CGFloat(size.rows-1)
        return body
    }
    var visibleArtworkFrame: NSRect {
        content?.folder == true ? artworkFrame : ShelfIconGeometry.body(in:artworkFrame)
    }
    var labelY: CGFloat { content?.category == true ? artworkFrame.maxY+6 : appArtworkFrame.maxY+4+cellSize.height*CGFloat((content?.folder == true ? content!.size.footprint.rows : 1)-1) }
    func previewFrame(_ index: Int) -> NSRect {
        let art = artworkFrame
        let small = content?.size == .small
        let previewCount = max(content?.previewIDs.count ?? 0,content?.artwork.count ?? 0)
        let dimension = small && previewCount > 1 ? min(3,Int(ceil(sqrt(Double(previewCount))))) : 3
        let columns = small ? dimension : (content?.size.previewColumns ?? 2)
        let rows = small ? dimension : (content?.size.previewRows ?? 2)
        let span = content?.size.squareColumnSpan ?? 1
        let wide = span > 1
        // Match a nine-grid card's icon size, vertical rhythm and outer inset.
        // The added width spreads six or nine columns without scaling their artwork.
        let referenceWidth = wide ? art.width-bounds.width*CGFloat(span-1)/CGFloat(span) : art.width
        let referenceColumns = wide ? 3 : columns
        let inset = small ? min(art.width,art.height)*0.15 : folderCornerReferenceSize*0.18
        let gap = min(referenceWidth,art.height)*(small ? 0.07 : 0.055)
        let width = (referenceWidth-2*inset-CGFloat(referenceColumns-1)*gap)/CGFloat(referenceColumns)
        let height = (art.height-2*inset-CGFloat(rows-1)*gap)/CGFloat(rows)
        let side = min(width,height)
        let left = inset+(width-side)/2
        let x = wide
            ? art.minX+left+CGFloat(index%columns)*(art.width-2*left-side)/CGFloat(columns-1)
            : art.minX+left+CGFloat(index%columns)*(width+gap)
        return NSRect(x:x,y:art.minY+inset+CGFloat(index/columns)*(height+gap)+(height-side)/2,width:side,height:side)
    }

    func entrancePreviewFrame(_ index: Int) -> NSRect {
        let more = previewFrame((content?.size.previewCapacity ?? 4)-1)
        let gap = more.width*0.08, side = (more.width-gap)/2
        return NSRect(x:more.minX+CGFloat(index%2)*(side+gap),y:more.minY+CGFloat(index/2)*(side+gap),width:side,height:side)
    }
    /// Corner scale follows one app body, independently of the folder footprint.
    static func folderCornerReferenceSize(artworkWidth: CGFloat, size: ShelfFolderSize) -> CGFloat {
        artworkWidth*ShelfIconGeometry.bodyFraction*(size == .small ? 1 : 1.1)
    }
    var folderCornerReferenceSize: CGFloat {
        Self.folderCornerReferenceSize(artworkWidth:appArtworkFrame.width,size:content?.size ?? .small)
    }
}
