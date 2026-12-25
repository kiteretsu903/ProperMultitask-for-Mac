import AppKit
import TaskbarCore

enum ShelfGestureDisplay: String, CaseIterable {
    case pointer, main

    var title: String {
        switch self {
        case .pointer: return L10n.tr("Pointer’s display")
        case .main: return L10n.tr("Main display")
        }
    }

    /// Pointer and frames must all use AppKit's bottom-left screen coordinates.
    /// CGDisplayBounds is top-left based and cannot be compared to mouseLocation.
    func displayID(pointer: NSPoint, mainDisplayID: UInt32, frames: [(id: UInt32, frame: NSRect)]) -> UInt32? {
        if self == .pointer, let match = frames.first(where:{ NSMouseInRect(pointer,$0.frame,false) }) { return match.id }
        return frames.first(where:{ $0.id == mainDisplayID })?.id ?? frames.first?.id
    }
}

extension Settings {
    var shelfGestureDisplay: ShelfGestureDisplay {
        get { defaults.string(forKey:"shelfGestureDisplay").flatMap(ShelfGestureDisplay.init(rawValue:)) ?? .pointer }
        set { defaults.set(newValue.rawValue,forKey:"shelfGestureDisplay"); changed?() }
    }
}
