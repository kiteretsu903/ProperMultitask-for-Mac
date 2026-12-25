import AppKit
import SwiftUI
import TaskbarCore

/// One stable SwiftUI footer. Geometry and CA placement belong to the canvas;
/// the presentation is the sole source of visible page IDs and button semantics.
@MainActor final class ShelfPageIndicatorsState: ObservableObject {
    struct Presentation: Equatable {
        var pages = 1
        var target = 0
        var settled = 0
        var itemWidth: CGFloat = 18
        var height: CGFloat = 24
        var visiblePages: [Int] {
            guard pages > 1 else { return [] }
            let count = min(15,pages)
            let first = max(0,min(pages-count,target-count/2))
            return Array(first..<(first+count))
        }
    }
    @Published private(set) var presentation = Presentation()
    var navigate: ((Int) -> Void)?
    func update(_ value: Presentation) {
        guard presentation != value else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { presentation = value }
    }
    func choose(_ page: Int) {
        // A queued accessibility action may belong to a removed search/page set.
        guard presentation.pages > 1, presentation.visiblePages.contains(page) else { return }
        navigate?(page)
    }
}

private struct ShelfPageIndicatorStyle: ButtonStyle {
    let current: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(current ? 0.72 : configuration.isPressed ? 0.45 : 0.22)
    }
}

@MainActor private struct ShelfPageIndicatorContent: View {
    @ObservedObject var state: ShelfPageIndicatorsState
    @FocusState private var focusedPage: Int?
    var body: some View {
        let value = state.presentation
        HStack(spacing:0) {
            ForEach(value.visiblePages,id:\.self) { page in
                Button { state.choose(page) } label: {
                    Circle().fill(.primary).frame(width:6,height:6)
                        .frame(width:value.itemWidth,height:value.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ShelfPageIndicatorStyle(current:page == value.target))
                .focused($focusedPage,equals:page)
                .focusEffectDisabled()
                .overlay {
                    if focusedPage == page {
                        Ellipse().stroke(Color(nsColor:.keyboardFocusIndicatorColor),lineWidth:1)
                            .frame(width:max(0,value.itemWidth-4),height:max(0,value.height-10))
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityIdentifier("shelf-page-\(page)")
                .accessibilityLabel(L10n.fmt("Page %lld of %lld", page+1, value.pages))
                .accessibilityValue(page == value.settled ? L10n.tr("Current page") : "")
                .accessibilityAddTraits(page == value.settled ? .isSelected : [])
            }
        }
        .frame(width:CGFloat(value.visiblePages.count)*value.itemWidth,height:value.height)
    }
}

@MainActor private final class ShelfPageIndicatorHost: NSHostingView<ShelfPageIndicatorContent> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor final class ShelfPageIndicators: NSView {
    let state = ShelfPageIndicatorsState()
    private let host: ShelfPageIndicatorHost
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    init() {
        host = ShelfPageIndicatorHost(rootView:ShelfPageIndicatorContent(state:state))
        super.init(frame:.zero)
        wantsLayer = true
        host.sizingOptions = []; host.autoresizingMask = [.width,.height]
        addSubview(host); setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    func present(pages: Int, target: Int, settled: Int, frame: CGRect) {
        // An empty footer has no buttons, focus targets or hit area. Hiding a
        // live hosting view here adds synchronous work to the closing frame.
        let visibleFrame: CGRect = pages > 1 ? frame : .zero
        if self.frame != visibleFrame { self.frame = visibleFrame; host.frame = bounds }
        state.update(.init(pages:pages,target:target,settled:settled,
                           itemWidth:frame.width/CGFloat(min(15,pages)),height:frame.height))
    }
}
