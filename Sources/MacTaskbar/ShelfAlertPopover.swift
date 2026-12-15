import AppKit
import SwiftUI
import TaskbarCore

struct SetupAlertItem: Identifiable, Equatable {
    let id: SetupAlertID
    let symbol: String
    let title: String
    let severity: SetupAlertSeverity
    let summary: String
    let actionTitle: String

    static func build(
        from ids: [SetupAlertID],
        accessibilityName: String = WindowControlPermission.name,
        systemOpeningName: String? = ShelfGestureSystemSettings.read().openingName,
        appPanelConflict: Bool = false,
        windowGestureConflict: Bool = false,
        windowGestureFingers: Int = 4,
        canLaunchRectangle: Bool = false,
        rectangleOnlyInMacOSMode: Bool = false,
        windowGestureNeedsRecovery: Bool = false,
        appPanelNeedsRecovery: Bool = false
    ) -> [SetupAlertItem] {
        ids.map { id in
            switch id {
            case .accessibility:
                return SetupAlertItem(
                    id: id,
                    symbol: "hand.raised.fill",
                    title: accessibilityName,
                    severity: .required,
                    summary: "Needed for windows, work area, shortcuts, and gestures.",
                    actionTitle: "Open Settings"
                )
            case .screenRecording:
                return SetupAlertItem(
                    id: id,
                    symbol: "rectangle.on.rectangle",
                    title: "Screen Recording",
                    severity: .optional,
                    summary: "Needed for hover window previews on taskbar items.",
                    actionTitle: "Open Settings"
                )
            case .trackpadGestureConflict:
                let systemName = systemOpeningName ?? "Launchpad"
                let summary: String
                if appPanelConflict && windowGestureConflict {
                    summary = "System gestures override App Panel pinch and \(windowGestureFingers)-finger window swipe."
                } else if windowGestureConflict {
                    summary = "macOS is using \(windowGestureFingers)-finger gestures configured for window swipes."
                } else {
                    summary = "System \"\(systemName)\" pinch gesture overrides App Panel."
                }
                return SetupAlertItem(
                    id: id,
                    symbol: "hand.draw",
                    title: "Trackpad Gesture",
                    severity: .optional,
                    summary: summary,
                    actionTitle: "Trackpad Settings"
                )
            case .windowGestureEngine:
                let summary: String
                if canLaunchRectangle {
                    summary = "Open Rectangle to use your configured window swipe actions."
                } else if rectangleOnlyInMacOSMode {
                    summary = "Switch Snap with to Automatic or Rectangle, or change Rectangle-only directions."
                } else {
                    summary = "Install Rectangle or select macOS Window Tiling actions in Gestures settings."
                }
                return SetupAlertItem(
                    id: id,
                    symbol: "rectangle.split.2x2",
                    title: "Window Gestures",
                    severity: .optional,
                    summary: summary,
                    actionTitle: canLaunchRectangle ? "Open Rectangle" : "Gesture Settings"
                )
            case .loginItemsApproval:
                return SetupAlertItem(
                    id: id,
                    symbol: "person.crop.circle.badge.exclamationmark",
                    title: "Login Items",
                    severity: .optional,
                    summary: "Approve Mac Taskbar in Login Items to start at login.",
                    actionTitle: "Login Items"
                )
            case .inputRecovery:
                let title: String
                let summary: String
                if windowGestureNeedsRecovery && !appPanelNeedsRecovery {
                    title = "Window Gestures"
                    summary = "Window swipe gesture capture needs reconnection."
                } else if windowGestureNeedsRecovery && appPanelNeedsRecovery {
                    title = "Shortcuts & Gestures"
                    summary = "App Panel inputs and window swipe gestures need reconnection."
                } else {
                    title = "App Panel Inputs"
                    summary = "Global shortcut or pinch gesture needs reconnection."
                }
                return SetupAlertItem(
                    id: id,
                    symbol: "arrow.clockwise.circle",
                    title: title,
                    severity: .optional,
                    summary: summary,
                    actionTitle: "Reconnect"
                )
            }
        }
    }
}

@MainActor private final class ShelfAlertPopoverState: ObservableObject {
    @Published var alerts: [SetupAlertItem] = []
    @Published var usesLiquidGlass = false
}

@MainActor private struct ShelfAlertPopoverView: View {
    @ObservedObject var state: ShelfAlertPopoverState
    let onAction: (SetupAlertID) -> Void
    let onIgnore: (SetupAlertID) -> Void
    let onIgnoreAll: () -> Void
    let onOpenSettings: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let dark = colorScheme == .dark
        let content = VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Setup & Permissions")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Ignore All", action: onIgnoreAll)
                    .buttonStyle(.borderless)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("shelf-alert-ignore-all")
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Divider().opacity(0.6)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(state.alerts) { alert in
                        row(alert, dark: dark)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .frame(maxHeight: 280)

            Divider().opacity(0.6)

            Button(action: onOpenSettings) {
                HStack(spacing: 6) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11.5))
                    Text("Open Setup in Settings…")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .accessibilityIdentifier("shelf-alert-open-settings")
        }
        .frame(width: 344)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shelf-alert-popover")

        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if #available(macOS 26.0, *), state.usesLiquidGlass {
            content
                .glassEffect(.regular, in: shape)
                .overlay(shape.stroke(Color.primary.opacity(dark ? 0.14 : 0.08), lineWidth: 0.5).allowsHitTesting(false))
        } else {
            content
                .background {
                    shape.fill(opaque ? Color(nsColor: .windowBackgroundColor) : (dark ? Color(white: 0.14).opacity(0.92) : Color.white.opacity(0.92)))
                        .background(in: shape)
                }
                .overlay(shape.stroke(Color.primary.opacity(dark ? 0.16 : 0.10), lineWidth: 0.5).allowsHitTesting(false))
        }
    }

    private func row(_ alert: SetupAlertItem, dark: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: alert.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(alert.severity == .required ? Color.orange : Color.accentColor)
                    .frame(width: 18, height: 18)
                Text(alert.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Text(alert.severity.title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(alert.severity == .required ? Color.orange : Color.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().fill(
                            alert.severity == .required
                                ? Color.orange.opacity(dark ? 0.22 : 0.14)
                                : Color.primary.opacity(dark ? 0.10 : 0.06)
                        )
                    )
                Spacer(minLength: 4)
                Button("Ignore") { onIgnore(alert.id) }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("shelf-alert-ignore-\(alert.id.rawValue)")
            }
            HStack(alignment: .center, spacing: 8) {
                Text(alert.summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(alert.actionTitle) { onAction(alert.id) }
                    .controlSize(.small)
                    .accessibilityIdentifier("shelf-alert-action-\(alert.id.rawValue)")
            }
            .padding(.leading, 26)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(dark ? 0.06 : 0.04))
        )
    }
}

@MainActor private final class ShelfAlertPopoverHost: NSHostingView<ShelfAlertPopoverView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor final class ShelfAlertPopover {
    private let state = ShelfAlertPopoverState()
    private var panel: NSPanel?
    private weak var parentPanel: NSPanel?
    private var host: ShelfAlertPopoverHost?
    private var lastAnchorInParent: NSRect = .zero

    var onAction: ((SetupAlertID) -> Void)?
    var onIgnore: ((SetupAlertID) -> Void)?
    var onIgnoreAll: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    var isShown: Bool { panel?.isVisible == true }

    func show(
        anchoredTo anchorScreenRect: NSRect,
        in parent: NSPanel,
        alerts: [SetupAlertItem],
        usesLiquidGlass: Bool,
        appearance: NSAppearance?
    ) {
        guard !alerts.isEmpty else { dismiss(); return }
        state.alerts = alerts
        state.usesLiquidGlass = usesLiquidGlass
        parentPanel = parent
        lastAnchorInParent = parent.convertFromScreen(anchorScreenRect)

        let p = ensurePanel()
        p.appearance = appearance
        resizeAndPosition(p, anchorScreenRect: anchorScreenRect, parent: parent)
        if p.parent !== parent {
            parent.addChildWindow(p, ordered: .above)
        }
        p.orderFront(nil)
    }

    func update(alerts: [SetupAlertItem], usesLiquidGlass: Bool, appearance: NSAppearance?) {
        guard !alerts.isEmpty else { dismiss(); return }
        state.alerts = alerts
        state.usesLiquidGlass = usesLiquidGlass
        guard let p = panel, p.isVisible, let parent = parentPanel else { return }
        p.appearance = appearance
        let anchorScreenRect = parent.convertToScreen(lastAnchorInParent)
        resizeAndPosition(p, anchorScreenRect: anchorScreenRect, parent: parent)
    }

    func dismiss() {
        guard let p = panel else { return }
        if let parent = p.parent {
            parent.removeChildWindow(p)
        }
        p.orderOut(nil)
        parentPanel = nil
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 344, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.isFloatingPanel = true
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
        p.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        p.animationBehavior = .none
        let h = ShelfAlertPopoverHost(rootView: ShelfAlertPopoverView(
            state: state,
            onAction: { [weak self] id in self?.onAction?(id) },
            onIgnore: { [weak self] id in self?.onIgnore?(id) },
            onIgnoreAll: { [weak self] in self?.onIgnoreAll?() },
            onOpenSettings: { [weak self] in self?.onOpenSettings?() }
        ))
        h.sizingOptions = []
        p.contentView = h
        host = h
        panel = p
        return p
    }

    private func resizeAndPosition(_ p: NSPanel, anchorScreenRect: NSRect, parent: NSPanel) {
        guard let host else { return }
        host.layoutSubtreeIfNeeded()
        let fitting = host.fittingSize
        let size = NSSize(width: max(320, fitting.width), height: min(380, max(120, fitting.height)))
        let gap: CGFloat = 8
        let containerFrame = parent.screen?.visibleFrame ?? parent.frame
        let centeredX = anchorScreenRect.midX - size.width / 2
        let minX = max(containerFrame.minX + 8, parent.frame.minX + 12)
        let maxX = min(containerFrame.maxX - size.width - 8, parent.frame.maxX - size.width - 12)
        let x = minX <= maxX ? min(maxX, max(minX, centeredX)) : centeredX
        let y = anchorScreenRect.minY - gap - size.height
        p.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
        host.frame = NSRect(origin: .zero, size: size)
    }
}
