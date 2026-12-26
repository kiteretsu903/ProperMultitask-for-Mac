import AppKit
import QuartzCore
import SwiftUI
import TaskbarCore

struct RunningAppsLayout: Equatable {
    static let singleColumnPlateWidth: CGFloat = 304
    static let twoColumnPlateWidth: CGFloat = 468
    static let twoColumnThreshold: Int = 6
    static let topChromeInset: CGFloat = 10
    static let headerHeight: CGFloat = 28
    static let noticeTopSpacing: CGFloat = 6
    static let noticeHeight: CGFloat = 52
    static let scrollTopInset: CGFloat = 8
    static let scrollBottomInset: CGFloat = 10
    static let contentLeadingInset: CGFloat = 10
    static let contentTrailingInset: CGFloat = 10
    static let contentTrailingScrollInset: CGFloat = 14
    static let cardCornerRadius: CGFloat = 14
    static let cardPadding: CGFloat = 8
    static let cardHeaderHeight: CGFloat = 20
    static let cardHeaderBottomSpacing: CGFloat = 4
    static let rowHeight: CGFloat = 34
    static let rowVerticalSpacing: CGFloat = 2
    static let gridHorizontalSpacing: CGFloat = 4
    static let sectionSpacing: CGFloat = 10
    static let actionPillHeight: CGFloat = 22
    static let actionPillRadius: CGFloat = actionPillHeight / 2
    static let emptyStateHeight: CGFloat = 56
    static let minPlateHeight: CGFloat = 110
    static let maxPlateHeightFraction: CGFloat = 0.72
    static let maxPlateHeightCap: CGFloat = 660
    static let screenVerticalMargin: CGFloat = 80

    static func availableHeightCap(forVisibleHeight visibleHeight: CGFloat) -> CGFloat {
        let cap = min(visibleHeight * maxPlateHeightFraction, maxPlateHeightCap, visibleHeight - screenVerticalMargin)
        return max(minPlateHeight, cap)
    }

    let plateWidth: CGFloat
    let plateHeight: CGFloat
    let contentHeight: CGFloat
    let columns: Int
    let needsVerticalScroll: Bool

    static func compute(
        snapshot: RunningAppsSnapshot,
        availableHeight: CGFloat,
        hasNotice: Bool = false
    ) -> Self {
        let sections = visibleSectionRowCounts(for: snapshot)
        let totalVisibleEntries = sections.reduce(0, +)
        let columns = totalVisibleEntries > twoColumnThreshold ? 2 : 1
        let plateWidth = columns == 2 ? twoColumnPlateWidth : singleColumnPlateWidth

        let bodyHeight: CGFloat
        if sections.isEmpty {
            bodyHeight = emptyStateHeight + scrollBottomInset
        } else {
            var cardsHeight: CGFloat = 0
            for (index, entryCount) in sections.enumerated() {
                if index > 0 { cardsHeight += sectionSpacing }
                let rows = columns == 2 ? (entryCount + 1) / 2 : entryCount
                let rowsHeight = CGFloat(rows) * rowHeight + CGFloat(max(0, rows - 1)) * rowVerticalSpacing
                cardsHeight += cardPadding * 2 + cardHeaderHeight + cardHeaderBottomSpacing + rowsHeight
            }
            bodyHeight = scrollTopInset + cardsHeight + scrollBottomInset
        }

        let noticeBlockHeight = hasNotice ? (noticeTopSpacing + noticeHeight) : 0
        let desiredPlateHeight = ceil(topChromeInset + headerHeight + noticeBlockHeight + bodyHeight)
        let maxPlateHeight = max(minPlateHeight, floor(availableHeight))
        let clampedPlateHeight = min(desiredPlateHeight, maxPlateHeight)
        return Self(
            plateWidth: plateWidth,
            plateHeight: clampedPlateHeight,
            contentHeight: bodyHeight,
            columns: columns,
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

struct BackgroundStopNotice: Equatable, Sendable {
    let entryID: String
    let appName: String
}

@MainActor final class RunningAppsSceneModel: ObservableObject {
    @Published private(set) var snapshot: RunningAppsSnapshot
    @Published var style: TaskbarStyle
    @Published var columns: Int
    @Published var needsVerticalScroll: Bool
    @Published var optionKeyPressed = false
    @Published var confirmingQuitAll = false
    @Published private(set) var armedQuitAllTargets: [RunningAppEntry] = []
    @Published var stoppingEntryIDs: Set<String> = []
    @Published var backgroundStopNotice: BackgroundStopNotice?
    @Published private(set) var interactionResetToken = UUID()

    var iconProvider: ((RunningAppEntry) -> NSImage)?
    var contextMenuProvider: ((RunningAppEntry) -> AppMenu)?
    var onOpenApp: ((RunningAppEntry) -> Void)?
    var onQuitApp: ((RunningAppEntry, Bool) -> Void)?
    var onStopBackgroundApp: ((RunningAppEntry, Bool) -> Void)?
    var onQuitAllWindowless: (([RunningAppEntry]) -> Void)?
    var onOpenBackgroundActivitySettings: (() -> Void)?
    var onDismissBackgroundStopNotice: (() -> Void)?

    private var quitAllConfirmResetWork: DispatchWorkItem?

    init(snapshot: RunningAppsSnapshot, style: TaskbarStyle, columns: Int, needsVerticalScroll: Bool) {
        self.snapshot = snapshot
        self.style = style
        self.columns = columns
        self.needsVerticalScroll = needsVerticalScroll
    }

    deinit {
        quitAllConfirmResetWork?.cancel()
    }

    var countSummary: String {
        "\(snapshot.badgeCount)"
    }

    func icon(for entry: RunningAppEntry) -> NSImage {
        iconProvider?(entry) ?? TaskbarIconCache.fallbackApplicationIcon
    }

    func contextMenu(for entry: RunningAppEntry) -> AppMenu {
        contextMenuProvider?(entry) ?? AppMenu()
    }

    func updateSnapshot(_ next: RunningAppsSnapshot, columns: Int, needsVerticalScroll: Bool) {
        if snapshot != next {
            snapshot = next
        }
        if self.columns != columns {
            self.columns = columns
        }
        if self.needsVerticalScroll != needsVerticalScroll {
            self.needsVerticalScroll = needsVerticalScroll
        }
        let backgroundIDs = Set(next.background.map(\.id))
        let prunedStopping = stoppingEntryIDs.intersection(backgroundIDs)
        if prunedStopping != stoppingEntryIDs {
            stoppingEntryIDs = prunedStopping
        }
        if let notice = backgroundStopNotice, !backgroundIDs.contains(notice.entryID) {
            backgroundStopNotice = nil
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
        backgroundStopNotice = nil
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
                    .accessibilityAction(named: L10n.tr("Stop Running in Background")) {
                        onAction(false)
                    }
                    .accessibilityAction(named: L10n.tr("Force Stop")) {
                        onAction(true)
                    }
            } else {
                content
                    .accessibilityAction(named: L10n.fmt("Quit %@", entry.name)) {
                        onAction(false)
                    }
                    .accessibilityAction(named: L10n.fmt("Force Quit %@", entry.name)) {
                        onAction(true)
                    }
            }
        } else {
            content
        }
    }
}

@MainActor struct RunningAppRowView: View {
    let entry: RunningAppEntry
    let icon: NSImage
    let style: TaskbarStyle
    let optionKeyPressed: Bool
    let isStopping: Bool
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
    private var showKeptIndicator: Bool { entry.section == .noOpenWindows && entry.isSkippedOnQuitAll }

    private var actionTitle: String {
        if isBackground {
            return optionKeyPressed ? L10n.tr("Force Stop") : L10n.tr("Stop")
        }
        return optionKeyPressed ? L10n.tr("Force Quit") : L10n.tr("Quit")
    }

    private var actionAccessibilityLabel: String {
        if isBackground {
            return optionKeyPressed ? L10n.fmt("Force Stop %@", entry.name) : L10n.fmt("Stop %@", entry.name)
        }
        return optionKeyPressed ? L10n.fmt("Force Quit %@", entry.name) : L10n.fmt("Quit %@", entry.name)
    }

    var body: some View {
        let rowShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let destructive = optionKeyPressed
        let pillShape = Capsule(style: .continuous)
        let pillFill: Color = if destructive {
            Color(nsColor: .systemRed).opacity(actionHovered ? (dark ? 0.34 : 0.24) : (dark ? 0.24 : 0.15))
        } else if actionHovered {
            Color(nsColor: .systemRed).opacity(dark ? 0.22 : 0.13)
        } else {
            Color.primary.opacity(dark ? 0.13 : 0.08)
        }
        let glassRedOpacity: Double = if destructive {
            actionHovered ? (dark ? 0.28 : 0.20) : (dark ? 0.20 : 0.14)
        } else if actionHovered {
            dark ? 0.18 : 0.12
        } else {
            0
        }
        let pillForeground: Color = (destructive || actionHovered) ? Color(nsColor: .systemRed) : .primary
        let pillBorder: Color = if destructive {
            Color(nsColor: .systemRed).opacity(dark ? 0.55 : 0.45)
        } else if increasedContrast {
            Color.primary.opacity(0.45)
        } else {
            Color.primary.opacity(dark ? 0.12 : 0.08)
        }

        HStack(spacing: 6) {
            Button(action: onOpen) {
                HStack(spacing: 8) {
                    appIconView
                    Text(entry.name)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(isBackground ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(rowAccessibilityLabel)
            .accessibilityIdentifier("running-apps-row-\(entry.id)")
            .modifier(RowQuitAccessibilityActions(entry: entry, onAction: onAction))

            if isStopping && isBackground {
                Text(L10n.tr("Stopping…"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 9)
                    .frame(height: RunningAppsLayout.actionPillHeight)
                    .background(pillShape.fill(Color.primary.opacity(dark ? 0.10 : 0.06)))
                    .overlay(pillShape.strokeBorder(Color.primary.opacity(dark ? 0.12 : 0.08), lineWidth: 0.5))
                    .transition(.opacity)
                    .accessibilityLabel(L10n.tr("Stopping…"))
                    .accessibilityIdentifier("running-apps-stopping-\(entry.id)")
            } else if rowHovered && entry.canQuit {
                Button {
                    onAction(optionKeyPressed)
                } label: {
                    Text(actionTitle)
                        .font(.system(size: 11, weight: destructive ? .semibold : .medium))
                        .foregroundStyle(pillForeground)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .frame(height: RunningAppsLayout.actionPillHeight)
                        .background {
                            if style.usesLiquidGlass {
                                PreviewPlate(
                                    style: style,
                                    radius: RunningAppsLayout.actionPillRadius,
                                    interactive: true
                                )
                                .overlay(
                                    pillShape.fill(Color(nsColor: .systemRed).opacity(glassRedOpacity))
                                )
                            } else {
                                pillShape.fill(pillFill)
                            }
                        }
                        .overlay {
                            if !style.usesLiquidGlass {
                                pillShape.strokeBorder(pillBorder, lineWidth: 0.5)
                            }
                        }
                        .contentShape(pillShape)
                        .allowedDynamicRange(.standard)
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
                .accessibilityLabel(actionAccessibilityLabel)
                .accessibilityIdentifier("running-apps-action-\(entry.id)")
            } else if showKeptIndicator {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.70))
                    .padding(.trailing, 4)
                    .help(L10n.tr("Kept on Quit Windowless"))
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 6)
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
        Image(nsImage: icon)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: 24, height: 24)
            .opacity(isBackground ? 0.72 : 1)
            .accessibilityHidden(true)
    }

    static func accessibilityLabel(for entry: RunningAppEntry) -> String {
        var parts = [entry.name]
        if entry.section == .background {
            parts.append(L10n.tr("running in background"))
        } else if entry.section == .noOpenWindows && entry.isSkippedOnQuitAll {
            parts.append(L10n.tr("kept on quit windowless"))
        }
        if entry.isFrontmost {
            parts.append(L10n.tr("active"))
        }
        return parts.joined(separator: ", ")
    }

    private var rowAccessibilityLabel: String {
        Self.accessibilityLabel(for: entry)
    }
}

@MainActor private struct RunningAppsPlateView: View {
    @ObservedObject var model: RunningAppsSceneModel

    var body: some View {
        let inset = PreviewChrome.shadowInset
        PreviewPlate(
            style: model.style,
            radius: CGFloat(PreviewLayout.plateCornerRadius),
            brightenedLightSurface: false
        )
        .shadow(color: .black.opacity(model.style.dark ? 0.24 : 0.16), radius: 12, y: 3)
        .padding(inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor struct RunningAppsPopoverView: View {
    private static let twoColumnGrid = [
        GridItem(.flexible(), spacing: RunningAppsLayout.gridHorizontalSpacing),
        GridItem(.flexible(), spacing: RunningAppsLayout.gridHorizontalSpacing),
    ]

    @ObservedObject var model: RunningAppsSceneModel
    @State private var quitAllHovered = false
    @State private var shadowFraction: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var dark: Bool { model.style.dark }
    private var increasedContrast: Bool { !model.style.usesLiquidGlass && contrast == .increased }

    var body: some View {
        let inset = PreviewChrome.shadowInset
        let plateShape = RoundedRectangle(cornerRadius: CGFloat(PreviewLayout.plateCornerRadius), style: .continuous)

        VStack(spacing: 0) {
            header
                .padding(.top, RunningAppsLayout.topChromeInset)
                .padding(.horizontal, RunningAppsLayout.contentLeadingInset)

            if let notice = model.backgroundStopNotice {
                backgroundStopNoticeView(notice)
                    .padding(.top, RunningAppsLayout.noticeTopSpacing)
                    .padding(.horizontal, RunningAppsLayout.contentLeadingInset)
            }

            if isEmpty {
                emptyState
                    .padding(.horizontal, RunningAppsLayout.contentLeadingInset)
                    .padding(.bottom, RunningAppsLayout.scrollBottomInset)
            } else {
                sectionsList
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipShape(plateShape)
        .padding(inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var isEmpty: Bool {
        let s = model.snapshot
        return (!s.hasWindowAccess || s.noOpenWindows.isEmpty) && s.running.isEmpty && s.background.isEmpty
    }

    private var header: some View {
        let pillShape = Capsule(style: .continuous)
        let pillFill = dark ? Color.white.opacity(0.11) : Color.black.opacity(0.065)
        let pillBorder = increasedContrast
            ? Color.primary.opacity(0.45)
            : (dark ? Color.white.opacity(0.12) : Color.black.opacity(0.06))
        let pillText = increasedContrast
            ? Color.primary
            : Color(white: dark ? 0.90 : 0.24)

        return HStack(alignment: .center, spacing: 6) {
            Text(L10n.tr("Running Apps"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Text(model.countSummary)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(model.style.usesLiquidGlass ? Color.primary : pillText)
                .lineLimit(1)
                .padding(.horizontal, 6.5)
                .frame(minWidth: 20)
                .frame(height: 20)
                .background {
                    if model.style.usesLiquidGlass {
                        PreviewPlate(
                            style: model.style,
                            radius: 10,
                            brightenedLightSurface: false
                        )
                    } else {
                        pillShape.fill(pillFill)
                    }
                }
                .overlay {
                    if !model.style.usesLiquidGlass {
                        pillShape.strokeBorder(pillBorder, lineWidth: 0.5)
                    }
                }
                .allowedDynamicRange(.standard)
                .accessibilityIdentifier("running-apps-count-summary")

            Spacer(minLength: 6)

            if !model.snapshot.quitAllTargets.isEmpty {
                quitWindowlessButton(count: model.snapshot.quitAllTargets.count)
            }
        }
        .padding(.horizontal, 4)
        .frame(height: RunningAppsLayout.headerHeight)
    }

    private func backgroundStopNoticeView(_ notice: BackgroundStopNotice) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let fill = Color(nsColor: .systemOrange).opacity(dark ? 0.16 : 0.11)
        let border = Color(nsColor: .systemOrange).opacity(increasedContrast ? 0.70 : (dark ? 0.36 : 0.30))

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .systemOrange))
                    .accessibilityHidden(true)

                Text(L10n.fmt("Could not stop “%@”", notice.appName))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Button {
                    model.onDismissBackgroundStopNotice?()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("Dismiss"))
                .accessibilityIdentifier("running-apps-stop-notice-dismiss")
            }

            Button {
                model.onOpenBackgroundActivitySettings?()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 10, weight: .medium))
                    Text(L10n.tr("Background Activity Settings…"))
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .foregroundStyle(Color(nsColor: .controlAccentColor))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("running-apps-stop-notice-settings")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: RunningAppsLayout.noticeHeight)
        .background(shape.fill(fill))
        .overlay(shape.strokeBorder(border, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("running-apps-stop-notice")
    }

    private var emptyState: some View {
        Text(L10n.tr("No running apps"))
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
        let trailingInset = model.needsVerticalScroll
            ? RunningAppsLayout.contentTrailingScrollInset
            : RunningAppsLayout.contentTrailingInset

        let shadowRoom = RunningAppsLayout.topChromeInset + RunningAppsLayout.headerHeight
        let glass = model.style.usesLiquidGlass

        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: RunningAppsLayout.sectionSpacing) {
                if showWindowless {
                    sectionCard(title: L10n.tr("No Open Windows"), entries: s.noOpenWindows)
                }

                if showRunning {
                    sectionCard(title: L10n.tr("With Windows"), entries: s.running)
                }

                if showBackground {
                    sectionCard(title: L10n.tr("Running in Background"), entries: s.background)
                }
            }
            .padding(.top, RunningAppsLayout.scrollTopInset)
            .padding(.bottom, RunningAppsLayout.scrollBottomInset)
            .padding(.leading, RunningAppsLayout.contentLeadingInset)
            .padding(.trailing, trailingInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Close the shadow allowance as the first card crosses its top inset.
            .onGeometryChange(for: CGFloat.self) { proxy in
                let offset = -proxy.frame(in: .scrollView).minY
                return 1 - min(max(offset / RunningAppsLayout.scrollTopInset, 0), 1)
            } action: { fraction in
                shadowFraction = fraction
            }
        }
        .scrollDisabled(!model.needsVerticalScroll)
        .scrollIndicators(model.needsVerticalScroll ? .automatic : .hidden)
        .scrollClipDisabled(glass)
        .clipShape(Rectangle().inset(by: glass ? -shadowRoom * shadowFraction : 0))
    }

    private func sectionCard(title: String, entries: [RunningAppEntry]) -> some View {
        let cardShape = RoundedRectangle(cornerRadius: RunningAppsLayout.cardCornerRadius, style: .continuous)
        let cardFill = dark ? Color.white.opacity(0.06) : Color.black.opacity(0.035)
        let cardBorder = increasedContrast
            ? Color.primary.opacity(0.35)
            : (dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))

        return VStack(alignment: .leading, spacing: RunningAppsLayout.cardHeaderBottomSpacing) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(entries.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 4)
            .frame(height: RunningAppsLayout.cardHeaderHeight)

            if model.columns == 2 {
                LazyVGrid(
                    columns: Self.twoColumnGrid,
                    alignment: .leading,
                    spacing: RunningAppsLayout.rowVerticalSpacing
                ) {
                    ForEach(entries) { entry in
                        rowView(for: entry)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: RunningAppsLayout.rowVerticalSpacing) {
                    ForEach(entries) { entry in
                        rowView(for: entry)
                    }
                }
            }
        }
        .padding(RunningAppsLayout.cardPadding)
        .background {
            if model.style.usesLiquidGlass {
                PreviewPlate(
                    style: model.style,
                    radius: RunningAppsLayout.cardCornerRadius,
                    brightenedLightSurface: false
                )
            } else {
                cardShape.fill(cardFill)
            }
        }
        .overlay {
            if !model.style.usesLiquidGlass {
                cardShape.strokeBorder(cardBorder, lineWidth: 0.5)
            }
        }
    }

    private func rowView(for entry: RunningAppEntry) -> some View {
        RunningAppRowView(
            entry: entry,
            icon: model.icon(for: entry),
            style: model.style,
            optionKeyPressed: model.optionKeyPressed,
            isStopping: model.stoppingEntryIDs.contains(entry.id),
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

    private func quitWindowlessButton(count: Int) -> some View {
        let confirming = model.confirmingQuitAll
        let displayCount = confirming ? model.armedQuitAllTargets.count : count
        let pillShape = Capsule(style: .continuous)
        let fill: Color = if confirming {
            Color(nsColor: .systemRed).opacity(quitAllHovered ? (dark ? 0.34 : 0.24) : (dark ? 0.24 : 0.16))
        } else {
            Color.primary.opacity(quitAllHovered ? (dark ? 0.14 : 0.09) : (dark ? 0.09 : 0.055))
        }
        let glassRedOpacity: Double = if confirming {
            quitAllHovered ? (dark ? 0.28 : 0.20) : (dark ? 0.20 : 0.14)
        } else if quitAllHovered {
            dark ? 0.18 : 0.12
        } else {
            0
        }
        let foreground: Color = if confirming {
            Color(nsColor: .systemRed)
        } else if model.style.usesLiquidGlass {
            quitAllHovered ? Color(nsColor: .systemRed) : .primary
        } else {
            quitAllHovered ? .primary : .secondary
        }
        let border: Color = if confirming {
            Color(nsColor: .systemRed).opacity(dark ? 0.52 : 0.44)
        } else if increasedContrast {
            Color.primary.opacity(0.45)
        } else {
            Color.primary.opacity(dark ? 0.12 : 0.08)
        }

        return Button {
            model.handleQuitAllTap()
        } label: {
            Text(confirming ? L10n.fmt("Confirm (%lld)", displayCount) : L10n.tr("Quit Windowless"))
                .font(.system(size: 11, weight: confirming ? .semibold : .medium))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 9)
                .frame(height: RunningAppsLayout.actionPillHeight)
                .background {
                    if model.style.usesLiquidGlass {
                        PreviewPlate(
                            style: model.style,
                            radius: RunningAppsLayout.actionPillRadius,
                            interactive: true
                        )
                        .overlay(
                            pillShape.fill(Color(nsColor: .systemRed).opacity(glassRedOpacity))
                        )
                    } else {
                        pillShape.fill(fill)
                    }
                }
                .overlay {
                    if !model.style.usesLiquidGlass {
                        pillShape.strokeBorder(border, lineWidth: 0.5)
                    }
                }
                .contentShape(pillShape)
                .allowedDynamicRange(.standard)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if reduceMotion {
                quitAllHovered = inside
            } else {
                withAnimation(.easeOut(duration: 0.10)) { quitAllHovered = inside }
            }
        }
        .accessibilityLabel(confirming ? L10n.fmt("Confirm quitting %lld windowless apps", displayCount) : L10n.tr("Quit windowless apps"))
        .accessibilityIdentifier(confirming ? "running-apps-quit-all-confirm" : "running-apps-quit-all")
    }
}

/// Host SwiftUI popover inside an AppKit container for WindowServer hit testing and CA motion.
@MainActor final class RunningAppsChrome: NSView {
    static let motionBottomSlack: CGFloat = 10

    let model: RunningAppsSceneModel
    private let presentationContainer = NSView()
    private let plateHost: NSHostingView<RunningAppsPlateView>
    private let contentHost: NSHostingView<RunningAppsPopoverView>

    init(frame: CGRect, model: RunningAppsSceneModel) {
        self.model = model
        plateHost = NSHostingView(rootView: RunningAppsPlateView(model: model))
        plateHost.sizingOptions = []
        contentHost = NSHostingView(rootView: RunningAppsPopoverView(model: model))
        contentHost.sizingOptions = []
        super.init(frame: frame)
        setAccessibilityElement(false)
        wantsLayer = true
        clipsToBounds = false
        presentationContainer.setAccessibilityElement(false)
        presentationContainer.wantsLayer = true
        presentationContainer.clipsToBounds = false
        presentationContainer.autoresizingMask = []
        plateHost.wantsLayer = true
        plateHost.clipsToBounds = false
        plateHost.autoresizingMask = []
        contentHost.wantsLayer = true
        contentHost.clipsToBounds = false
        contentHost.autoresizingMask = []
        presentationContainer.addSubview(plateHost)
        presentationContainer.addSubview(contentHost)
        layoutHost()
        addSubview(presentationContainer)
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
        if presentationContainer.frame != targetFrame {
            presentationContainer.frame = targetFrame
        }
        let innerBounds = NSRect(origin: .zero, size: targetFrame.size)
        if plateHost.frame != innerBounds {
            plateHost.frame = innerBounds
        }
        if contentHost.frame != innerBounds {
            contentHost.frame = innerBounds
        }
    }

    var presentationMotionState: (opacity: Float, translationY: CGFloat) {
        guard let layer = presentationContainer.layer else { return (1, 0) }
        let source = layer.presentation() ?? layer
        return (source.opacity, source.transform.m42)
    }

    func setPresentationPose(opacity: Float, translationY: CGFloat) {
        guard let layer = presentationContainer.layer else { return }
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
        guard let layer = presentationContainer.layer else { return }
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

    func animateCrossHandoffContentFadeIn() {
        HoverPopoverMotion.animateContentHandoffFadeIn(on: contentHost.layer)
    }

    func clearCrossHandoffContentFade() {
        HoverPopoverMotion.clearContentHandoffFade(on: contentHost.layer)
    }

    func applyStyle(_ style: TaskbarStyle) {
        if model.style != style {
            model.style = style
        }
    }

    func resetTransientPresentationState() {
        clearCrossHandoffContentFade()
        model.resetTransientPresentationState()
    }
}
