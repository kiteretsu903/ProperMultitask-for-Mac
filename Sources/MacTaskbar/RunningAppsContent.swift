import AppKit
import QuartzCore
import SwiftUI
import TaskbarCore

struct RunningAppsLayout: Equatable {
    static let plateWidth: CGFloat = 280
    static let chromeInset: CGFloat = 10
    static let headerHeight: CGFloat = 28
    static let headerDividerHeight: CGFloat = 9
    static let sectionHeaderHeight: CGFloat = 24
    static let rowHeight: CGFloat = 34
    static let sectionSpacing: CGFloat = 8
    static let emptyStateHeight: CGFloat = 56
    static let minPlateHeight: CGFloat = 110

    let plateWidth: CGFloat
    let plateHeight: CGFloat
    let contentHeight: CGFloat
    let needsVerticalScroll: Bool

    static func compute(snapshot: RunningAppsSnapshot, availableHeight: CGFloat) -> Self {
        let sections = visibleSectionRowCounts(for: snapshot)
        let bodyHeight: CGFloat
        if sections.isEmpty {
            bodyHeight = emptyStateHeight
        } else {
            var total: CGFloat = 0
            for (index, rowCount) in sections.enumerated() {
                if index > 0 { total += sectionSpacing }
                total += sectionHeaderHeight + CGFloat(rowCount) * rowHeight
            }
            bodyHeight = total
        }

        let desiredPlateHeight = ceil(chromeInset * 2 + headerHeight + headerDividerHeight + bodyHeight)
        let maxPlateHeight = max(minPlateHeight, floor(availableHeight))
        let clampedPlateHeight = min(desiredPlateHeight, maxPlateHeight)
        return Self(
            plateWidth: plateWidth,
            plateHeight: clampedPlateHeight,
            contentHeight: bodyHeight,
            needsVerticalScroll: desiredPlateHeight > maxPlateHeight + 0.5
        )
    }

    private static func visibleSectionRowCounts(for snapshot: RunningAppsSnapshot) -> [Int] {
        var counts: [Int] = []
        if snapshot.hasWindowAccess && !snapshot.noOpenWindows.isEmpty {
            counts.append(snapshot.noOpenWindows.count)
        }
        if !snapshot.running.isEmpty {
            counts.append(snapshot.running.count)
        }
        if !snapshot.background.isEmpty {
            counts.append(snapshot.background.count)
        }
        return counts
    }
}

@MainActor final class RunningAppsSceneModel: ObservableObject {
    @Published private(set) var snapshot: RunningAppsSnapshot
    @Published var style: TaskbarStyle
    @Published var needsVerticalScroll: Bool
    @Published var optionKeyPressed = false
    @Published var confirmingQuitAll = false
    @Published private(set) var armedQuitAllTargets: [RunningAppEntry] = []
    @Published private(set) var interactionResetToken = UUID()

    var iconProvider: ((RunningAppEntry) -> NSImage)?
    var contextMenuProvider: ((RunningAppEntry) -> AppMenu)?
    var onOpenApp: ((RunningAppEntry) -> Void)?
    var onQuitApp: ((RunningAppEntry, Bool) -> Void)?
    var onStopBackgroundApp: ((RunningAppEntry, Bool) -> Void)?
    var onQuitAllWindowless: (([RunningAppEntry]) -> Void)?

    private var quitAllConfirmResetWork: DispatchWorkItem?

    init(snapshot: RunningAppsSnapshot, style: TaskbarStyle, needsVerticalScroll: Bool) {
        self.snapshot = snapshot
        self.style = style
        self.needsVerticalScroll = needsVerticalScroll
    }

    deinit {
        quitAllConfirmResetWork?.cancel()
    }

    var countSummary: String {
        let liveCount = snapshot.noOpenWindows.count + snapshot.running.count
        let backgroundCount = snapshot.background.count
        if backgroundCount > 0 {
            if liveCount > 0 {
                return "\(liveCount) · \(backgroundCount) background"
            }
            return "\(backgroundCount) background"
        }
        return "\(liveCount)"
    }

    func icon(for entry: RunningAppEntry) -> NSImage {
        iconProvider?(entry) ?? TaskbarIconCache.fallbackApplicationIcon
    }

    func contextMenu(for entry: RunningAppEntry) -> AppMenu {
        contextMenuProvider?(entry) ?? AppMenu()
    }

    func updateSnapshot(_ next: RunningAppsSnapshot, needsVerticalScroll: Bool) {
        if snapshot != next {
            snapshot = next
        }
        if self.needsVerticalScroll != needsVerticalScroll {
            self.needsVerticalScroll = needsVerticalScroll
        }
        if confirmingQuitAll {
            let armedKeys = Set(armedQuitAllTargets.compactMap(Self.processKey(for:)))
            let stillArmed = next.quitAllTargets.filter { entry in
                Self.processKey(for: entry).map(armedKeys.contains) == true
            }
            if stillArmed.isEmpty {
                cancelQuitAllConfirmation()
            } else if stillArmed != armedQuitAllTargets {
                armedQuitAllTargets = stillArmed
            }
        }
    }

    func handleQuitAllTap() {
        if confirmingQuitAll {
            let targets = armedQuitAllTargets
            cancelQuitAllConfirmation()
            if !targets.isEmpty {
                onQuitAllWindowless?(targets)
            }
        } else {
            let targets = snapshot.quitAllTargets
            guard !targets.isEmpty else {
                cancelQuitAllConfirmation()
                return
            }
            armedQuitAllTargets = targets
            confirmingQuitAll = true
            quitAllConfirmResetWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    self?.cancelQuitAllConfirmation()
                }
            }
            quitAllConfirmResetWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
        }
    }

    func cancelQuitAllConfirmation() {
        quitAllConfirmResetWork?.cancel()
        quitAllConfirmResetWork = nil
        if !armedQuitAllTargets.isEmpty {
            armedQuitAllTargets = []
        }
        if confirmingQuitAll {
            confirmingQuitAll = false
        }
    }

    private static func processKey(for entry: RunningAppEntry) -> String? {
        guard let pid = entry.pid else { return nil }
        if let start = entry.processStartTime {
            return "\(pid):\(start)"
        }
        return "\(pid):\(entry.id)"
    }

    func resetTransientPresentationState() {
        cancelQuitAllConfirmation()
        optionKeyPressed = false
        interactionResetToken = UUID()
    }
}

@MainActor private final class RunningAppsRowContextView: NSView {
    var menuProvider: (() -> AppMenu)?
    private let presenter = AppContextMenuPresenter()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        let isContextClick = event.type == .rightMouseDown ||
            event.type == .rightMouseUp ||
            (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        guard isContextClick else { return nil }
        return bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menuProvider?(), !menu.items.isEmpty else {
            super.rightMouseDown(with: event)
            return
        }
        presenter.popUp(menu, with: event, for: self)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu = menuProvider?(), !menu.items.isEmpty {
            presenter.popUp(menu, with: event, for: self)
            return
        }
        super.mouseDown(with: event)
    }
}

@MainActor private struct RunningAppsRowContextBridge: NSViewRepresentable {
    let menuProvider: () -> AppMenu

    func makeNSView(context: Context) -> RunningAppsRowContextView {
        let view = RunningAppsRowContextView()
        view.menuProvider = menuProvider
        return view
    }

    func updateNSView(_ nsView: RunningAppsRowContextView, context: Context) {
        nsView.menuProvider = menuProvider
    }
}

private struct RowQuitAccessibilityActions: ViewModifier {
    let entry: RunningAppEntry
    let onAction: (Bool) -> Void

    func body(content: Content) -> some View {
        if entry.canQuit {
            if entry.section == .background {
                content
                    .accessibilityAction(named: "Stop Running in Background") {
                        onAction(false)
                    }
                    .accessibilityAction(named: "Force Stop") {
                        onAction(true)
                    }
            } else {
                content
                    .accessibilityAction(named: "Quit \(entry.name)") {
                        onAction(false)
                    }
                    .accessibilityAction(named: "Force Quit \(entry.name)") {
                        onAction(true)
                    }
            }
        } else {
            content
        }
    }
}

@MainActor private struct RunningAppRowView: View {
    let entry: RunningAppEntry
    let icon: NSImage
    let style: TaskbarStyle
    let optionKeyPressed: Bool
    let resetToken: UUID
    let onOpen: () -> Void
    let onAction: (Bool) -> Void
    let contextMenu: () -> AppMenu

    @State private var rowHovered = false
    @State private var actionHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var dark: Bool { style.dark }
    private var increasedContrast: Bool { !style.usesLiquidGlass && contrast == .increased }
    private var isBackground: Bool { entry.section == .background }

    private var secondaryHint: String? {
        switch entry.section {
        case .running:
            if entry.isHidden { return "Hidden" }
            if entry.isMinimizedOnly { return "Minimized" }
            return nil
        case .noOpenWindows:
            return entry.isSkippedOnQuitAll ? "Skipped" : nil
        case .background:
            return nil
        }
    }

    private var actionTitle: String {
        if isBackground {
            return optionKeyPressed ? "Force Stop" : "Stop"
        }
        return optionKeyPressed ? "Force Quit" : "Quit"
    }

    var body: some View {
        let rowShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let destructive = optionKeyPressed
        let pillFill: Color = if destructive {
            Color(nsColor: .systemRed).opacity(actionHovered ? (dark ? 0.34 : 0.24) : (dark ? 0.24 : 0.15))
        } else if actionHovered {
            Color(nsColor: .systemRed).opacity(dark ? 0.22 : 0.13)
        } else {
            Color.primary.opacity(dark ? 0.13 : 0.08)
        }
        let pillForeground: Color = (destructive || actionHovered) ? Color(nsColor: .systemRed) : .primary
        let pillBorder: Color = if destructive {
            Color(nsColor: .systemRed).opacity(dark ? 0.55 : 0.45)
        } else if increasedContrast {
            Color.primary.opacity(0.45)
        } else {
            Color.primary.opacity(dark ? 0.12 : 0.08)
        }

        HStack(spacing: 8) {
            Button(action: onOpen) {
                HStack(spacing: 8) {
                    appIconView
                    HStack(spacing: 5) {
                        Text(entry.name)
                            .font(.system(size: 12.5, weight: entry.isFrontmost ? .semibold : .regular))
                            .foregroundStyle(isBackground ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if let hint = secondaryHint {
                            Text(hint)
                                .font(.system(size: 10.5, weight: .regular))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(rowAccessibilityLabel)
            .accessibilityIdentifier("running-apps-row-\(entry.id)")
            .modifier(RowQuitAccessibilityActions(entry: entry, onAction: onAction))

            if rowHovered && entry.canQuit {
                Button {
                    onAction(optionKeyPressed)
                } label: {
                    Text(actionTitle)
                        .font(.system(size: 11, weight: destructive ? .semibold : .medium))
                        .foregroundStyle(pillForeground)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(pillFill))
                        .overlay(Capsule(style: .continuous).strokeBorder(pillBorder, lineWidth: 0.5))
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if reduceMotion {
                        actionHovered = inside
                    } else {
                        withAnimation(.easeOut(duration: 0.10)) { actionHovered = inside }
                    }
                }
                .transition(.opacity)
                .accessibilityLabel("\(actionTitle) \(entry.name)")
                .accessibilityIdentifier("running-apps-action-\(entry.id)")
            } else if entry.isFrontmost {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 5.5, height: 5.5)
                    .padding(.trailing, 4)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 7)
        .frame(height: RunningAppsLayout.rowHeight)
        .background(
            rowShape.fill(Color.primary.opacity(rowHovered ? (dark ? 0.10 : 0.06) : 0))
        )
        .overlay(RunningAppsRowContextBridge(menuProvider: contextMenu))
        .contentShape(rowShape)
        .onHover { inside in
            if !inside { actionHovered = false }
            if reduceMotion {
                rowHovered = inside
            } else {
                withAnimation(.easeOut(duration: 0.12)) { rowHovered = inside }
            }
        }
        .onChange(of: resetToken) { _, _ in
            rowHovered = false
            actionHovered = false
        }
    }

    private var appIconView: some View {
        ZStack(alignment: .bottom) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 20, height: 20)
                .opacity(isBackground ? 0.72 : 1)
                .padding(.bottom, isBackground ? 3 : 0)

            if isBackground {
                Circle()
                    .fill(Color.primary.opacity(dark ? 0.34 : 0.28))
                    .frame(width: 4, height: 4)
            }
        }
        .frame(width: 22, height: 24)
        .accessibilityHidden(true)
    }

    private var rowAccessibilityLabel: String {
        var parts = [entry.name]
        if isBackground {
            parts.append("running in background")
        } else if let hint = secondaryHint {
            parts.append(hint.lowercased())
        }
        if entry.isFrontmost {
            parts.append("active")
        }
        return parts.joined(separator: ", ")
    }
}

@MainActor struct RunningAppsPopoverView: View {
    @ObservedObject var model: RunningAppsSceneModel
    @State private var quitAllHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var dark: Bool { model.style.dark }
    private var increasedContrast: Bool { !model.style.usesLiquidGlass && contrast == .increased }

    var body: some View {
        let inset = PreviewChrome.shadowInset
        ZStack {
            PreviewPlate(
                style: model.style,
                radius: CGFloat(PreviewLayout.plateCornerRadius),
                brightenedLightSurface: false
            )
            .shadow(color: .black.opacity(dark ? 0.24 : 0.16), radius: 12, y: 3)
            .padding(inset)

            VStack(spacing: 0) {
                header
                Divider()
                    .opacity(dark ? 0.22 : 0.16)
                    .padding(.vertical, 4)

                if isEmpty {
                    emptyState
                } else {
                    sectionsList
                }
            }
            .padding(inset + RunningAppsLayout.chromeInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var isEmpty: Bool {
        let s = model.snapshot
        return (!s.hasWindowAccess || s.noOpenWindows.isEmpty) && s.running.isEmpty && s.background.isEmpty
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("Running Apps")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
            Spacer(minLength: 4)
            Text(model.countSummary)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityIdentifier("running-apps-count-summary")
        }
        .padding(.horizontal, 6)
        .frame(height: RunningAppsLayout.headerHeight)
    }

    private var emptyState: some View {
        Text("No running apps")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: RunningAppsLayout.emptyStateHeight)
    }

    private var sectionsList: some View {
        let s = model.snapshot
        let showWindowless = s.hasWindowAccess && !s.noOpenWindows.isEmpty
        let showRunning = !s.running.isEmpty
        let showBackground = !s.background.isEmpty

        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: RunningAppsLayout.sectionSpacing) {
                if showWindowless {
                    sectionView(
                        title: "No Open Windows",
                        entries: s.noOpenWindows,
                        trailingHeader: {
                            if !s.quitAllTargets.isEmpty {
                                quitAllButton(count: s.quitAllTargets.count)
                            }
                        }
                    )
                }

                if showRunning {
                    sectionView(title: "Running", entries: s.running, trailingHeader: { EmptyView() })
                }

                if showBackground {
                    sectionView(title: "Running in Background", entries: s.background, trailingHeader: { EmptyView() })
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDisabled(!model.needsVerticalScroll)
        .scrollIndicators(model.needsVerticalScroll ? .automatic : .hidden)
    }

    private func sectionView<Trailing: View>(
        title: String,
        entries: [RunningAppEntry],
        @ViewBuilder trailingHeader: () -> Trailing
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                trailingHeader()
            }
            .padding(.horizontal, 6)
            .frame(height: RunningAppsLayout.sectionHeaderHeight)

            ForEach(entries) { entry in
                RunningAppRowView(
                    entry: entry,
                    icon: model.icon(for: entry),
                    style: model.style,
                    optionKeyPressed: model.optionKeyPressed,
                    resetToken: model.interactionResetToken,
                    onOpen: { model.onOpenApp?(entry) },
                    onAction: { force in
                        if entry.section == .background {
                            model.onStopBackgroundApp?(entry, force)
                        } else {
                            model.onQuitApp?(entry, force)
                        }
                    },
                    contextMenu: { model.contextMenu(for: entry) }
                )
            }
        }
    }

    private func quitAllButton(count: Int) -> some View {
        let confirming = model.confirmingQuitAll
        let displayCount = confirming ? model.armedQuitAllTargets.count : count
        let fill: Color = if confirming {
            Color(nsColor: .systemRed).opacity(quitAllHovered ? (dark ? 0.34 : 0.24) : (dark ? 0.24 : 0.16))
        } else {
            Color.primary.opacity(quitAllHovered ? (dark ? 0.14 : 0.09) : (dark ? 0.08 : 0.05))
        }
        let foreground: Color = confirming ? Color(nsColor: .systemRed) : (quitAllHovered ? .primary : .secondary)
        let border: Color = if confirming {
            Color(nsColor: .systemRed).opacity(dark ? 0.52 : 0.44)
        } else if increasedContrast {
            Color.primary.opacity(0.45)
        } else {
            Color.primary.opacity(dark ? 0.10 : 0.07)
        }

        return Button {
            model.handleQuitAllTap()
        } label: {
            Text(confirming ? "Confirm (\(displayCount))" : "Quit All")
                .font(.system(size: 10.5, weight: confirming ? .semibold : .medium))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Capsule(style: .continuous).fill(fill))
                .overlay(Capsule(style: .continuous).strokeBorder(border, lineWidth: 0.5))
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if reduceMotion {
                quitAllHovered = inside
            } else {
                withAnimation(.easeOut(duration: 0.10)) { quitAllHovered = inside }
            }
        }
        .accessibilityLabel(confirming ? "Confirm quitting \(displayCount) windowless apps" : "Quit all windowless apps")
        .accessibilityIdentifier(confirming ? "running-apps-quit-all-confirm" : "running-apps-quit-all")
    }
}

/// Host SwiftUI popover inside an AppKit container for WindowServer hit testing and CA motion.
@MainActor final class RunningAppsChrome: NSView {
    static let motionBottomSlack: CGFloat = 10

    let model: RunningAppsSceneModel
    private let host: NSHostingView<RunningAppsPopoverView>

    init(frame: CGRect, model: RunningAppsSceneModel) {
        self.model = model
        host = NSHostingView(rootView: RunningAppsPopoverView(model: model))
        host.sizingOptions = []
        super.init(frame: frame)
        setAccessibilityElement(false)
        wantsLayer = true
        clipsToBounds = false
        host.wantsLayer = true
        host.clipsToBounds = false
        host.autoresizingMask = []
        layoutHost()
        addSubview(host)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        layoutHost()
    }

    private func layoutHost() {
        let targetFrame = NSRect(
            x: 0,
            y: Self.motionBottomSlack,
            width: bounds.width,
            height: max(0, bounds.height - Self.motionBottomSlack)
        )
        if host.frame != targetFrame {
            host.frame = targetFrame
        }
    }

    var presentationMotionState: (opacity: Float, translationY: CGFloat) {
        guard let layer = host.layer else { return (1, 0) }
        let source = layer.presentation() ?? layer
        return (source.opacity, source.transform.m42)
    }

    func setPresentationPose(opacity: Float, translationY: CGFloat) {
        guard let layer = host.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: "running-apps-opacity")
        layer.removeAnimation(forKey: "running-apps-translation-y")
        layer.opacity = opacity
        layer.transform = CATransform3DMakeTranslation(0, translationY, 0)
        CATransaction.commit()
    }

    func animatePresentation(
        fromOpacity: Float,
        toOpacity: Float,
        fromY: CGFloat,
        toY: CGFloat,
        duration: TimeInterval,
        timing: CAMediaTimingFunction
    ) {
        guard let layer = host.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: "running-apps-opacity")
        layer.removeAnimation(forKey: "running-apps-translation-y")
        layer.opacity = toOpacity
        layer.transform = CATransform3DMakeTranslation(0, toY, 0)
        CATransaction.commit()

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = fromOpacity
        opacityAnim.toValue = toOpacity
        opacityAnim.duration = duration
        opacityAnim.timingFunction = timing
        opacityAnim.fillMode = .both
        opacityAnim.isRemovedOnCompletion = true
        ShelfMotionRate.configure(opacityAnim)
        layer.add(opacityAnim, forKey: "running-apps-opacity")

        if abs(fromY - toY) > 0.01 {
            let moveAnim = CABasicAnimation(keyPath: "transform.translation.y")
            moveAnim.fromValue = fromY
            moveAnim.toValue = toY
            moveAnim.duration = duration
            moveAnim.timingFunction = timing
            moveAnim.fillMode = .both
            moveAnim.isRemovedOnCompletion = true
            ShelfMotionRate.configure(moveAnim)
            layer.add(moveAnim, forKey: "running-apps-translation-y")
        }
    }

    func applyStyle(_ style: TaskbarStyle) {
        if model.style != style {
            model.style = style
        }
    }

    func resetTransientPresentationState() {
        model.resetTransientPresentationState()
    }
}
