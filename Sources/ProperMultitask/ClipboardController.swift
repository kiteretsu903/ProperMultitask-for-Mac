import AppKit
import CryptoKit
import SwiftUI
import TaskbarCore

@MainActor @Observable final class ClipboardController {
    unowned let host: TaskbarController
    let store: ClipboardStore
    @ObservationIgnored lazy var monitor = ClipboardMonitor(self, board: .general)
    var options: ClipboardOptions {
        didSet {
            do {
                let first = !host.settings.clipboardActivated && options.enabled
                host.settings.clipboardOptions = try PropertyListEncoder().encode(options)
                if first {
                    host.settings.clipboardActivated = true
                    var shortcuts = host.settings.shortcutSettings
                    if shortcuts.bindings[.toggleClipboard] == nil {
                        shortcuts.assign(
                            KeyCombo(keyCode: 9, modifiers: KeyCombo.commandBit | KeyCombo.shiftBit, keyName: "V"),
                            to: .toggleClipboard)
                        host.settings.shortcutSettings = shortcuts
                    }
                }
                if oldValue.button != options.button || oldValue.enabled != options.enabled
                    || oldValue.pausedUntil != options.pausedUntil
                {
                    host.settings.changed?()
                }
                monitor.configure()
                if first || oldValue.days != options.days || oldValue.megabytes != options.megabytes {
                    prune()
                }
                resize()
            } catch { report(error) }
        }
    }
    var message: String?
    var rows: [ClipRecord] = []
    private var selection: (id: String, viaPointer: Bool)?
    var selected: String? {
        get { selection?.id }
        set { selection = newValue.map { ($0, false) } }
    }
    var selectionToReveal: String? { selection?.viaPointer == true ? nil : selected }
    var searching = false
    var query = "" { didSet { if query != oldValue { reload(.first) } } }
    var favorites = false { didSet { if favorites != oldValue { reload(.first) } } }
    var kind: ClipKind? { didSet { if kind != oldValue { reload(.first) } } }
    var previewing = false { didSet { resize() } }
    var usage = (0, Int64(0), Int64(0))
    var deleted: (ClipRecord, ClipPayload)?
    var locked = false
    private(set) var pendingWrite: Task<Void, Never>?
    private var expiry: Timer?
    private var undoTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var matches: [String] = []
    private(set) var keyUnavailable = false
    private(set) var scanning = false
    private var queryTask: Task<Void, Never>?
    var loading: Bool { scanning || queryTask != nil }
    private static let pageSize = 40
    private var offset = 0
    private(set) var pageAnchor: String?
    private(set) var fromEnd = false
    private var more = false
    private var viewport = 0..<0
    var visibleRows: ArraySlice<ClipRecord> { rows[viewport.clamped(to: rows.indices)] }
    var panel: StickiesPanel?
    private var handoff: PanelMotion?
    var visible: Bool { displayID != nil }
    var displayID: UInt32?
    var anchor = NSRect.zero
    private var screen: NSScreen?
    private var target: NSRunningApplication?
    private var focus: AXUIElement?
    var canPaste: Bool { focus != nil }
    private var dismissWork: DispatchWorkItem?
    weak var cardStrip: NSView?
    private var lastPointer = NSPoint.zero
    var cardStride: CGFloat { options.width + 2 * PreviewLayout.selectionInset }
    var current: ClipRecord? { rows.first { $0.id == selected } }
    var onPresentationChanged: (() -> Void)?

    init(host: TaskbarController, loadKey: @escaping @Sendable (Bool) throws -> SymmetricKey) {
        self.host = host
        store = ClipboardStore(url: host.stateDirectory.appendingPathComponent("Clipboard/History.sqlite"), loadKey: loadKey)
        if host.settings.clipboardActivated || host.settings.clipboardOptions != nil {
            do {
                guard let data = host.settings.clipboardOptions else { throw CocoaError(.fileReadCorruptFile) }
                let saved = try PropertyListDecoder().decode(ClipboardOptions.self, from: data)
                guard [0, 1, 7, 30, 90, 365].contains(saved.days), [0, 100, 500, 1000, 2000, 5000].contains(saved.megabytes),
                    saved.height.map({ StickyStripLayout.cardHeightRange.contains($0) }) ?? true
                else { throw CocoaError(.fileReadCorruptFile) }
                options = saved
            } catch {
                // Unknown retention must never expire existing records.
                options = .init(days: 0, megabytes: 0)
                message = error.localizedDescription
            }
        } else {
            options = .init()
        }
    }

    func start() {
        monitor.configure()
        if host.settings.clipboardActivated { prune() }
    }
    func sessionLocked(_ value: Bool) {
        if value {
            hide(animated: false)
            expiry?.invalidate()
            undoTask?.cancel()
            deleted = nil
        }
        pendingWrite = Task { [pendingWrite] in
            await pendingWrite?.value
            await store.setLocked(value)
            if value {
                expiry?.invalidate()
                deleted = nil
            }
        }
        if !value && host.settings.clipboardActivated { retryAccess() }
    }

    func retryAccess() {
        guard !monitor.locked else { return }
        if keyUnavailable { message = nil }
        keyUnavailable = false
        monitor.configure()
        prune()
    }

    func report(_ error: Error) {
        if error is CancellationError || Task.isCancelled { return }
        if error is ClipboardKeyError {
            keyUnavailable = true
            cancelSearch()
            previewing = false
            selected = nil
            rows = []
            deleted = nil
            undoTask?.cancel()
            monitor.stop()
            expiry?.invalidate()
        }
        message = error.localizedDescription
    }

    func stop() {
        monitor.stop()
        expiry?.invalidate()
        hide(animated: false)
    }
    func prune() {
        let value = options
        change { try await $0.prune(value) }
    }
    func change(_ operation: @escaping (ClipboardStore) async throws -> Void) {
        guard !monitor.locked, !keyUnavailable else { return }
        pendingWrite = Task { [pendingWrite] in
            await pendingWrite?.value
            guard !keyUnavailable else { return }
            do {
                try await operation(store)
                let (count, ordinary, pinned, oldest) = try await store.usage()
                guard !monitor.locked else { return }
                usage = (count, ordinary, pinned)
                if visible {
                    resize()
                    reload(.refresh)
                }
                expiry?.invalidate()
                if options.days > 0, let oldest {
                    let date = Date(timeIntervalSince1970: oldest + Double(options.days) * 86400)
                    let t = Timer(fire: date, interval: 0, repeats: false) { [weak self = self] _ in
                        MainActor.assumeIsolated { self?.prune() }
                    }
                    expiry = t
                    RunLoop.main.add(t, forMode: .common)
                }
            } catch { report(error) }
        }
    }

    // Keep two overlapping pages. End reads from the oldest edge, including for filtered results.
    private enum Page { case first, home, last, refresh, results, forward, backward }

    private func cancelSearch() {
        queryTask?.cancel()
        queryTask = nil
        searchTask?.cancel()
        searchTask = nil
        matches = []
        more = false
        scanning = false
    }

    private func findMatches() {
        scanning = true
        searchTask = Task { [query, favorites, kind] in
            do {
                try await Task.sleep(for: .milliseconds(80))
                try await store.search(query, favorites: favorites, kind: kind) { batch, damaged in
                    guard !Task.isCancelled else { return }
                    if damaged { message = L10n.tr("Some clipboard items could not be read.") }
                    matches.append(contentsOf: batch)
                    if !batch.isEmpty && !more && queryTask == nil { reload(.results) }
                }
            } catch { report(error) }
            if !Task.isCancelled { scanning = false }
        }
    }

    private func reload(_ page: Page) {
        guard visible, !keyUnavailable else { return }
        if page == .first || page == .refresh {
            cancelSearch()
            if page == .first || rows.isEmpty {
                fromEnd = false
                offset = 0
                pageAnchor = nil
                viewport = 0..<0
                if previewing { previewing = false }
                selected = nil
                rows = []
            }
            if !query.isEmpty {
                findMatches()
                if rows.isEmpty { return }
            }
        } else {
            queryTask?.cancel()
        }
        let step = Self.pageSize
        let limit = 2 * step
        let nextOffset: Int
        switch page {
        case .first, .home, .last: nextOffset = 0
        case .refresh, .results: nextOffset = offset
        case .forward: nextOffset = offset + step
        case .backward: nextOffset = offset - step
        }
        let reverse = page == .last || (page != .home && fromEnd)
        queryTask = Task {
            do {
                // Keep the old window while rebuilding search results after a write.
                // End needs the final match, but browsing the leading pages can start immediately.
                if reverse || page == .refresh { await searchTask?.value }
                if page == .first { await pendingWrite?.value }
                try Task.checkCancellation()
                let count = matches.count
                let (result, damaged) = try await store.list(
                    matches: query.isEmpty ? nil : matches, favorites: favorites, kind: kind,
                    offset: nextOffset, limit: limit + 1, fromEnd: reverse)
                try Task.checkCancellation()
                queryTask = nil
                if damaged { message = L10n.tr("Some clipboard items could not be read.") }
                if result.isEmpty && nextOffset > 0 {
                    reload(reverse ? .last : .home)
                    return
                }
                let visibleIDs = visibleRows.map(\.id)
                let keepPosition = page == .forward || page == .backward ||
                    (page == .refresh && (offset > 0 || viewport.lowerBound > 0 || selected != nil))
                offset = nextOffset
                fromEnd = reverse
                more = result.count > limit
                let next = result.prefix(limit)
                rows = reverse ? Array(next.reversed()) : Array(next)
                pageAnchor = keepPosition && !previewing ? visibleIDs.first { id in rows.contains { $0.id == id } } : nil
                if page == .last { selected = rows.last?.id }
                else if page == .home { selected = rows.first?.id }
                else if selected != nil && current == nil {
                    selected = rows.first(where: { visibleIDs.contains($0.id) })?.id ?? rows.first?.id
                }
                if rows.isEmpty { previewing = false }
                if !more && matches.count > count { reload(.results) }
            } catch {
                guard !Task.isCancelled else { return }
                queryTask = nil
                report(error)
            }
        }
    }

    func updateVisibleCards(_ indices: Range<Int>) {
        viewport = indices
        guard !previewing else { return }
        if let selection, selection.viaPointer, !visibleRows.contains(where: { $0.id == selection.id }) {
            self.selection = nil
        }
        loadAdjacentPage(visibleRows.indices)
    }

    private func loadAdjacentPage(_ indices: Range<Int>) {
        guard queryTask == nil, !indices.isEmpty else { return }
        let nearStart = indices.lowerBound < 4
        let nearEnd = indices.upperBound > rows.count - 4
        if more && (fromEnd ? nearStart : nearEnd) { reload(.forward) }
        else if offset > 0 && (fromEnd ? nearEnd : nearStart) { reload(.backward) }
    }

    func favorite(_ row: ClipRecord, onto: String? = nil) {
        let options = options
        change {
            try await $0.favorite(row.id, onto: onto)
            if row.favorite > 0 && onto == nil { try await $0.prune(options) }
        }
    }
    func delete(_ row: ClipRecord) {
        change { [weak self] db in
            let bytes = try await db.payload(row.id)
            try await db.remove(row.id)
            guard let self, !monitor.locked else { return }
            deleted = (row, bytes)
            undoTask?.cancel()
            undoTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                self?.deleted = nil
            }
        }
    }
    func undo() {
        guard let (row, bytes) = deleted else { return }
        let options = options
        deleted = nil
        change { try await $0.insert(row, bytes, options: options) }
    }
    func clear(all: Bool) {
        let alert = NSAlert()
        alert.messageText =
            all ? L10n.tr("Clear all clipboard data, including favorites?") : L10n.tr("Clear clipboard history and keep favorites?")
        alert.addButton(withTitle: L10n.tr("Cancel"))
        alert.addButton(withTitle: L10n.tr("Clear")).hasDestructiveAction = true
        if alert.runModal() == .alertSecondButtonReturn {
            deleted = nil
            change { try await $0.clear(all: all) }
        }
    }

    private func focusedElement(_ app: NSRunningApplication) -> AXUIElement? {
        var value: CFTypeRef?
        let element = AXUIElementCreateApplication(app.processIdentifier)
        guard AXUIElementCopyAttributeValue(element, kAXFocusedUIElementAttribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }
    func perform(_ row: ClipRecord, copy: Bool, plain: Bool = false, replacement: String? = nil) {
        guard let source = panel else { return }
        Task {
            do {
                let bytes = try await store.payload(row.id)
                guard visible, panel === source else { return }
                if row.kind == .file && replacement == nil
                    && !bytes.fileURLs.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) })
                {
                    message = L10n.tr("File unavailable")
                    return
                }
                let outgoing: ClipPayload
                if plain || replacement != nil {
                    let text = replacement ?? bytes.string(.string) ?? bytes.link?.absoluteString ?? row.text
                    outgoing = ClipPayload(items: [[NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)]])
                } else {
                    outgoing = bytes
                }
                guard let version = monitor.write(outgoing) else {
                    message = L10n.tr("Could not copy this item.")
                    return
                }
                let app = target
                let original = focus
                hide()
                change { try await $0.touch(row.id) }
                guard !copy, let app, !app.isTerminated, app.isActive, let original,
                    let now = focusedElement(app), CFEqual(original, now),
                    let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
                    let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false)
                else { return }
                down.flags = .maskCommand
                up.flags = .maskCommand
                guard monitor.board.changeCount == version else { return }
                down.postToPid(app.processIdentifier)
                up.postToPid(app.processIdentifier)
            } catch { report(error) }
        }
    }

    func show(at rect: CGRect, screen: NSScreen, id: UInt32, hover: Bool, consumeHandoff: () -> HoverPopoverPose? = { nil }) {
        guard !monitor.suspended else { return }
        dismissWork?.cancel()
        dismissWork = nil
        let interrupted = self.screen == screen ? presentationPose : nil
        if panel != nil { finishHide() }
        monitor.check()
        anchor = rect
        lastPointer = NSEvent.mouseLocation
        self.screen = screen
        displayID = id
        target = NSWorkspace.shared.frontmostApplication
        focus = WindowControlPermission.granted ? target.flatMap(focusedElement) : nil
        locked = !hover
        _ = TaskbarGlassAppearance.isStickiesInstalled
        let p = StickiesPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.title = L10n.tr("Clipboard")
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .popUpMenu
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.animationBehavior = .none
        p.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        p.acceptsMouseMovedEvents = true
        p.allowKeyFocus = locked
        p.onEscape = { [weak self] in self?.escape() }
        p.onOpenSearch = { [weak self] in self?.startSearch() }
        p.onPanelKey = { [weak self] in self?.key($0) ?? false }
        p.appearance = host.settings.style.appearance
        p.prefersActiveGlass = host.settings.style.usesLiquidGlass
        if host.settings.clipboardActivated { reload(.first) }
        let view = NSHostingView(rootView: ClipboardStrip(model: self))
        view.sizingOptions = []
        view.wantsLayer = true
        p.contentView = view
        panel = p
        resize()
        view.layoutSubtreeIfNeeded()
        let source = consumeHandoff()
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            if let source {
                let frame = p.frame
                let inset = PreviewChrome.shadowInset
                let start = source.motionSourceWindowFrame(forTargetWindowFrame: frame, shadowInset: inset)
                handoff = PanelMotion(
                    panel: p, to: frame, alpha: 1,
                    curve: HoverPopoverMotion.handoffCurve(from: source.plateFrame, to: frame.insetBy(dx: inset, dy: inset)),
                    from: (start, source.alpha)
                ) { [weak self] in
                    guard let self else { return }
                    handoff = nil
                    resize()
                }
            } else {
                HoverPopoverMotion.animatePresentation(
                    on: view.layer, fromOpacity: interrupted?.opacity ?? 0, fromY: interrupted?.y ?? -HoverPopoverMotion.travel, opening: true)
            }
        }
        p.orderFrontRegardless()
        if locked { p.makeKeyForOpening() }
        onPresentationChanged?()
    }
    private var presentationPose: (opacity: Float, y: CGFloat)? {
        guard let layer = panel?.contentView?.layer else { return nil }
        let live = layer.presentation() ?? layer
        return (live.opacity, live.transform.m42)
    }

    var visiblePlatePose: HoverPopoverPose? { platePose(forHandoff: false) }

    func platePose(forHandoff: Bool) -> HoverPopoverPose? {
        guard let panel, visible else { return nil }
        let inset = PreviewChrome.shadowInset
        if let handoff {
            let plate = HoverPopoverPose.livePlateFrame(
                visualWindowFrame: forHandoff ? handoff.handoffFrame : handoff.visibleFrame,
                restingWindowFrame: handoff.destination, shadowInset: inset)
            return HoverPopoverPose(plateFrame: plate, alpha: handoff.visibleAlpha)
        }
        guard let pose = presentationPose else { return nil }
        return HoverPopoverPose(plateFrame: panel.frame.insetBy(dx: inset, dy: inset).offsetBy(dx: 0, dy: pose.y),
                                alpha: CGFloat(pose.opacity))
    }

    func resize(cardHeight: CGFloat? = nil) {
        guard let p = panel, visible, handoff == nil, let screen else { return }
        let bounds = screen.frame.insetBy(dx: 8, dy: 8)
        let width = min(bounds.width, max(520, CGFloat(min(usage.0, 6)) * cardStride + (usage.0 > 6 ? 64 : 2 * StickyStripLayout.chromeInset)))
        let chrome = 2 * StickyStripLayout.chromeInset + StickyStripLayout.topBarHeight + StickyStripLayout.topBarSpacing
        let height = min(bounds.height, previewing ? 600 : (cardHeight ?? options.height ?? options.width) + chrome + 2 * PreviewLayout.selectionInset)
        let x = min(max(anchor.midX - width / 2, bounds.minX), bounds.maxX - width)
        let y = min(anchor.maxY + HoverPopoverMotion.anchorGap, bounds.maxY - height)
        let plate = NSRect(x: x.rounded(), y: y, width: width, height: height)
        let inset = PreviewChrome.shadowInset
        let frame = plate.insetBy(dx: -inset, dy: -inset)
        if p.frame != frame { p.setFrame(frame, display: false) }
        if cardHeight == nil { updateMousePassthrough(p, at: NSEvent.mouseLocation, in: plate) }
    }

    private func updateMousePassthrough(_ panel: StickiesPanel, at point: NSPoint, in plate: NSRect) {
        PanelResizeCursor.update(panel, at: point, in: plate, height: previewing ? 0 : StickyStripLayout.chromeInset,
                                 radius: StickyStripLayout.cardCornerRadius + StickyStripLayout.chromeInset)
    }
    func lock() {
        guard !locked else { return }
        if let handoff {
            handoff.settle()
            self.handoff = nil
            resize()
        }
        locked = true
        dismissWork?.cancel()
        panel?.allowKeyFocus = true
        panel?.makeKeyForOpening()
        onPresentationChanged?()
    }
    func hide(animated: Bool = true) {
        guard let p = panel, visible || !animated else { return }
        dismissWork?.cancel()
        dismissWork = nil
        cancelSearch()
        displayID = nil
        target = nil
        focus = nil
        locked = false
        if animated, let handoff {
            handoff.freeze()
            self.handoff = nil
        }
        p.allowKeyFocus = false
        PanelResizeCursor.clear()
        p.ignoresMouseEvents = true
        p.makeFirstResponder(nil)
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let pose = presentationPose {
            HoverPopoverMotion.animatePresentation(on: p.contentView?.layer, fromOpacity: pose.opacity, fromY: pose.y, opening: false)
            let work = DispatchWorkItem { [weak self] in self?.finishHide() }
            dismissWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + HoverPopoverMotion.closeDuration, execute: work)
        } else {
            finishHide()
        }
        onPresentationChanged?()
    }

    private func finishHide() {
        cancelSearch()
        _ = handoff?.interrupt()
        handoff = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        screen = nil
        previewing = false
        searching = false
        query = ""
        kind = nil
        favorites = false
        selected = nil
        viewport = 0..<0
        rows = []
    }
    func pointer(_ point: CGPoint, event: NSEvent.EventType?) {
        guard let panel, let plate = visiblePlatePose?.plateFrame else { return }
        let inside = plate.contains(point)
        if NSEvent.pressedMouseButtons == 0 {
            updateMousePassthrough(panel, at: point, in: plate)
        }
        let click = event == .leftMouseDown || event == .rightMouseDown
        if inside && click { lock() }
        if event == .mouseMoved, point != lastPointer {
            lastPointer = point
            if inside, let strip = cardStrip, strip.window === panel {
                let local = strip.convert(panel.convertPoint(fromScreen: point), from: nil)
                let index = Int(local.x / cardStride)
                let cell = NSRect(x: CGFloat(index) * cardStride, y: 0, width: cardStride, height: strip.bounds.height)
                if strip.visibleRect.contains(local), visibleRows.indices.contains(index),
                   cell.insetBy(dx: PreviewLayout.selectionInset, dy: PreviewLayout.selectionInset).contains(local),
                   selection?.viaPointer != true || selected != rows[index].id {
                    selection = (rows[index].id, true)
                }
            }
        }
        if anchor.contains(point) || inside || (!click && host.holdsHoverSource(on: displayID))
            || (!click && HoverPopoverMotion.hoverBridgeRect(plateFrame: plate, anchorRect: anchor).contains(point))
        {
            dismissWork?.cancel()
            dismissWork = nil
        } else if click {
            hide()
        } else if !locked && dismissWork == nil {
            let item = DispatchWorkItem { [weak self] in self?.hide() }
            dismissWork = item
            DispatchQueue.main.asyncAfter(deadline: .now() + host.settings.hoverDelay / 1000, execute: item)
        }
    }
    func startSearch() {
        lock()
        searching = true
        panel?.focusSearch()
    }
    func closeSearch() {
        searching = false
        panel?.makeFirstResponder(nil)
    }
    func escape() {
        if previewing {
            previewing = false
        } else if !query.isEmpty {
            query = ""
        } else if searching {
            closeSearch()
        } else {
            hide()
        }
    }
    func key(_ event: NSEvent) -> Bool {
        guard locked, let panel else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains([.control, .option]) { return false }
        let cmd = flags.contains(.command)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if let editor = panel.firstResponder as? NSTextView {
            if editor.hasMarkedText() { return false }
            if event.keyCode == 53 {
                escape()
                return true
            }
            if event.keyCode != 36 && event.keyCode != 76 { return false }
        } else if panel.firstResponder !== panel {
            if event.keyCode == 49 { return false }
            if event.keyCode == 36 || event.keyCode == 76 {
                // SwiftUI buttons and menus use Space for keyboard activation on macOS.
                guard let space = NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow, modifierFlags: flags,
                    timestamp: event.timestamp, windowNumber: panel.windowNumber, context: nil, characters: " ",
                    charactersIgnoringModifiers: " ", isARepeat: event.isARepeat, keyCode: 49) else { return false }
                panel.firstResponder?.keyDown(with: space)
                return true
            }
        }
        if event.keyCode == 53 {
            escape()
            return true
        }
        if event.keyCode == 36 && !host.settings.clipboardActivated {
            options.enabled = true
            return true
        }
        if cmd && key == "f" {
            startSearch()
            return true
        }
        if cmd && key == "z", deleted != nil {
            undo()
            return true
        }
        if cmd, !previewing, let number = Int(key), (1...9).contains(number), number <= visibleRows.count {
            perform(visibleRows[visibleRows.startIndex + number - 1], copy: false)
            return true
        }
        if let row = current ?? visibleRows.first ?? rows.first, let index = rows.firstIndex(where: { $0.id == row.id }) {
            switch event.keyCode {
            case 115, 119:
                panel.makeFirstResponder(nil)
                reload(event.keyCode == 115 ? .home : .last)
            case 123, 124:
                panel.makeFirstResponder(nil)
                let step = selected == nil ? 0 : (event.keyCode == 123 ? -1 : 1)
                let next = min(max(0, index + step), rows.count - 1)
                pageAnchor = nil
                selected = rows[next].id
                if previewing { loadAdjacentPage(next..<(next + 1)) }
            case 49:
                selected = row.id
                previewing.toggle()
            case 36, 76:
                perform(row, copy: options.copyOnly, plain: flags.contains(.shift) && row.kind != .image && row.kind != .file)
            case 51 where cmd && selected != nil: delete(row)
            case 8 where cmd: perform(row, copy: true)
            case 2 where cmd && selected != nil: favorite(row)
            default: return typeToSearch(event)
            }
            return true
        }
        return typeToSearch(event)
    }
    private func typeToSearch(_ event: NSEvent) -> Bool {
        guard let panel, host.settings.clipboardActivated, event.modifierFlags.intersection([.command, .control]).isEmpty,
            let first = event.charactersIgnoringModifiers?.unicodeScalars.first,
            first.value >= 32, first.value < 0xf700
        else { return false }
        startSearch()
        (panel.firstResponder as? NSTextView)?.keyDown(with: event)
        return true
    }
}

extension ClipboardController {
    func menu() -> AppMenu {
        var result = AppMenu()
        if options.enabled {
            if options.pausedUntil != nil {
                result.command(L10n.tr("Resume Recording")) { [weak self] in self?.options.pausedUntil = nil }
            } else {
                var pause = AppMenu()
                pause.command(L10n.tr("15 Minutes")) { [weak self] in self?.options.pausedUntil = Date().addingTimeInterval(900) }
                pause.command(L10n.tr("1 Hour")) { [weak self] in self?.options.pausedUntil = Date().addingTimeInterval(3600) }
                pause.command(L10n.tr("Until Tomorrow")) { [weak self] in
                    self?.options.pausedUntil = Calendar.current.date(
                        byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))
                }
                pause.command(L10n.tr("Until Resumed")) { [weak self] in self?.options.pausedUntil = .distantFuture }
                result.submenu(L10n.tr("Pause Recording"), pause)
            }
        }
        result.command(L10n.tr("Clear History…"), enabled: !keyUnavailable && usage.1 > 0) { [weak self] in self?.clear(all: false) }
        result.command(L10n.tr("Clipboard Settings…"), symbol: "gearshape") { [weak self] in
            self?.host.showSettings(page: .clipboard)
        }
        return result
    }
}
