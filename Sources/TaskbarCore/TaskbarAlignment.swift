import Foundation

public enum TaskbarAlignment: String, CaseIterable {
    case left, center

    /// Center on the display, shifting left only when right-side utilities need room.
    public func origin(contentWidth: Double, panelWidth: Double, leading: Double, trailing: Double) -> Double {
        guard self == .center, contentWidth > 0 else { return leading }
        return max(leading,min((panelWidth-contentWidth)/2,panelWidth-trailing-contentWidth))
    }
}
