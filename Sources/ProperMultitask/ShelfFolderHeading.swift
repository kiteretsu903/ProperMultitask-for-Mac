import AppKit
import SwiftUI
import TaskbarCore

@MainActor private final class ShelfFolderHeadingState: ObservableObject {
    @Published var title = ""
    @Published var editable = false
    @Published var editing = false
    @Published var draft = ""
    @Published var session = 0
    var rename: (() -> Void)?
    var changed: (() -> Void)?
    var submit: (() -> Void)?
    var cancel: (() -> Void)?
    var focus: ((Bool,Int) -> Void)?
    var composing: (() -> Bool)?
}

@MainActor private struct ShelfFolderNameInput: View {
    @ObservedObject var state: ShelfFolderHeadingState
    let session: Int
    @FocusState private var focused: Bool
    var body: some View {
        TextField(L10n.tr("Folder name"),text:Binding(get:{ state.draft },set:{
            guard state.editing, state.session == session else { return }
            state.draft = $0; state.changed?()
        }))
            .textFieldStyle(.plain).multilineTextAlignment(.leading)
            .focused($focused).focusEffectDisabled()
            .accessibilityLabel(L10n.tr("Folder name")).accessibilityIdentifier("shelf-folder-name")
            .onAppear { if state.editing, state.session == session { focused = true } }
            .onChange(of:focused) { _, value in state.focus?(value,session) }
            .onSubmit {
                if state.editing, state.session == session, state.composing?() != true { state.submit?() }
            }
            .onKeyPress(.escape) {
                guard state.editing, state.session == session, state.composing?() != true else { return .ignored }
                state.cancel?(); return .handled
            }
    }
}

@MainActor private struct ShelfFolderHeadingContent: View {
    @ObservedObject var state: ShelfFolderHeadingState
    var body: some View {
        Group {
            if state.editing {
                ShelfFolderNameInput(state:state,session:state.session).id(state.session)
            } else if state.editable {
                Button(state.title) { state.rename?() }.buttonStyle(.plain)
                    .help(L10n.tr("Rename folder")).accessibilityIdentifier("shelf-folder-title")
            } else {
                Text(state.title).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("shelf-folder-title")
            }
        }
        .font(Font(ShelfFolderHeading.font)).foregroundStyle(.primary).lineLimit(1)
        .padding(.horizontal,14).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
    }
}

@MainActor private final class ShelfFolderHeadingHost: NSHostingView<ShelfFolderHeadingContent> {
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
}

/// One product heading, including its edit state. The framework supplies the
/// text editor; public ownership and a session identify its input lifetime.
@MainActor final class ShelfFolderHeading: NSView {
    static let font = NSFont.systemFont(ofSize:28,weight:.bold)
    static let height: CGFloat = 38
    static let reservedHeight = height+16
    private let state = ShelfFolderHeadingState()
    private let host: ShelfFolderHeadingHost
    var renameRequested: (() -> Void)?
    var changed: (() -> Void)?
    var submit: (() -> Void)?
    var cancel: (() -> Void)?
    var event: ((String) -> Void)?
    var title: String { state.title }
    var editing: Bool { state.editing }
    var draft: String { activeEditor?.string ?? state.draft }
    var activeEditor: NSTextView? {
        guard editing, let editor = window?.firstResponder as? NSTextView,
              let client = editor.delegate as? NSView, client.isDescendant(of:self) else { return nil }
        return editor
    }
    override var isFlipped: Bool { true }
    init() {
        host = ShelfFolderHeadingHost(rootView:ShelfFolderHeadingContent(state:state))
        super.init(frame:.zero); wantsLayer = true; setAccessibilityElement(false)
        host.sizingOptions = []; addSubview(host)
        state.rename = { [weak self] in self?.renameRequested?() }
        state.changed = { [weak self] in self?.changed?() }
        state.submit = { [weak self] in self?.submit?() }
        state.cancel = { [weak self] in self?.cancel?() }
        state.composing = { [weak self] in self?.activeEditor?.hasMarkedText() == true }
        state.focus = { [weak self] focused, session in self?.focusChanged(focused,session:session) }
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layout() { super.layout(); host.frame = bounds }
    override func accessibilityHitTest(_ point:NSPoint) -> Any? { host.accessibilityHitTest(point) }
    func configure(title:String,editable:Bool) {
        if state.title != title { state.title = title }
        if state.editable != editable { state.editable = editable }
    }
    func beginEditing(_ name:String) {
        state.session &+= 1; state.draft = name; state.editing = true
        host.layoutSubtreeIfNeeded()
    }
    func endEditing() { state.session &+= 1; state.editing = false }
    private func focusChanged(_ focused:Bool,session:Int) {
        guard state.editing, state.session == session else { return }
        if !focused { event?("editingEnded") }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.state.editing, self.state.session == session else { return }
            if focused {
                if let editor = self.activeEditor {
                    editor.drawsBackground = false; editor.insertionPointColor = .labelColor
                    editor.selectAll(nil); self.event?("focusAccepted")
                } else { self.event?("focusRejected") }
            } else if self.activeEditor != nil {
                self.event?("retainedEditorAfterHandoff")
            } else { self.submit?() }
        }
    }
}
