import AppKit
import SwiftUI
import TaskbarCore

@MainActor private final class ShelfEmptyState: ObservableObject {
    @Published var text = L10n.tr("Loading applications…")
}
@MainActor private struct ShelfEmptyContent: View {
    @ObservedObject var state: ShelfEmptyState
    var body: some View {
        Text(state.text).font(.system(size:13)).foregroundStyle(.secondary)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .accessibilityIdentifier("shelf-empty-message")
    }
}
/// Canvas places empty-result feedback separately from the content viewport.
@MainActor final class ShelfEmptyMessage: NSView {
    private let state = ShelfEmptyState()
    private let host: NSHostingView<ShelfEmptyContent>
    override var isFlipped: Bool { true }
    var text: String {
        get { state.text }
        set {
            guard state.text != newValue else { return }
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) { state.text = newValue }
        }
    }
    override init(frame:NSRect) {
        host = NSHostingView(rootView:ShelfEmptyContent(state:state))
        super.init(frame:frame)
        wantsLayer = true; setAccessibilityElement(false)
        host.sizingOptions = []; host.frame = bounds; host.autoresizingMask = [.width,.height]; addSubview(host)
    }
    required init?(coder:NSCoder) { fatalError() }
}
