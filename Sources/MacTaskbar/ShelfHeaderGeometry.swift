import Foundation

/// Shared layout: optical outsets are not part of control or glyph rectangles.
struct ShelfHeaderGeometry {
    let search: CGRect
    let settings: CGRect
    let actionCenter: CGRect
    let modes: CGRect
    let density: CGRect
    let categories: CGRect

    init(width: CGFloat, contentInset: CGFloat, glass: Bool, searching: Bool, actionCenterVisible: Bool = false) {
        let y: CGFloat = 28, height: CGFloat = 36
        let right = width-contentInset
        let minModeWidth: CGFloat = glass ? 236 : 210
        let modeWidth = min(300,max(minModeWidth,(right-contentInset)*0.36))
        modes = CGRect(x:right-modeWidth,y:y,width:modeWidth,height:height)
        let auxiliarySize: CGFloat = height
        let auxiliaryY = y+(height-auxiliarySize)/2
        density = CGRect(x:modes.minX-auxiliarySize-10,y:auxiliaryY,width:auxiliarySize,height:auxiliarySize)
        categories = CGRect(x:density.minX-auxiliarySize-8,y:auxiliaryY,width:auxiliarySize,height:auxiliarySize)
        // Reserve auxiliary space even when its controls are hidden.
        let controlsLeft = categories.minX
        let actionCenterReserve: CGFloat = actionCenterVisible ? auxiliarySize + 8 : 0
        let searchWidth = searching ? max(80,right-contentInset-auxiliarySize-10) : min(320,max(80,controlsLeft-contentInset-auxiliarySize-22-actionCenterReserve))
        search = CGRect(x:contentInset,y:y,width:searchWidth,height:height)
        settings = CGRect(x:search.maxX+10,y:auxiliaryY,width:auxiliarySize,height:auxiliarySize)
        actionCenter = CGRect(x:settings.maxX+8,y:auxiliaryY,width:auxiliarySize,height:auxiliarySize)
    }

    static let controlRadius: CGFloat = 7
    static let segmentRadius: CGFloat = 5
    static let modeSegmentSpacing: CGFloat = 4
    static func modeSegmentInset(normal: Bool) -> CGFloat { normal ? 3 : 4 }

    static func modeSegmentWidth(for totalWidth: CGFloat, normal: Bool) -> CGFloat {
        let inset = modeSegmentInset(normal:normal)
        return max(0,(totalWidth-inset*2-modeSegmentSpacing*2)/3)
    }

    static func modeSegmentFrame(in size: CGSize, at index: Int, normal: Bool) -> CGRect {
        let inset = modeSegmentInset(normal:normal)
        let width = modeSegmentWidth(for:size.width,normal:normal)
        return CGRect(x:inset+CGFloat(index)*(width+modeSegmentSpacing),y:inset,width:width,height:max(0,size.height-inset*2))
    }
}
