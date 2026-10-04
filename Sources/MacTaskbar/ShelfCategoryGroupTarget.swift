import AppKit
import SwiftUI

@MainActor struct ShelfCategoryGroupTarget: NSViewRepresentable {
    let name: String
    let count: String
    let identifier: String
    let available: Bool
    let enabled: Bool
    let drag: ShelfCategoryManagerDrag
    let select: () -> Void
    let receive: (Data) -> Bool
    let hover: (Bool) -> Void
    func makeNSView(context: Context) -> ShelfCategoryDropButton { ShelfCategoryDropButton() }
    func updateNSView(_ button: ShelfCategoryDropButton, context: Context) {
        button.name.stringValue = name; button.count.stringValue = count; button.toolTip = name
        button.isEnabled = enabled
        button.setAccessibilityIdentifier(identifier); button.setAccessibilityLabel(name)
        button.available = available; button.drag = drag; button.select = select
        button.receive = receive; button.hover = hover
    }
}

@MainActor final class ShelfCategoryDropButton: NSButton {
    let name = NSTextField(labelWithString:"")
    let count = NSTextField(labelWithString:"")
    var available = false
    weak var drag: ShelfCategoryManagerDrag?
    var select: (() -> Void)?
    var receive: ((Data) -> Bool)?
    var hover: ((Bool) -> Void)?
    override init(frame: NSRect) {
        super.init(frame:frame)
        isBordered = false; alignment = .left; font = .systemFont(ofSize:13)
        title = ""
        setButtonType(.momentaryChange); target = self; action = #selector(pressed)
        (cell as? NSButtonCell)?.highlightsBy = []
        count.font = .monospacedDigitSystemFont(ofSize:12,weight:.regular)
        count.textColor = .secondaryLabelColor; count.alignment = .right
        name.font = .systemFont(ofSize:13); name.lineBreakMode = .byTruncatingTail
        addSubview(name); addSubview(count); registerForDraggedTypes([.init(ShelfCategoryManagerDrag.type)])
    }
    convenience init() { self.init(frame:.zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point,from:superview)) ? self : nil }
    override func layout() {
        super.layout(); count.frame = NSRect(x:max(0,bounds.width-55),y:(bounds.height-18)/2,width:55,height:18)
        name.frame = NSRect(x:0,y:(bounds.height-20)/2,width:max(0,bounds.width-63),height:20)
    }
    @objc private func pressed() { if isEnabled { select?() } }
    private func valid(_ sender: NSDraggingInfo) -> Bool {
        available && sender.draggingSourceOperationMask.contains(.move) &&
            drag?.validates(sender.draggingPasteboard.data(forType:.init(ShelfCategoryManagerDrag.type))) == true
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let allowed = valid(sender); hover?(allowed); return allowed ? .move : []
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let allowed = valid(sender); hover?(allowed); return allowed ? .move : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { hover?(false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { valid(sender) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hover?(false)
        guard valid(sender), let data = sender.draggingPasteboard.data(forType:.init(ShelfCategoryManagerDrag.type)) else { return false }
        return receive?(data) ?? false
    }
}
