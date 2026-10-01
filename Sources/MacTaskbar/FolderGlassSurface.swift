import AppKit
import SwiftUI

// Feed the original icon-template contour to the native material itself. A
// rounded-rectangle radius changes these corners; an outer mask clips its rim.
struct FolderGlassShape: Shape {
    var cornerReferenceSize: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(TemplateCapsule.path(in:rect,cornerReferenceSize:cornerReferenceSize))
    }
}

@available(macOS 26.0, *) private struct FolderGlassBody: View {
    let cornerReferenceSize: CGFloat
    var body: some View {
        Color.clear.glassEffect(.regular,in:FolderGlassShape(cornerReferenceSize:cornerReferenceSize))
    }
}

final class FolderGlassSurface: NSView {
    private var host: NSView?
    private(set) var cornerReferenceSize: CGFloat = 0
    var usesLiquidGlass: Bool { host != nil }
    var outline: CGPath { FolderGlassShape(cornerReferenceSize:cornerReferenceSize).path(in:bounds).cgPath }
    override init(frame: NSRect) {
        super.init(frame:frame)
        clipsToBounds = false
        setAccessibilityElement(false)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    func configure(cornerReferenceSize reference:CGFloat) {
        guard #available(macOS 26.0, *) else { return }
        guard host == nil || reference != cornerReferenceSize else { return }
        cornerReferenceSize = reference
        let body = FolderGlassBody(cornerReferenceSize:reference)
        if let host = host as? NSHostingView<FolderGlassBody> {
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) { host.rootView = body }
        } else {
            let hosting = NSHostingView(rootView:body)
            hosting.sizingOptions = []
            hosting.frame = bounds; hosting.autoresizingMask = [.width,.height]
            hosting.clipsToBounds = false
            hosting.setAccessibilityElement(false)
            addSubview(hosting); host = hosting
        }
    }
}
