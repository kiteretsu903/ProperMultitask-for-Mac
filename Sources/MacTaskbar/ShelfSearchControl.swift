import AppKit
import SwiftUI
import TaskbarCore

@MainActor private final class ShelfSearchState: ObservableObject {
    @Published var text = ""
    @Published var focusRequest = 0
    @Published var revealsCaret = false
    @Published var controlStyle = ShelfControlStyle.normal
    var revealCaret: (() -> Void)?
    var focusChanged: ((Bool) -> Void)?
    var composing: (() -> Bool)?
    var editorHasText: (() -> Bool)?
    var changed: (() -> Void)?
    var clear: (() -> Void)?
    var submit: (() -> Void)?
    var escape: (() -> Void)?
    var moveDown: (() -> Void)?
    var stepPage: ((Int) -> Void)?
}

@MainActor private struct ShelfSearchContent: View {
    @ObservedObject var state: ShelfSearchState
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var body: some View {
        HStack(spacing:10) {
            Image(systemName:"magnifyingglass").font(.system(size:14)).accessibilityHidden(true)
            TextField(L10n.tr("Search"),text:Binding(get:{ state.text },set:{
                if state.text != $0 { state.revealCaret?() }
                state.text = $0; state.changed?()
            }))
                .font(.system(size:13)).textFieldStyle(.plain)
                .autocorrectionDisabled(true).textContentType(nil)
                .focused($focused).focusEffectDisabled()
                .tint(state.revealsCaret ? Color.primary : .clear)
                .accessibilityIdentifier("shelf-search").accessibilityLabel(L10n.tr("Search apps"))
                .accessibilityAddTraits(.isSearchField)
                .onSubmit { state.submit?() }
                .onKeyPress(.escape) {
                    guard state.composing?() != true else { return .ignored }
                    state.escape?(); return .handled
                }
                .onKeyPress(.downArrow) {
                    guard state.composing?() != true else { return .ignored }
                    state.moveDown?(); return .handled
                }
                .onKeyPress(keys:[.leftArrow,.rightArrow,.pageUp,.pageDown],phases:[.down,.repeat]) { press in
                    guard state.text.isEmpty, state.composing?() != true, state.editorHasText?() != true else { return .ignored }
                    let modifiers = press.modifiers.intersection([.command,.control,.option,.shift])
                    switch press.key {
                    case .leftArrow where modifiers.isEmpty || modifiers == .command:
                        state.stepPage?(-1); return .handled
                    case .rightArrow where modifiers.isEmpty || modifiers == .command:
                        state.stepPage?(1); return .handled
                    case .pageUp where modifiers.isEmpty:
                        state.stepPage?(-1); return .handled
                    case .pageDown where modifiers.isEmpty:
                        state.stepPage?(1); return .handled
                    default:
                        return .ignored
                    }
                }
            if !state.text.isEmpty {
                Button {
                    state.clear?()
                } label: {
                    Image(systemName:"xmark.circle.fill")
                        .font(.system(size:13))
                        .foregroundStyle(.secondary)
                        .frame(width:24,height:24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain).accessibilityIdentifier("shelf-search-clear")
                .accessibilityLabel(L10n.tr("Clear search"))
            }
        }
        .padding(.leading,16).padding(.trailing,state.text.isEmpty ? 16 : 6).frame(maxWidth:.infinity,maxHeight:.infinity)
        .background {
            if state.controlStyle == .normal && focused && state.revealsCaret {
                let shape = RoundedRectangle(cornerRadius:ShelfHeaderGeometry.controlRadius,style:.continuous)
                Group {
                    if contrast == .increased {
                        shape.stroke(Color.primary,lineWidth:2)
                    } else if opaque && colorScheme == .light {
                        shape.stroke(Color.primary.opacity(0.55),lineWidth:1)
                    }
                }
                .allowsHitTesting(false)
            }
        }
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
    private let searchHoverLayer = CALayer()
    private let clearHoverLayer = CALayer()
    private var hoverTrackingArea: NSTrackingArea?
    private var cursorTrackingArea: NSTrackingArea?
    private var pointerInside = false
    private var pointerOverClear = false
    private var lastCursorPoint: CGPoint?
    private var textObservation: NSObjectProtocol?
    private var lastPublished = ""
    private var editRevision = 0
    private var selectsOnFocus = false
    private var resignObservation: NSObjectProtocol?
    private var windowObservation: NSObjectProtocol?
    private var pendingInput: [NSEvent] = []
    var controlStyle: ShelfControlStyle {
        get { state.controlStyle }
        set {
            guard state.controlStyle != newValue else { return }
            state.controlStyle = newValue
            updateGeometry()
        }
    }
    private var cornerRadius: CGFloat {
        controlStyle == .normal ? ShelfHeaderGeometry.controlRadius : bounds.height/2
    }
    private(set) var motionSuppressed = false
    var changed: ((String) -> Void)?
    var submit: (() -> Void)?
    var escape: (() -> Void)?
    var moveDown: (() -> Void)?
    var stepPage: ((Int) -> Void)?
    var didFocus: (() -> Void)?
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
            let wasEmpty = state.text.isEmpty
            editRevision &+= 1; state.text = newValue; lastPublished = newValue
            if wasEmpty != newValue.isEmpty {
                if !newValue.isEmpty { refreshHoverAppearance() }
                window?.invalidateCursorRects(for:self)
            }
            if newValue.isEmpty { clearHoverChanged() }
        }
    }
    var clearButtonFrame: CGRect {
        guard !state.text.isEmpty, bounds.width >= 30, bounds.height >= 24 else { return .zero }
        return CGRect(x:bounds.width-30,y:(bounds.height-24)/2,width:24,height:24)
    }
    func desiredCursor(at localPoint: CGPoint) -> NSCursor {
        guard !isHidden, !motionSuppressed, bounds.contains(localPoint) else { return .arrow }
        if !state.text.isEmpty, clearButtonFrame.contains(localPoint) { return .arrow }
        return .iBeam
    }
    var activeEditor: NSTextView? {
        guard let editor = window?.firstResponder as? NSTextView,
              let client = editor.delegate as? NSView, client.isDescendant(of:self) else { return nil }
        return editor
    }
    override var isFlipped: Bool { true }
    override var isHidden: Bool {
        didSet {
            if isHidden {
                cancelPendingInput()
                clearPointerFeedback(animated:false)
                window?.invalidateCursorRects(for:self)
            } else {
                window?.invalidateCursorRects(for:self)
            }
        }
    }
    init() {
        foreground = ShelfSearchHost(rootView:ShelfSearchContent(state:state))
        super.init(frame:.zero); wantsLayer = true; clipsToBounds = false
        setAccessibilityElement(false)
        foreground.sizingOptions = []; foreground.wantsLayer = true; foreground.clipsToBounds = false
        searchHoverLayer.cornerCurve = .continuous; searchHoverLayer.opacity = 0; searchHoverLayer.zPosition = 5
        clearHoverLayer.cornerCurve = .continuous; clearHoverLayer.opacity = 0; clearHoverLayer.zPosition = 6
        state.composing = { [weak self] in self?.activeEditor?.hasMarkedText() == true }
        state.editorHasText = { [weak self] in self?.activeEditor?.string.isEmpty == false }
        state.focusChanged = { [weak self] focused in
            guard let self else { return }
            if focused {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if self.activeEditor != nil { self.didFocus?() }
                    self.deliverPendingInput()
                }
            }
        }
        state.revealCaret = { [weak self] in self?.revealCaret() }
        addSubview(optics); addSubview(foreground)
        layer?.addSublayer(searchHoverLayer)
        layer?.addSublayer(clearHoverLayer)
        state.changed = { [weak self] in guard let self else { return }; self.publishEdit(self.state.text) }
        state.clear = { [weak self] in
            guard let self else { return }
            self.text = ""; self.changed?(""); self.focus(explicit:true)
        }
        state.submit = { [weak self] in guard let self, self.activeEditor?.hasMarkedText() != true else { return }; self.submit?() }
        state.escape = { [weak self] in self?.escape?() }
        state.moveDown = { [weak self] in self?.moveDown?() }
        state.stepPage = { [weak self] in self?.stepPage?($0) }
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
            let wasEmpty = self.state.text.isEmpty
            self.state.text = value; self.lastPublished = value; self.changed?(value)
            if wasEmpty != value.isEmpty {
                if !value.isEmpty { self.refreshHoverAppearance() }
                self.window?.invalidateCursorRects(for:self)
            }
            if value.isEmpty { self.clearHoverChanged() }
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
            if newWindow == nil { clearPointerFeedback(animated:false) }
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
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshHoverAppearance()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        if let cursorTrackingArea { removeTrackingArea(cursorTrackingArea) }
        let hover = NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.mouseMoved,.activeAlways,.inVisibleRect],owner:self)
        let cursor = NSTrackingArea(rect:.zero,options:[.cursorUpdate,.activeInActiveApp,.inVisibleRect],owner:self)
        addTrackingArea(hover); hoverTrackingArea = hover
        addTrackingArea(cursor); cursorTrackingArea = cursor
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        guard !isHidden, !motionSuppressed, bounds.width > 0, bounds.height > 0 else { return }
        let clear = clearButtonFrame
        if clear.isEmpty {
            addCursorRect(bounds,cursor:.iBeam)
            return
        }
        let left = CGRect(x:0,y:0,width:max(0,clear.minX),height:bounds.height)
        if left.width > 0 { addCursorRect(left,cursor:.iBeam) }
        addCursorRect(clear,cursor:.arrow)
        let rightX = clear.maxX
        if bounds.width > rightX {
            addCursorRect(CGRect(x:rightX,y:0,width:bounds.width-rightX,height:bounds.height),cursor:.iBeam)
        }
    }
    override func mouseEntered(with event:NSEvent) { updatePointer(at:convert(event.locationInWindow,from:nil),animated:true) }
    override func mouseMoved(with event:NSEvent) { updatePointer(at:convert(event.locationInWindow,from:nil),animated:true) }
    override func mouseExited(with event:NSEvent) { updatePointer(at:nil,animated:true) }
    override func cursorUpdate(with event:NSEvent) {
        let point = convert(event.locationInWindow,from:nil)
        updatePointer(at:point,animated:false)
        desiredCursor(at:point).set()
    }
    private func refreshHoverAppearance() {
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        let barColor = (dark ? NSColor.white : NSColor.black).withAlphaComponent(dark ? 0.075 : 0.045).cgColor
        let clearColor = (dark ? NSColor.white : NSColor.black).withAlphaComponent(dark ? 0.15 : 0.09).cgColor
        CATransaction.begin(); CATransaction.setDisableActions(true)
        searchHoverLayer.frame = bounds
        searchHoverLayer.cornerRadius = cornerRadius
        searchHoverLayer.backgroundColor = barColor
        clearHoverLayer.frame = clearButtonFrame
        clearHoverLayer.cornerRadius = 12
        clearHoverLayer.backgroundColor = clearColor
        CATransaction.commit()
    }
    private func clearHoverChanged() {
        refreshHoverAppearance()
        if let point = lastCursorPoint, pointerInside {
            updatePointer(at:point,animated:false)
        } else {
            pointerOverClear = false
            ShelfHeaderHover.setOpacity(0,on:clearHoverLayer,animated:false)
        }
    }
    func clearPointerFeedback(animated: Bool = false) {
        lastCursorPoint = nil
        if pointerInside || pointerOverClear {
            pointerInside = false; pointerOverClear = false
            NSCursor.arrow.set()
        }
        ShelfHeaderHover.setOpacity(0,on:searchHoverLayer,animated:animated)
        ShelfHeaderHover.setOpacity(0,on:clearHoverLayer,animated:animated)
    }
    private func updatePointer(at point: CGPoint?, animated: Bool) {
        lastCursorPoint = point
        let allowed = !isHidden && !motionSuppressed && window != nil
        let inside = allowed && (point.map { bounds.contains($0) } ?? false)
        let overClear = inside && !state.text.isEmpty && clearButtonFrame.contains(point!)
        if let point, inside {
            pointerInside = true; pointerOverClear = overClear
            desiredCursor(at:point).set()
        } else if pointerInside || pointerOverClear {
            pointerInside = false; pointerOverClear = false
            NSCursor.arrow.set()
        }
        ShelfHeaderHover.setOpacity(inside ? 1 : 0,on:searchHoverLayer,animated:animated)
        ShelfHeaderHover.setOpacity(overClear ? 1 : 0,on:clearHoverLayer,animated:animated)
    }
    func setMotionSuppressed(_ suppressed: Bool) {
        guard motionSuppressed != suppressed else { return }
        motionSuppressed = suppressed
        if suppressed { clearPointerFeedback(animated:false) }
        else if let window, window.isVisible {
            let point = convert(window.mouseLocationOutsideOfEventStream,from:nil)
            if bounds.contains(point) { updatePointer(at:point,animated:false) }
        }
        window?.invalidateCursorRects(for:self)
    }
    override func accessibilityHitTest(_ point:NSPoint) -> Any? { foreground.accessibilityHitTest(point) }
    override func layout() { super.layout(); updateGeometry() }
    private func updateGeometry() {
        foreground.frame = bounds
        let outline = controlStyle == .normal
            ? RoundedRectangle(cornerRadius:cornerRadius,style:.continuous).path(in:bounds).cgPath
            : CGPath(roundedRect:bounds,cornerWidth:cornerRadius,cornerHeight:cornerRadius,transform:nil)
        optics.present(outline,style:controlStyle)
        refreshHoverAppearance()
        window?.invalidateCursorRects(for:self)
    }
}
