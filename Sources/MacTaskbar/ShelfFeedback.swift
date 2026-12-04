import AppKit
import SwiftUI

@MainActor final class ShelfStatusState: ObservableObject {
    struct Presentation: Equatable {
        var message: String?
        var retryable = false
        var messageFrame = CGRect.zero
        var retryFrame = CGRect.zero
    }
    @Published private(set) var presentation = Presentation()
    var retry: (() -> Void)?
    func update(_ value: Presentation) {
        guard presentation != value else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { presentation = value }
    }
    func retrySave() {
        guard presentation.retryable else { return }
        retry?()
    }
}

@MainActor private struct ShelfStatusContent: View {
    @ObservedObject var state: ShelfStatusState
    var body: some View {
        let value = state.presentation
        ZStack(alignment:.topLeading) {
            if let message = value.message {
                Text(message).font(.system(size:11)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(width:value.messageFrame.width,height:value.messageFrame.height,alignment:.leading)
                    .help(message).accessibilityIdentifier("shelf-status-message")
                    .offset(x:value.messageFrame.minX,y:value.messageFrame.minY)
            }
            if value.retryable {
                Button("Retry") { state.retrySave() }.buttonStyle(.bordered).controlSize(.small)
                    .frame(width:value.retryFrame.width,height:value.retryFrame.height)
                    .accessibilityIdentifier("shelf-status-retry")
                    .offset(x:value.retryFrame.minX,y:value.retryFrame.minY)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }
}

@MainActor private final class ShelfStatusHost: NSHostingView<ShelfStatusContent> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A stable public layer owner; SwiftUI authors the status and retry control.
@MainActor final class ShelfStatus: NSView {
    let state = ShelfStatusState()
    private let host: ShelfStatusHost
    override var isFlipped: Bool { true }
    var message: String? { state.presentation.message }
    var retryable: Bool { state.presentation.retryable }
    var messageFrame: CGRect { state.presentation.messageFrame.offsetBy(dx:frame.minX,dy:frame.minY) }
    var retryFrame: CGRect { state.presentation.retryFrame.offsetBy(dx:frame.minX,dy:frame.minY) }
    init() {
        host = ShelfStatusHost(rootView:ShelfStatusContent(state:state))
        super.init(frame:.zero)
        wantsLayer = true; isHidden = true; setAccessibilityElement(false)
        host.sizingOptions = []; host.autoresizingMask = [.width,.height]; addSubview(host)
    }
    required init?(coder:NSCoder) { fatalError() }
    func present(message: String?, retryable: Bool, messageFrame: CGRect, retryFrame: CGRect) {
        let area = messageFrame.union(retryFrame)
        frame = area; host.frame = bounds; isHidden = message == nil && !retryable
        state.update(.init(message:message,retryable:retryable,
                           messageFrame:messageFrame.offsetBy(dx:-area.minX,dy:-area.minY),
                           retryFrame:retryFrame.offsetBy(dx:-area.minX,dy:-area.minY)))
    }
}

@MainActor private final class ShelfEmptyState: ObservableObject {
    @Published var text = "Loading applications…"
}
@MainActor private struct ShelfEmptyContent: View {
    @ObservedObject var state: ShelfEmptyState
    var body: some View {
        Text(state.text).font(.system(size:13)).foregroundStyle(.secondary)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .accessibilityIdentifier("shelf-empty-message")
    }
}
/// Canvas places empty-result feedback separately from status and the content viewport.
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
