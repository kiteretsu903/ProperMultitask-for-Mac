import AppKit
import ScreenCaptureKit
import SwiftUI
import TaskbarCore

struct SourceCodeLink: View {
    var body: some View {
        Link(destination: URL(string: "https://github.com/kiteretsu903/ProperMultitask-for-Mac")!) {
            Label(L10n.tr("Source code on GitHub"), systemImage: "arrow.up.right.square")
        }
    }
}

private struct PrivacyReview: View {
    let guide: PermissionGuide
    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .vertical) {
                explanation.fixedSize(horizontal: false, vertical: true)
                ScrollView { explanation }
            }
            HStack {
                Button(L10n.tr("Back")) { guide.end() }.keyboardShortcut(.cancelAction).setupButton()
                Spacer()
                Button(L10n.tr("Continue")) { guide.request(.windows) }
                    .keyboardShortcut(.defaultAction).setupButton(primary: true)
            }.controlSize(.large).padding(.horizontal, 24).padding(.vertical, 18)
        }
    }

    private var explanation: some View {
        VStack(spacing: 22) {
            ArrangementSample().frame(height: 178)
            VStack(alignment: .leading, spacing: 11) {
                Text(L10n.tr("Window Management")).font(.system(size: 23, weight: .bold))
                Text(L10n.tr("ProperMultitask needs permission to switch and arrange windows across your Mac."))
                Text(L10n.tr("macOS describes everything this permission allows, including access to personal data."))
                Text(L10n.tr("We don’t need your photos, messages, or browsing history. We’ll never collect them.")).fontWeight(.semibold)
                Text(L10n.tr("We don’t track you, collect analytics, or log keystrokes. We never save or upload screen recordings. Your data stays on your Mac."))
                SourceCodeLink().font(.callout)
            }.lineSpacing(2).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 29)
        }
    }
}

enum SetupPermission {
    case windows, previews
    var title: String {
        self == .windows ? L10n.tr("Window Management") : L10n.tr("Live Window Previews")
    }
    var pane: String {
        if self == .windows { return WindowControlPermission.name }
        if #available(macOS 15, *) { return L10n.tr("Screen & System Audio Recording") }
        return L10n.tr("Screen Recording")
    }
    var broad: Bool {
        if #available(macOS 27.3, *) { return self == .windows }
        return false
    }
    @MainActor func granted(_ controller: TaskbarController) -> Bool {
        self == .windows ? WindowControlPermission.granted : controller.snapshots.permitted
    }
}

struct PreviewPickerGuidance: View {
    var body: some View {
        Text(L10n.tr("If macOS asks to bypass the window picker, click Allow.")).bold()
        Text(L10n.tr("This lets ProperMultitask show window previews automatically."))
        Text(L10n.tr("We never capture audio or save screen recordings.")).bold()
    }
}

// Keep the illustrated pointer distinct from the real cursor. Its tip is the layout origin.
struct DemoPointer: View {
    var scale: CGFloat = 1.08

    var body: some View {
        let arrow = Path { path in
            path.move(to: .zero)
            for (x, y) in [(0.0, 18.0), (4.8, 13.6), (8.5, 21.5), (12.5, 19.6), (8.8, 12.0), (15.3, 12.0)] {
                path.addLine(to: CGPoint(x: x, y: y))
            }
            path.closeSubpath()
        }
        arrow.fill(.black)
            .overlay(arrow.stroke(.white, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round)))
            .frame(width: 16, height: 22)
            .shadow(color: .black.opacity(0.34), radius: 1.4, y: 1.6)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: 0, height: 0, alignment: .topLeading)
            .environment(\.layoutDirection, .leftToRight)
    }
}

private struct GuideCard: View {
    let guide: PermissionGuide
    let permission: SetupPermission
    @State private var adding = false
    @State private var paused = false
    @State private var started: Date?
    @State private var frozen: TimeInterval = 0

    static let width: CGFloat = 356
    @State private var pinned: Int?

    private enum Step {
        case toggle, plus, recent, applications, scope, later, allow

        var duration: Double {
            switch self {
            case .toggle, .plus: 5
            case .scope: 7
            default: 6
            }
        }

        var instruction: String {
            switch self {
            case .toggle: L10n.tr("Turn on ProperMultitask.")
            case .plus: L10n.tr("Click the + button.")
            case .recent: L10n.tr("Select ProperMultitask under Recently Requested.")
            case .applications: L10n.tr("Select ProperMultitask in Applications.")
            case .scope: L10n.tr("Choose Override System Protections to manage windows across all your apps.")
            case .later: L10n.tr("If asked, click Later to keep ProperMultitask open.")
            case .allow: L10n.tr("If macOS asks to bypass the window picker, click Allow.")
            }
        }
    }

    private var steps: [Step] {
        if permission.broad { return [.plus, .recent, .scope] }
        var result: [Step] = adding ? [.plus, .applications] : [.toggle]
        if permission == .previews {
            result.append(.later)
            if #available(macOS 15, *) { result.append(.allow) }
        }
        return result
    }

    private func position(_ elapsed: TimeInterval) -> (Int, Double) {
        if let pinned { return (pinned, elapsed.truncatingRemainder(dividingBy: steps[pinned].duration)) }
        var phase = elapsed.truncatingRemainder(dividingBy: steps.reduce(0) { $0 + $1.duration })
        for i in steps.indices {
            if phase < steps[i].duration { return (i, phase) }
            phase -= steps[i].duration
        }
        return (0, 0)
    }

    private func select(_ index: Int) {
        pinned = index
        started = .now
        frozen = paused ? 2.7 : 0
    }

    private func restart(_ index: Int) {
        frozen = pinned == nil ? steps.prefix(index).reduce(0) { $0 + $1.duration } : 0
        started = Date.now.addingTimeInterval(-frozen)
        paused = false
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: paused)) { clock in
            let elapsed = paused ? frozen : max(0, clock.date.timeIntervalSince(started ?? guide.initialPlayback))
            let (index, phase) = position(elapsed)
            ViewThatFits(in: .vertical) {
                VStack(spacing: 13) {
                    details(index, phase)
                    controls(index)
                }.fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 13) {
                    ScrollView { details(index, phase) }
                    controls(index)
                }
            }.padding(20).frame(width: Self.width).frame(maxHeight: .infinity)
        }
    }

    private func details(_ index: Int, _ phase: Double) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 24, height: 24)
                Text("ProperMultitask").font(.headline)
                Spacer()
                Button { guide.end() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel(L10n.tr("Close"))
            }
            Text(permission.title).font(.title2.bold())
            scene(steps[index], phase: phase)
                .frame(maxWidth: .infinity).frame(height: steps.count == 1 ? 106 : 166)
                .allowsHitTesting(false).accessibilityHidden(true)
            ZStack(alignment: .topLeading) {
                ForEach(steps.indices, id: \.self) { i in
                    Text(steps[i].instruction).opacity(i == index ? 1 : 0).accessibilityHidden(i != index)
                }
            }.fixedSize(horizontal: false, vertical: true)
            if steps.count > 1 {
                HStack(spacing: 10) {
                    ForEach(steps.indices, id: \.self) { i in
                        Button { select(i) } label: {
                            Text(String(i + 1)).font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(i == index ? Color.white : Color.primary)
                                .frame(width: 26, height: 26)
                                .background(i == index ? Color.blue : Color.primary.opacity(0.1), in: Circle())
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .help(steps[i].instruction)
                        .accessibilityLabel("\(i + 1), \(steps[i].instruction)")
                        .accessibilityAddTraits(i == index ? .isSelected : [])
                    }
                }.frame(maxWidth: .infinity)
            }
            if permission.broad {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.tr("Why macOS mentions personal data")).font(.callout.weight(.semibold))
                    Text(L10n.tr("macOS describes everything this permission allows. ProperMultitask uses it to manage windows and show Dock badges."))
                    Text(L10n.tr("We don’t need your photos, messages, or browsing history. We’ll never collect them.")).fontWeight(.semibold)
                }.lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func controls(_ index: Int) -> some View {
        HStack(spacing: 8) {
            if !permission.broad {
                Button(adding ? L10n.tr("Back") : L10n.tr("Can’t find it?")) {
                    adding.toggle()
                    select(0)
                }.buttonStyle(.link)
            }
            Spacer()
            if pinned != nil && steps.count > 1 {
                Button {
                    pinned = nil
                    restart(index)
                } label: {
                    Image(systemName: "play.square.stack").frame(width: 22, height: 24)
                }.buttonStyle(.plain)
                    .help(L10n.tr("Resume autoplay")).accessibilityLabel(L10n.tr("Resume autoplay"))
            }
            Button {
                if paused { started = Date.now.addingTimeInterval(-frozen) }
                else { frozen = max(0, Date.now.timeIntervalSince(started ?? guide.initialPlayback)) }
                paused.toggle()
            } label: { Image(systemName: paused ? "play.fill" : "pause.fill").frame(width: 22, height: 24) }
            .buttonStyle(.plain).accessibilityLabel(paused ? L10n.tr("Play") : L10n.tr("Pause"))
            Button { restart(index) } label: { Image(systemName: "arrow.counterclockwise").frame(width: 22, height: 24) }
                .buttonStyle(.plain).accessibilityLabel(L10n.tr("Replay"))
            if permission == .previews {
                Button(L10n.tr("Done")) { guide.end() }.keyboardShortcut(.cancelAction).setupButton()
            }
        }
    }

    @ViewBuilder private func scene(_ step: Step, phase: Double) -> some View {
        let selected = phase >= 2.6
        let clicked = phase >= 2.9
        let modern = if #available(macOS 26, *) { true } else { false }
        let shape = RoundedRectangle(cornerRadius: modern ? 15 : 9, style: .continuous)
        switch step {
        case .toggle, .plus, .recent:
            VStack(alignment: .leading, spacing: 9) {
                Text(permission.pane).font(.callout.bold()).lineLimit(1).minimumScaleFactor(0.8)
                if step == .toggle {
                    HStack {
                        appLabel
                        Spacer()
                        sampleSwitch(on: clicked, modern: modern)
                            .overlay { pointer(step, phase, from: -80) }
                    }
                } else {
                    Divider()
                    HStack(spacing: 10) {
                        Image(systemName: "plus").frame(width: 17, height: 18)
                            .overlay { if step == .plus { pointer(step, phase, from: 80) } }
                        Divider().frame(height: 14)
                        Image(systemName: "minus").foregroundStyle(.secondary)
                    }
                }
            }.font(.callout).padding(14).background(.regularMaterial, in: shape)
                .overlay(alignment: permission.broad ? .bottomLeading : .center) {
                    if step == .recent || (step == .plus && clicked) {
                        if permission.broad {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L10n.tr("Recently Requested")).font(.caption.bold()).foregroundStyle(.secondary).padding(.leading, 8)
                                appLabel.padding(6).frame(maxWidth: .infinity, alignment: .leading)
                                    .foregroundStyle(selected && step == .recent ? Color.white : .primary)
                                    .background(selected && step == .recent ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 6))
                                    .overlay(alignment: .leading) {
                                        if step == .recent { pointer(step, phase, from: 74).padding(.leading, 9) }
                                    }
                            }.padding(6).frame(width: 212).background(.thickMaterial, in: shape)
                                .shadow(color: .black.opacity(0.22), radius: 7, y: 3).offset(x: 10, y: -36)
                        } else {
                            picker(selected: false, phase: nil, modern: modern)
                        }
                    }
                }
        case .applications:
            picker(selected: selected, phase: phase, modern: modern)
        case .scope:
            VStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 38, height: 38)
                Text(L10n.tr("Choose Apps")).font(.headline)
                Divider()
                HStack(spacing: 5) {
                    sampleButton(L10n.tr("Override System Protections"), targeted: selected, modern: modern)
                        .overlay { pointer(step, phase, from: 70).offset(y: 9) }
                    Spacer(minLength: 3)
                    sampleButton(L10n.tr("Cancel"), modern: modern)
                    sampleButton(L10n.tr("Choose Apps"), primary: true, modern: modern)
                }.font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.8)
            }.padding(10).background(.regularMaterial, in: shape)
        case .later, .allow:
            VStack(spacing: 7) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 36, height: 36)
                Text("ProperMultitask").font(.headline)
                if step == .later && !modern {
                    HStack(spacing: 7) {
                        sampleButton(L10n.tr("Later"), targeted: selected, modern: false, wide: true)
                            .overlay { pointer(step, phase, from: 72).offset(x: 27) }
                        sampleButton(L10n.tr("Quit & Reopen"), primary: true, modern: false, wide: true)
                    }.font(.callout).lineLimit(1).minimumScaleFactor(0.85)
                } else if step == .later {
                    sampleButton(L10n.tr("Quit & Reopen"), primary: true, modern: modern, wide: true)
                    sampleButton(L10n.tr("Later"), targeted: selected, modern: modern, wide: true)
                        .overlay { pointer(step, phase, from: 72).offset(x: 42) }
                } else {
                    sampleButton(L10n.tr("Allow"), targeted: selected, modern: modern, wide: true)
                        .overlay { pointer(step, phase, from: 72).offset(x: 42) }
                    sampleButton(L10n.tr("Open System Settings"), modern: modern, wide: true)
                }
            }.padding(12).frame(width: 236).background(.regularMaterial, in: shape)
        }
    }

    private var appLabel: some View {
        HStack(spacing: 6) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 20, height: 20)
            Text("ProperMultitask").font(.callout)
        }
    }

    private func picker(selected: Bool, phase: Double?, modern: Bool) -> some View {
        VStack(spacing: 9) {
            Label(L10n.tr("Applications"), systemImage: "folder.fill").font(.callout.bold())
            Divider()
            appLabel.padding(4).frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(selected ? Color.white : .primary)
                .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 5))
                .overlay(alignment: .leading) {
                    if let phase { pointer(.applications, phase, from: 80).padding(.leading, 8) }
                }
            Divider()
            HStack {
                Spacer()
                sampleButton(L10n.tr("Cancel"), modern: modern)
                sampleButton(L10n.tr("Open"), primary: selected, modern: modern)
            }.font(.callout)
        }.padding(12).background(.thickMaterial, in: RoundedRectangle(cornerRadius: modern ? 15 : 9))
    }

    private func sampleSwitch(on: Bool, modern: Bool) -> some View {
        Capsule().fill(on ? Color.accentColor : .secondary.opacity(0.35))
            .frame(width: modern ? 36 : 32, height: modern ? 16 : 19)
            .overlay(alignment: on ? .trailing : .leading) {
                Capsule().fill(.white).frame(width: modern ? 18 : 15).padding(2)
            }
    }

    private func sampleButton(_ title: String, primary: Bool = false, targeted: Bool = false,
                              modern: Bool, wide: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: modern ? (wide ? 14 : 6) : 5)
        return Text(title).foregroundStyle(primary ? Color.white : .primary)
            .padding(.horizontal, 6).frame(maxWidth: wide ? .infinity : nil).frame(height: wide ? 25 : 21)
            .background(primary ? Color.accentColor : .primary.opacity(0.08), in: shape)
            .overlay { if targeted { shape.stroke(Color.accentColor.opacity(0.7), lineWidth: 2) } }
    }

    private func pointer(_ step: Step, _ phase: Double, from x: CGFloat) -> some View {
        let t = min(1, max(0, (phase - 1.2) / 1.4))
        let travel = t * t * (3 - 2 * t)
        let press = step == .plus || step == .recent || step == .applications || step == .toggle
        let pulse = max(0, 1 - abs(phase - 2.93) / 0.16)
        return DemoPointer(scale: press ? 1.08 - 0.24 * pulse : 1.08)
            .offset(x: (1 - travel) * x, y: -(1 - travel) * 30)
            .opacity(min(1, max(0, (step.duration - phase - 0.2) * 4)))
    }

}

@MainActor final class PermissionGuide: NSObject, NSWindowDelegate {
    unowned let controller: TaskbarController
    private var requestedAccessibility = false
    private var review: NSWindow?
    private var hud: NSPanel?
    fileprivate private(set) var initialPlayback = Date.distantFuture
    private weak var host: NSWindow?
    private var session: Task<Void, Never>?
    private var previewSettingsPID: pid_t?
    private var previewCheck: Task<Void, Never>?

    init(controller: TaskbarController) { self.controller = controller }

    func begin(_ permission: SetupPermission) {
        if let review { review.makeKeyAndOrderFront(nil); return }
        if hud != nil { end() }
        session?.cancel()
        session = nil
        controller.onboarding?.showPickerHelp = permission == .previews && !permission.granted(controller)
        host = controller.onboarding?.window ?? controller.settingsWindow?.window
        if host?.isVisible == false { host = nil }
        if permission.granted(controller) {
            if permission == .windows { SettingsWindow.openWindowControlSettings() }
            else { SettingsWindow.openScreenCaptureSettings() }
            host = nil
            return
        }
        if permission.broad {
            let size = NSSize(width: 472, height: (NSScreen.main?.visibleFrame.height ?? 600) - 56)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled,.closable,.fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.title = "ProperMultitask"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            let content = NSHostingView(rootView: PrivacyReview(guide: self).frame(width: size.width))
            content.safeAreaRegions = []
            let height = min(size.height, content.intrinsicContentSize.height)
            window.setFrame(NSRect(x: 0, y: 0, width: size.width, height: height), display: false)
            let container = window.contentView!
            content.frame = container.bounds
            content.autoresizingMask = [.width, .height]
            container.addSubview(content)
            window.center()
            review = window
            host?.orderOut(nil)
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(window)
        } else { request(permission) }
    }

    func windowWillClose(_ notification: Notification) { end() }

    func request(_ permission: SetupPermission) {
        review?.orderOut(nil)
        review = nil
        host?.makeKeyAndOrderFront(nil)
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless,.nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        // Opening System Settings can switch Spaces after the HUD appears.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        initialPlayback = .distantFuture
        let card = GuideCard(guide: self, permission: permission)
        let shape = RoundedRectangle(cornerRadius: 22)
        let view = NSHostingView(rootView: card.background {
            if #available(macOS 26, *), controller.settings.style.usesLiquidGlass {
                Color.clear.glassEffect(.regular, in: shape)
            } else { shape.fill(.regularMaterial) }
        }.clipShape(shape))
        view.sizingOptions = [.intrinsicContentSize]
        panel.contentView = view
        hud = panel
        session = Task {
            let workspace = NSWorkspace.shared
            // The system prompt can briefly reactivate the previous app
            // before Settings opens, especially for a menu bar app.
            let previousApp = workspace.frontmostApplication
            let activations = workspace.notificationCenter.notifications(named: NSWorkspace.didActivateApplicationNotification)
            if permission == .windows {
                if requestedAccessibility || permission.broad { SettingsWindow.openWindowControlSettings() }
                if !requestedAccessibility {
                    requestedAccessibility = true
                    WindowControlPermission.check(prompt: true)
                }
            } else if controller.settings.requestedPreviews {
                SettingsWindow.openScreenCaptureSettings()
            } else {
                controller.settings.requestedPreviews = true
                CGRequestScreenCaptureAccess()
            }
            if permission.granted(controller) { end(); return }
            if workspace.frontmostApplication?.bundleIdentifier != "com.apple.systempreferences" {
                for await _ in activations {
                    if workspace.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences" { break }
                    if let front = workspace.frontmostApplication, front != previousApp, front.activationPolicy == .regular,
                       front.processIdentifier != getpid(), front.bundleIdentifier != "com.apple.finder" {
                        host = nil
                        end()
                        return
                    }
                }
            }
            var anchor: CGRect?
            // Authentication can briefly uncover Settings before macOS
            // presents Quit & Reopen. Wait for the bare pane to settle.
            var previousSheet: Bool?
            let setupPreview: Bool
            if #available(macOS 15, *), let host, host === controller.onboarding?.window {
                setupPreview = permission == .previews
            } else { setupPreview = false }
            var needsPreviewCheck = !setupPreview
            while !Task.isCancelled {
                if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == "com.apple.systempreferences",
                   let (rect, hasSheet) = settingsFrame(pid: front.processIdentifier) {
                    if permission == .previews {
                        previewSettingsPID = front.processIdentifier
                        if hasSheet {
                            needsPreviewCheck = true
                        } else if previousSheet == false {
                            if permission.granted(controller) { end(); return }
                            if needsPreviewCheck {
                                needsPreviewCheck = false
                                if setupPreview {
                                    // A cancelled file chooser also uncovers the pane. Check
                                    // shareability without capturing until setup is active.
                                    do {
                                        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                                        guard !Task.isCancelled else { return }
                                        if content.windows.contains(where: { $0.owningApplication?.processID == front.processIdentifier && $0.windowLayer == 0 }),
                                           workspace.frontmostApplication == front,
                                           settingsFrame(pid: front.processIdentifier)?.1 == false {
                                            end()
                                            return
                                        }
                                    } catch {
                                        guard !Task.isCancelled else { return }
                                        RefreshDiagnostics.shared.record("snapshot.permission-check-failed", fields: ["error": error.localizedDescription])
                                    }
                                } else { checkPreviews(front.processIdentifier) }
                            }
                        }
                        previousSheet = hasSheet
                    } else if permission.granted(controller) { end(); return }
                    let height = ceil(view.intrinsicContentSize.height)
                    if anchor != rect || panel.frame.height != height {
                        place(panel, beside: rect, height: height)
                        anchor = rect
                    }
                    if !panel.isVisible {
                        host?.orderOut(nil)
                        panel.orderFrontRegardless()
                        // Start the 2.5s hold after layout and presentation. The pointer already
                        // waits 1.2s on every loop, including Replay.
                        if initialPlayback == .distantFuture {
                            initialPlayback = Date.now.addingTimeInterval(1.3)
                        }
                    }
                } else if anchor != nil {
                    // The picker prompt can arrive before Done. Show the explanation
                    // behind it without taking focus from the system buttons.
                    if permission == .previews, workspace.frontmostApplication?.bundleIdentifier == "com.apple.UserNotificationCenter" {
                        if let host, host === controller.onboarding?.window {
                            // Leave the system in control of both destinations.
                            end()
                            return
                        }
                        if let host, !host.isVisible { host.orderFrontRegardless() }
                    } else if let front = workspace.frontmostApplication, front.activationPolicy == .regular || NSApp.isActive {
                        host?.orderFront(nil)
                        host = nil
                        end()
                        return
                    }
                    if panel.isVisible { panel.orderOut(nil) }
                }
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            }
        }
    }

    private func settingsFrame(pid: pid_t) -> (CGRect, Bool)? {
        guard let top = NSScreen.screens.first?.frame.maxY,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        var largest: CGRect?
        var count = 0
        for item in list where item[kCGWindowOwnerPID as String] as? pid_t == pid && item[kCGWindowLayer as String] as? Int == 0 {
            if let bounds = item[kCGWindowBounds as String] as? NSDictionary,
               var rect = CGRect(dictionaryRepresentation: bounds), !rect.isEmpty {
                count += 1
                rect.origin.y = top - rect.maxY
                if rect.width * rect.height > (largest.map { $0.width * $0.height } ?? 0) { largest = rect }
            }
        }
        return largest.map { ($0, count > 1) }
    }

    private func place(_ panel: NSPanel, beside rect: CGRect?, height: CGFloat) {
        let screen = rect.flatMap { r in NSScreen.screens.max { a, b in
            let x = a.frame.intersection(r), y = b.frame.intersection(r)
            return x.width * x.height < y.width * y.height
        }} ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let width = min(GuideCard.width, visible.width)
        let height = min(height, visible.height)
        let target = rect ?? visible
        let left = target.minX - visible.minX
        let right = visible.maxX - target.maxX
        let preferLeft = left >= width || right < width
        let x = preferLeft ? target.minX - width - 14 : target.maxX + 14
        panel.setFrame(NSRect(x: min(max(x,visible.minX),visible.maxX-width),
                              y: min(max(target.midY-height/2,visible.minY),visible.maxY-height),
                              width: width, height: height), display: true)
    }

    private func checkPreviews(_ pid: pid_t) {
        previewCheck?.cancel()
        previewCheck = Task { [weak self, snapshots = controller.snapshots] in
            await snapshots.checkPreviewAccess(settingsPID: pid)
            guard !Task.isCancelled, snapshots.permitted, let self else { return }
            controller.refreshSetupAlerts()
            controller.onboarding?.objectWillChange.send()
        }
    }

    func end() {
        session?.cancel()
        session = nil
        guard review != nil || hud != nil else { return }
        // Done or switching apps can beat the first poll after Later. Finish
        // checking outside the HUD task, without holding the window open.
        let pickerActive = previewSettingsPID != nil && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.UserNotificationCenter"
        let checkPID = !pickerActive && !controller.snapshots.permitted ? previewSettingsPID : nil
        previewSettingsPID = nil
        hud?.orderOut(nil)
        hud = nil
        review?.orderOut(nil)
        review = nil
        if let host {
            let workspace = NSWorkspace.shared
            if #available(macOS 15, *), let pid = checkPID, let front = workspace.frontmostApplication,
               front.processIdentifier == pid, host === controller.onboarding?.window {
                // Let macOS route Allow back to setup and Open System Settings
                // to the pane. Both can activate Settings if capture starts too early.
                let events = workspace.notificationCenter.notifications(named: NSWorkspace.didActivateApplicationNotification)
                session = Task { [weak self, weak host] in
                    for await event in events {
                        guard !Task.isCancelled, let self, let host, host.isVisible,
                              controller.onboarding?.window === host, controller.onboarding?.page == .permissions,
                              let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                              app.processIdentifier == getpid() else { return }
                        checkPreviews(pid)
                        return
                    }
                }
                NSRunningApplication.current.activate(from: front, options: [])
            } else {
                if let checkPID { checkPreviews(checkPID) }
                if !pickerActive { NSApp.activate() }
            }
            if !pickerActive { host.makeKeyAndOrderFront(nil) }
            host.orderFrontRegardless()
            self.host = nil
        } else if let checkPID { checkPreviews(checkPID) }
        controller.refreshSetupAlerts()
        controller.onboarding?.objectWillChange.send()
    }
}
