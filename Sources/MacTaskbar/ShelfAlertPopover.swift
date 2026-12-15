import AppKit
import QuartzCore
import SwiftUI
import TaskbarCore

@MainActor final class ShelfAlertPopoverPanel: NSPanel {
    var prefersActiveGlass = false
}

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
                    summary: "Required for windows, shortcuts, and gestures.",
                    actionTitle: "Open Settings"
                )
            case .screenRecording:
                return SetupAlertItem(
                    id: id,
                    symbol: "rectangle.on.rectangle",
                    title: "Screen Recording",
                    severity: .optional,
                    summary: "Needed for taskbar hover window previews.",
                    actionTitle: "Open Settings"
                )
            case .trackpadGestureConflict:
                let systemName = systemOpeningName ?? "Launchpad"
                let summary: String
                if appPanelConflict && windowGestureConflict {
                    summary = "System gestures override App Panel and \(windowGestureFingers)-finger swipes."
                } else if windowGestureConflict {
                    summary = "macOS uses \(windowGestureFingers)-finger gestures for system actions."
                } else {
                    summary = "System \"\(systemName)\" pinch overrides App Panel."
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
                    summary = "Launch Rectangle to enable configured swipe actions."
                } else if rectangleOnlyInMacOSMode {
                    summary = "Switch Snap with to Rectangle or change actions."
                } else {
                    summary = "Install Rectangle or select macOS Window Tiling actions."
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
                    summary = "Keyboard shortcuts and trackpad gestures need reconnection."
                } else {
                    title = "Shortcuts & Gestures"
                    summary = "Global keyboard shortcuts or pinch gesture need reconnection."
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

@MainActor private struct ShelfAlertRowView: View {
    let alert: SetupAlertItem
    let dark: Bool
    let onAction: (SetupAlertID) -> Void
    let onIgnore: (SetupAlertID) -> Void
    @State private var rowHovered = false
    @State private var closeHovered = false
    @FocusState private var closeFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: alert.symbol)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(alert.severity == .required ? Color.orange : Color.accentColor)
                    .frame(width: 18, height: 18)

                Text(alert.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)

                if alert.severity == .required {
                    Text(alert.severity.title)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(Color.orange.opacity(dark ? 0.22 : 0.14))
                        )
                }

                Spacer(minLength: 4)

                Button {
                    onIgnore(alert.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(closeHovered ? Color.primary : Color.secondary)
                        .frame(width: 18, height: 18)
                        .background(
                            Circle().fill(Color.primary.opacity(closeHovered ? (dark ? 0.14 : 0.08) : 0))
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .focused($closeFocused)
                .opacity(rowHovered || closeHovered || closeFocused ? 1 : 0)
                .onHover { inside in
                    closeHovered = inside
                }
                .help("Ignore")
                .accessibilityLabel("Ignore \(alert.title)")
                .accessibilityIdentifier("shelf-alert-ignore-\(alert.id.rawValue)")
            }

            Text(alert.summary)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 26)
                .padding(.top, 4)

            Button(alert.actionTitle) {
                onAction(alert.id)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.leading, 26)
            .padding(.top, 8)
            .accessibilityIdentifier("shelf-alert-action-\(alert.id.rawValue)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityAction(named: "Ignore") {
            onIgnore(alert.id)
        }
        .onHover { inside in
            if reduceMotion {
                rowHovered = inside
            } else {
                withAnimation(.easeOut(duration: 0.12)) {
                    rowHovered = inside
                }
            }
        }
    }
}

@MainActor private struct ShelfAlertPopoverView: View {
    @ObservedObject var state: ShelfAlertPopoverState
    let onAction: (SetupAlertID) -> Void
    let onIgnore: (SetupAlertID) -> Void
    let onIgnoreAll: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let dark = colorScheme == .dark
        let content = VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Action Center")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if state.alerts.count >= 2 {
                    Button("Ignore All", action: onIgnoreAll)
                        .buttonStyle(.borderless)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("shelf-alert-ignore-all")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 6)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(state.alerts.enumerated()), id: \.element.id) { index, alert in
                        if index > 0 {
                            Divider()
                                .opacity(0.35)
                                .padding(.leading, 40)
                                .padding(.trailing, 14)
                        }
                        ShelfAlertRowView(
                            alert: alert,
                            dark: dark,
                            onAction: onAction,
                            onIgnore: onIgnore
                        )
                    }
                }
                .padding(.bottom, 6)
            }
            .frame(maxHeight: 300)
        }
        .frame(width: ShelfAlertPopover.cardWidth)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shelf-alert-popover")

        styledCard(content, dark: dark)
            .padding(ShelfAlertPopover.shadowInset)
    }

    @ViewBuilder
    private func styledCard<Content: View>(_ content: Content, dark: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if #available(macOS 26.0, *), state.usesLiquidGlass {
            let veil = opaque
                ? Color(nsColor: .windowBackgroundColor)
                : (dark ? Color(white: 0.13).opacity(0.68) : Color.white.opacity(0.72))
            content
                .clipShape(shape)
                .background {
                    Color.clear
                        .glassEffect(.regular, in: shape)
                        .overlay {
                            shape.fill(veil).allowedDynamicRange(.standard)
                        }
                        .shadow(color: .black.opacity(dark ? 0.32 : 0.16), radius: 14, y: 5)
                }
                .overlay(shape.stroke(Color.primary.opacity(dark ? 0.14 : 0.10), lineWidth: 0.5).allowsHitTesting(false))
                .environment(\.controlActiveState, .active)
        } else {
            let fill = opaque
                ? Color(nsColor: .windowBackgroundColor)
                : (dark ? Color(white: 0.14).opacity(0.95) : Color.white.opacity(0.95))
            content
                .clipShape(shape)
                .background {
                    shape.fill(fill)
                        .background(.ultraThinMaterial, in: shape)
                        .shadow(color: .black.opacity(dark ? 0.32 : 0.16), radius: 14, y: 5)
                }
                .overlay(shape.stroke(Color.primary.opacity(dark ? 0.16 : 0.10), lineWidth: 0.5).allowsHitTesting(false))
        }
    }
}

@MainActor private final class ShelfAlertPopoverHost: NSHostingView<ShelfAlertPopoverView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor final class ShelfAlertPopover {
    static let cardWidth: CGFloat = 328
    static let shadowInset: CGFloat = 24

    private let state = ShelfAlertPopoverState()
    private var panel: ShelfAlertPopoverPanel?
    private var containerView: NSView?
    private weak var parentPanel: NSPanel?
    private var host: ShelfAlertPopoverHost?
    private var lastAnchorInParent: NSRect = .zero
    private var lastPivotX: CGFloat = shadowInset + cardWidth / 2
    private var motionWork: DispatchWorkItem?
    private var isDismissing = false

    var onAction: ((SetupAlertID) -> Void)?
    var onIgnore: ((SetupAlertID) -> Void)?
    var onIgnoreAll: (() -> Void)?

    var window: NSPanel? { panel }
    var isShown: Bool { panel?.isVisible == true && !isDismissing }

    func containsScreenPoint(_ point: NSPoint) -> Bool {
        guard let panel, panel.isVisible else { return false }
        return panel.frame.insetBy(dx: Self.shadowInset, dy: Self.shadowInset).contains(point)
    }

    func show(
        anchoredTo anchorScreenRect: NSRect,
        in parent: NSPanel,
        alerts: [SetupAlertItem],
        usesLiquidGlass: Bool,
        appearance: NSAppearance?
    ) {
        guard !alerts.isEmpty else {
            dismiss(animated: false)
            return
        }
        let wasVisible = panel?.isVisible == true
        let wasDismissing = isDismissing
        motionWork?.cancel()
        motionWork = nil
        isDismissing = false

        state.alerts = alerts
        state.usesLiquidGlass = usesLiquidGlass
        parentPanel = parent
        lastAnchorInParent = parent.convertFromScreen(anchorScreenRect)

        let p = ensurePanel()
        p.prefersActiveGlass = usesLiquidGlass
        p.appearance = appearance
        p.ignoresMouseEvents = false
        resizeAndPosition(p, anchorScreenRect: anchorScreenRect, parent: parent)
        if p.parent !== parent {
            parent.addChildWindow(p, ordered: .above)
        }

        if wasVisible && !wasDismissing {
            p.orderFront(nil)
            return
        }

        guard let layer = host?.layer else {
            p.orderFront(nil)
            return
        }

        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let pivot = CGPoint(x: lastPivotX, y: max(Self.shadowInset, (host?.bounds.height ?? 0) - Self.shadowInset))
        let interrupted = wasDismissing ? (layer.presentation() ?? layer) : nil
        let startOpacity: Float = interrupted?.opacity ?? 0
        let startTransform: CATransform3D = interrupted?.transform
            ?? (reduced ? CATransform3DIdentity : Self.anchoredTransform(scale: 0.94, translateY: 6, pivot: pivot))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: "action-center-opacity")
        layer.removeAnimation(forKey: "action-center-transform")
        layer.opacity = startOpacity
        layer.transform = startTransform
        CATransaction.commit()

        p.orderFront(nil)

        let duration: TimeInterval = reduced ? 0.10 : 0.18
        let timing = reduced
            ? CAMediaTimingFunction(name: .easeOut)
            : CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 1
        layer.transform = CATransform3DIdentity
        CATransaction.commit()

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = startOpacity
        opacityAnim.toValue = Float(1)
        opacityAnim.duration = duration
        opacityAnim.timingFunction = timing
        opacityAnim.fillMode = .both
        opacityAnim.isRemovedOnCompletion = true
        ShelfMotionRate.configure(opacityAnim)
        layer.add(opacityAnim, forKey: "action-center-opacity")

        if !reduced {
            let transformAnim = CABasicAnimation(keyPath: "transform")
            transformAnim.fromValue = NSValue(caTransform3D: startTransform)
            transformAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            transformAnim.duration = duration
            transformAnim.timingFunction = timing
            transformAnim.fillMode = .both
            transformAnim.isRemovedOnCompletion = true
            ShelfMotionRate.configure(transformAnim)
            layer.add(transformAnim, forKey: "action-center-transform")
        }
    }

    func update(alerts: [SetupAlertItem], usesLiquidGlass: Bool, appearance: NSAppearance?) {
        guard !alerts.isEmpty else {
            dismiss(animated: true)
            return
        }
        state.alerts = alerts
        state.usesLiquidGlass = usesLiquidGlass
        guard let p = panel, p.isVisible, !isDismissing, let parent = parentPanel else { return }
        p.prefersActiveGlass = usesLiquidGlass
        p.appearance = appearance
        let anchorScreenRect = parent.convertToScreen(lastAnchorInParent)
        resizeAndPosition(p, anchorScreenRect: anchorScreenRect, parent: parent)
    }

    func dismiss(animated: Bool = true) {
        if isDismissing && animated && panel?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            return
        }
        motionWork?.cancel()
        motionWork = nil
        guard let p = panel else {
            parentPanel = nil
            isDismissing = false
            return
        }
        if !p.isVisible || !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            finishDismiss(p)
            return
        }

        isDismissing = true
        p.ignoresMouseEvents = true

        guard let layer = host?.layer else {
            finishDismiss(p)
            return
        }

        let pivot = CGPoint(x: lastPivotX, y: max(Self.shadowInset, (host?.bounds.height ?? 0) - Self.shadowInset))
        let targetTransform = Self.anchoredTransform(scale: 0.96, translateY: 5, pivot: pivot)
        let presentation = layer.presentation() ?? layer
        let fromOpacity = presentation.opacity
        let fromTransform = presentation.transform
        let duration: TimeInterval = 0.13
        let timing = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.8, 0.4)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: "action-center-opacity")
        layer.removeAnimation(forKey: "action-center-transform")
        layer.opacity = 0
        layer.transform = targetTransform
        CATransaction.commit()

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = fromOpacity
        opacityAnim.toValue = Float(0)
        opacityAnim.duration = duration
        opacityAnim.timingFunction = timing
        opacityAnim.fillMode = .both
        opacityAnim.isRemovedOnCompletion = true
        ShelfMotionRate.configure(opacityAnim)
        layer.add(opacityAnim, forKey: "action-center-opacity")

        let transformAnim = CABasicAnimation(keyPath: "transform")
        transformAnim.fromValue = NSValue(caTransform3D: fromTransform)
        transformAnim.toValue = NSValue(caTransform3D: targetTransform)
        transformAnim.duration = duration
        transformAnim.timingFunction = timing
        transformAnim.fillMode = .both
        transformAnim.isRemovedOnCompletion = true
        ShelfMotionRate.configure(transformAnim)
        layer.add(transformAnim, forKey: "action-center-transform")

        let work = DispatchWorkItem { [weak self, weak p] in
            guard let self, let p, self.isDismissing else { return }
            self.motionWork = nil
            self.finishDismiss(p)
        }
        motionWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    private func finishDismiss(_ p: ShelfAlertPopoverPanel) {
        isDismissing = false
        if let parent = p.parent {
            parent.removeChildWindow(p)
        }
        p.orderOut(nil)
        p.ignoresMouseEvents = false
        parentPanel = nil
        if let layer = host?.layer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAnimation(forKey: "action-center-opacity")
            layer.removeAnimation(forKey: "action-center-transform")
            layer.opacity = 1
            layer.transform = CATransform3DIdentity
            CATransaction.commit()
        }
    }

    private func ensurePanel() -> ShelfAlertPopoverPanel {
        if let panel { return panel }
        _ = TaskbarGlassAppearance.isAlertPopoverInstalled
        let initialSize = NSSize(width: Self.cardWidth + Self.shadowInset * 2, height: 180 + Self.shadowInset * 2)
        let p = ShelfAlertPopoverPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.isFloatingPanel = true
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
        p.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        p.animationBehavior = .none

        let container = NSView(frame: NSRect(origin: .zero, size: initialSize))
        container.wantsLayer = true
        container.clipsToBounds = false
        container.autoresizingMask = [.width, .height]

        let h = ShelfAlertPopoverHost(rootView: ShelfAlertPopoverView(
            state: state,
            onAction: { [weak self] id in self?.onAction?(id) },
            onIgnore: { [weak self] id in self?.onIgnore?(id) },
            onIgnoreAll: { [weak self] in self?.onIgnoreAll?() }
        ))
        h.sizingOptions = [.intrinsicContentSize]
        h.wantsLayer = true
        h.clipsToBounds = false
        h.frame = NSRect(origin: .zero, size: initialSize)
        h.autoresizingMask = [.width, .height]
        container.addSubview(h)

        p.contentView = container
        containerView = container
        host = h
        panel = p
        return p
    }

    private func resizeAndPosition(_ p: ShelfAlertPopoverPanel, anchorScreenRect: NSRect, parent: NSPanel) {
        guard let host else { return }
        host.layoutSubtreeIfNeeded()
        let fitting = host.fittingSize
        let cardHeight = min(380, max(96, fitting.height - Self.shadowInset * 2))
        let visibleSize = NSSize(width: Self.cardWidth, height: cardHeight)
        let gap: CGFloat = 8
        let containerFrame = parent.screen?.visibleFrame ?? parent.frame
        let centeredX = anchorScreenRect.midX - visibleSize.width / 2
        let minX = max(containerFrame.minX + 8, parent.frame.minX + 12)
        let maxX = min(containerFrame.maxX - visibleSize.width - 8, parent.frame.maxX - visibleSize.width - 12)
        let x = (minX <= maxX ? min(maxX, max(minX, centeredX)) : centeredX).rounded()
        let y = (anchorScreenRect.minY - gap - visibleSize.height).rounded()
        let visibleRect = NSRect(origin: NSPoint(x: x, y: y), size: visibleSize)
        let panelFrame = visibleRect.insetBy(dx: -Self.shadowInset, dy: -Self.shadowInset)
        p.setFrame(panelFrame, display: true)
        containerView?.frame = NSRect(origin: .zero, size: panelFrame.size)
        host.frame = NSRect(origin: .zero, size: panelFrame.size)
        lastPivotX = min(max(Self.shadowInset + 20, anchorScreenRect.midX - panelFrame.minX), panelFrame.width - Self.shadowInset - 20)
    }

    private static func anchoredTransform(scale: CGFloat, translateY: CGFloat, pivot: CGPoint) -> CATransform3D {
        let toPivot = CATransform3DMakeTranslation(-pivot.x, -pivot.y, 0)
        let scaled = CATransform3DMakeScale(scale, scale, 1)
        let backAndShift = CATransform3DMakeTranslation(pivot.x, pivot.y + translateY, 0)
        return CATransform3DConcat(CATransform3DConcat(toPivot, scaled), backAndShift)
    }
}
