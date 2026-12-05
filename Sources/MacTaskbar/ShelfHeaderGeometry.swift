import Foundation

/// Shared layout: optical outsets are not part of control or glyph rectangles.
struct ShelfHeaderGeometry {
    let search: CGRect
    let settings: CGRect
    let modes: CGRect
    let density: CGRect
    let categories: CGRect
    let alphabet: CGRect

    init(width: CGFloat, contentInset: CGFloat, glass: Bool, searching: Bool) {
        let y: CGFloat = 28, height: CGFloat = 36
        let right = width-contentInset
        let minModeWidth: CGFloat = glass ? 236 : 210
        let modeWidth = min(300,max(minModeWidth,(right-contentInset)*0.36))
        modes = CGRect(x:right-modeWidth,y:y,width:modeWidth,height:height)
        let auxiliarySize: CGFloat = glass ? height : 28
        let auxiliaryY = y+(height-auxiliarySize)/2
        density = CGRect(x:modes.minX-auxiliarySize-10,y:auxiliaryY,width:auxiliarySize,height:auxiliarySize)
        categories = CGRect(x:density.minX-auxiliarySize-8,y:auxiliaryY,width:auxiliarySize,height:auxiliarySize)
        alphabet = CGRect(x:modes.minX-66,y:auxiliaryY,width:54,height:auxiliarySize)
        // Reserve auxiliary space even when its controls are hidden.
        let controlsLeft = min(alphabet.minX,categories.minX)
        let searchWidth = searching ? max(80,right-contentInset-auxiliarySize-10) : min(320,max(80,controlsLeft-contentInset-auxiliarySize-22))
        search = CGRect(x:contentInset,y:y,width:searchWidth,height:height)
        settings = CGRect(x:search.maxX+10,y:auxiliaryY,width:auxiliarySize,height:auxiliarySize)
    }

    func mode(at index: Int) -> CGRect {
        let width = (modes.width-8)/3
        return CGRect(x:modes.minX+4+CGFloat(index)*width,y:modes.minY+4,width:width,height:modes.height-8)
    }
}
