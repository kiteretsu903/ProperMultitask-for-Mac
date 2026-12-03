import AppKit
import SwiftUI

// Feed the original icon-template contour to the native material itself. A
// rounded-rectangle radius changes these corners; an outer mask clips its rim.
struct FolderGlassShape: Shape {
    var cornerReferenceSize: CGFloat
    var leadingInset: CGFloat = 0
    func path(in rect: CGRect) -> Path {
        Path(TaskbarCapsuleContour.path(in:rect,reference:cornerReferenceSize,leadingInset:leadingInset))
    }
}

@available(macOS 26.0, *) private struct FolderGlassBody: View {
    let cornerReferenceSize: CGFloat
    let leadingInset: CGFloat
    let tint: NSColor?
    var body: some View {
        Color.clear.glassEffect(tint.map { .regular.tint(Color(nsColor:$0)) } ?? .regular,in:FolderGlassShape(cornerReferenceSize:cornerReferenceSize,leadingInset:leadingInset))
    }
}

final class FolderGlassSurface: NSView {
    private var host: NSView?
    private var currentTint: NSColor?
    private var leadingInset: CGFloat = 0
    private(set) var cornerReferenceSize: CGFloat = 0
    var usesLiquidGlass: Bool { host != nil }
    var outline: CGPath { FolderGlassShape(cornerReferenceSize:cornerReferenceSize,leadingInset:leadingInset).path(in:bounds).cgPath }
    override init(frame: NSRect) {
        super.init(frame:frame)
        clipsToBounds = false
        setAccessibilityElement(false)
    }
    func suspendGenieOptics() -> () -> Void {
        let hidden = host?.isHidden ?? true; host?.isHidden = true
        return { [weak self] in self?.host?.isHidden = hidden }
    }
    required init?(coder:NSCoder) { fatalError() }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    func configure(cornerReferenceSize reference:CGFloat, tint:NSColor? = nil, leadingInset inset:CGFloat = 0) {
        guard #available(macOS 26.0, *) else { return }
        guard host == nil || reference != cornerReferenceSize || tint != currentTint || inset != leadingInset else { return }
        cornerReferenceSize = reference; currentTint = tint; leadingInset = inset
        let body = FolderGlassBody(cornerReferenceSize:reference,leadingInset:inset,tint:tint)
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
