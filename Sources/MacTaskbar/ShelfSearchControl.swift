import AppKit
import SwiftUI

@MainActor private final class ShelfSearchState: ObservableObject {
    @Published var text = ""
    @Published var focusRequest = 0
    @Published var revealsCaret = false
    var revealCaret: (() -> Void)?
    var focusChanged: ((Bool) -> Void)?
    var explicitFocus: (() -> Void)?
    var composing: (() -> Bool)?
    var changed: (() -> Void)?
    var clear: (() -> Void)?
    var submit: (() -> Void)?
    var escape: (() -> Void)?
    var moveDown: (() -> Void)?
}

@MainActor private struct ShelfSearchContent: View {
    @ObservedObject var state: ShelfSearchState
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing:10) {
            Image(systemName:"magnifyingglass").font(.system(size:14)).accessibilityHidden(true)
            TextField("Search",text:Binding(get:{ state.text },set:{
                if state.text != $0 { state.revealCaret?() }
                state.text = $0; state.changed?()
            }))
                .font(.system(size:13)).textFieldStyle(.plain)
                .focused($focused).focusEffectDisabled()
                .tint(state.revealsCaret ? Color.primary : .clear)
                .accessibilityIdentifier("shelf-search").accessibilityLabel("Search apps")
                .accessibilityAction { state.explicitFocus?() }
                .onSubmit { state.submit?() }
                .onKeyPress(.escape) {
                    guard state.composing?() != true else { return .ignored }
                    state.escape?(); return .handled
                }
                .onKeyPress(.downArrow) {
                    guard state.composing?() != true else { return .ignored }
                    state.moveDown?(); return .handled
                }
            if !state.text.isEmpty {
                Button {
                    state.clear?()
                } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.plain).accessibilityIdentifier("shelf-search-clear")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal,16).frame(maxWidth:.infinity,maxHeight:.infinity)
        .onChange(of:state.focusRequest, initial:true) { _, value in if value > 0 { focused = true } }
        .onChange(of:focused) { _, value in state.focusChanged?(value) }
    }
}

@MainActor private final class ShelfSearchHost: NSHostingView<ShelfSearchContent> {
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
}

/// SwiftUI authors the field and its controls; public window input integration
/// observes the active system text editor through public delegate ownership.
/// The framework retains its own field-editor class and input-method behavior.
@MainActor final class ShelfSearchControl: NSView {
    private let state = ShelfSearchState()
    private let foreground: ShelfSearchHost
    let optics = ShelfControlPlate(role:.button)
    private var opticalSourceFrame: CGRect?
    private var textObservation: NSObjectProtocol?
    private var lastPublished = ""
    private var editRevision = 0
    private var selectsOnFocus = false
    private var resignObservation: NSObjectProtocol?
    private var windowObservation: NSObjectProtocol?
    private var pendingInput: [NSEvent] = []
    private(set) var renderingMode: SurfaceRenderingMode = .normal
    var changed: ((String) -> Void)?
    var submit: (() -> Void)?
    var escape: (() -> Void)?
    var moveDown: (() -> Void)?
    var text: String {
        get { state.text }
        set {
            // SwiftUI's field editor can retain its draft while a bound value
            // changes. Apply intentional controller changes to that public
            // editor too, then invalidate any publication from the prior draft.
            if let editor = activeEditor {
                editor.unmarkText(); editor.string = newValue
                editor.setSelectedRange(NSRange(location:(newValue as NSString).length,length:0))
            }
            editRevision &+= 1; state.text = newValue; lastPublished = newValue
        }
    }
    var activeEditor: NSTextView? {
        guard let editor = window?.firstResponder as? NSTextView,
              let client = editor.delegate as? NSView, client.isDescendant(of:self) else { return nil }
        return editor
    }
    override var isFlipped: Bool { true }
    override var isHidden: Bool { didSet { if isHidden { cancelPendingInput() } } }
    init() {
        foreground = ShelfSearchHost(rootView:ShelfSearchContent(state:state))
        super.init(frame:.zero); wantsLayer = true; clipsToBounds = false
        setAccessibilityElement(false); foreground.sizingOptions = []
        state.composing = { [weak self] in self?.activeEditor?.hasMarkedText() == true }
        state.focusChanged = { [weak self] focused in
            guard let self else { return }
            if focused {
                DispatchQueue.main.async { [weak self] in self?.deliverPendingInput() }
            }
        }
        state.revealCaret = { [weak self] in self?.revealCaret() }
        addSubview(optics); addSubview(foreground)
        state.changed = { [weak self] in guard let self else { return }; self.publishEdit(self.state.text) }
        state.explicitFocus = { [weak self] in self?.focus(explicit:true) }
        state.clear = { [weak self] in
            guard let self else { return }
            self.text = ""; self.changed?(""); self.focus(explicit:true)
        }
        state.submit = { [weak self] in guard let self, self.activeEditor?.hasMarkedText() != true else { return }; self.submit?() }
        state.escape = { [weak self] in guard let self, self.activeEditor?.hasMarkedText() != true else { return }; self.escape?() }
        state.moveDown = { [weak self] in guard let self, self.activeEditor?.hasMarkedText() != true else { return }; self.moveDown?() }
        textObservation = NotificationCenter.default.addObserver(forName:NSText.didChangeNotification,object:nil,queue:.main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let editor = note.object as? NSTextView, self.activeEditor === editor else { return }
                if editor.string != self.state.text { self.revealCaret() }
                self.publishEdit(editor.string)
            }
        }
    }
    required init?(coder:NSCoder) { fatalError() }
    deinit {
        if let textObservation { NotificationCenter.default.removeObserver(textObservation) }
        if let resignObservation { NotificationCenter.default.removeObserver(resignObservation) }
        if let windowObservation { NotificationCenter.default.removeObserver(windowObservation) }
    }
    private func publishEdit(_ value:String) {
        // Input-system notifications and SwiftUI bindings share one revision.
        // A programmatic clear invalidates all publications from an earlier edit.
        editRevision &+= 1
        let revision = editRevision
        DispatchQueue.main.async { [weak self] in
            guard let self, revision == self.editRevision,
                  self.activeEditor?.hasMarkedText() != true, value != self.lastPublished else { return }
            self.state.text = value; self.lastPublished = value; self.changed?(value)
        }
    }
    func focus(explicit:Bool, initialEvent:NSEvent? = nil) {
        if let initialEvent { pendingInput.append(initialEvent) } else { pendingInput.removeAll() }
        selectsOnFocus = initialEvent == nil
        state.revealsCaret = explicit; state.focusRequest &+= 1
        foreground.layoutSubtreeIfNeeded(); deliverPendingInput()
    }
    func deliverPendingInput() {
        guard let editor = activeEditor else { return }
        updateCaret()
        if selectsOnFocus { selectsOnFocus = false; editor.selectAll(nil) }
        let events = pendingInput; pendingInput.removeAll()
        for event in events { editor.keyDown(with:event) }
    }
    func cancelPendingInput() { pendingInput.removeAll(); selectsOnFocus = false }
    func revealCaret() { state.revealsCaret = true; updateCaret() }
    private func updateCaret() {
        guard let editor = activeEditor else { return }
        let color: NSColor = state.revealsCaret ? .labelColor : .clear
        if editor.insertionPointColor != color { editor.insertionPointColor = color }
    }
    override func viewWillMove(toWindow newWindow:NSWindow?) {
        if newWindow !== window {
            pendingInput.removeAll(); selectsOnFocus = false
            if let resignObservation { NotificationCenter.default.removeObserver(resignObservation); self.resignObservation = nil }
            if let windowObservation { NotificationCenter.default.removeObserver(windowObservation); self.windowObservation = nil }
            if let newWindow {
                windowObservation = NotificationCenter.default.addObserver(forName:NSWindow.didUpdateNotification,object:newWindow,queue:.main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.updateCaret()
                    }
                }
                resignObservation = NotificationCenter.default.addObserver(forName:NSWindow.didResignKeyNotification,object:newWindow,queue:.main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.pendingInput.removeAll(); self?.selectsOnFocus = false }
                }
            }
        }
        super.viewWillMove(toWindow:newWindow)
    }
    override func accessibilityHitTest(_ point:NSPoint) -> Any? { foreground.accessibilityHitTest(point) }
    func style(_ mode:SurfaceRenderingMode) { renderingMode = mode; updateGeometry() }
    override func layout() { super.layout(); updateGeometry() }
    private func updateGeometry() {
        foreground.frame = bounds
        guard opticalSourceFrame == nil else { return }
        optics.present(CGPath(roundedRect:bounds,cornerWidth:bounds.height/2,cornerHeight:bounds.height/2,transform:nil),glass:renderingMode.resolved == .liquidGlass)
    }
    func beginOpticalPlayback() -> [ShelfControlPlate] { opticalSourceFrame = optics.faceFrame; return [optics] }
    func endOpticalPlayback() {
        guard opticalSourceFrame != nil else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        addSubview(optics,positioned:.below,relativeTo:foreground); optics.appearance = nil
        opticalSourceFrame = nil; updateGeometry(); CATransaction.commit()
    }
}
