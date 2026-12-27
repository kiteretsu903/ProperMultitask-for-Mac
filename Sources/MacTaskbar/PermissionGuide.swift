import AppKit
import SwiftUI
import TaskbarCore

struct SourceCodeLink: View {
    var body: some View {
        Link(destination: URL(string: "https://github.com/kiteretsu903/ProperTaskbar-for-Mac")!) {
            Label(L10n.tr("Source code on GitHub"), systemImage: "arrow.up.right.square")
        }
    }
}

private struct PrivacyReview: View {
    let guide: PermissionGuide
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ViewThatFits(in: .vertical) {
                explanation.fixedSize(horizontal: false, vertical: true)
                ScrollView { explanation }
            }
            HStack {
                Button(L10n.tr("Back")) { guide.end() }.keyboardShortcut(.cancelAction).setupButton()
                Spacer()
                Button(L10n.tr("Continue")) { guide.request(.windows) }
                    .keyboardShortcut(.defaultAction).setupButton(primary: true)
            }.controlSize(.large)
        }.padding(26)
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr("Window Management")).font(.largeTitle.bold())
            Text(L10n.tr("ProperTaskbar uses this permission to switch and arrange windows across your Mac."))
            Text(L10n.tr("Why macOS mentions personal data")).font(.headline).padding(.top, 6)
            Text(L10n.tr("The same permission can give apps access to personal information. macOS describes that broader access when you request it."))
            Text(L10n.tr("ProperTaskbar doesn’t need your photos, messages, or browsing history, and will never collect them."))
            DisclosureGroup(L10n.tr("How your privacy is protected"), isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.tr("Your data stays on your Mac."))
                    Text(L10n.tr("No analytics or tracking."))
                    Text(L10n.tr("No keystroke logging."))
                    Text(L10n.tr("No screen recordings saved or uploaded."))
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
            }
            SourceCodeLink().font(.callout)
        }.padding(5)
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
        Text(L10n.tr("This lets ProperTaskbar show window previews automatically."))
        Text(L10n.tr("We never capture audio or save screen recordings.")).bold()
    }
}

struct DemoPointer: View {
    var body: some View {
        Image(systemName: "cursorarrow").font(.system(size: 19, weight: .bold))
            .foregroundStyle(.black).shadow(color: .white, radius: 1)
            .shadow(color: .white, radius: 1).shadow(color: .black.opacity(0.3), radius: 2, y: 2)
    }
}

private struct GuideCard: View {
    let guide: PermissionGuide
    let permission: SetupPermission
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var adding = false
    @State private var paused = false
    @State private var started = Date.now
    @State private var frozen: TimeInterval = 0
    @State private var details = false

    private var steps: [String] {
        if permission.broad {
            return [L10n.tr("Click the + button."), L10n.tr("Select ProperTaskbar under Recently Requested."),
                    L10n.tr("Choose Override System Protections to manage windows across all your apps.")]
        }
        if adding { return [L10n.tr("Click the + button."), L10n.tr("Select ProperTaskbar in Applications.")] }
        var result = [L10n.tr("Turn on ProperTaskbar.")]
        if permission == .previews {
            result.append(L10n.tr("If asked, click Later to keep setting up ProperTaskbar."))
            if #available(macOS 15, *) { result.append(L10n.tr("If macOS asks to bypass the window picker, click Allow.")) }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 24, height: 24)
                Text("ProperTaskbar").font(.headline)
                Spacer()
                Button { guide.end() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel(L10n.tr("Close"))
            }
            Text(permission.title).font(.title2.bold())
            TimelineView(.animation(minimumInterval: 1 / 30, paused: paused || reduceMotion)) { clock in
                let elapsed = paused || reduceMotion ? frozen : max(0, clock.date.timeIntervalSince(started))
                let phase = elapsed.truncatingRemainder(dividingBy: 3.8)
                let index = Int((elapsed / 3.8).rounded(.down)) % steps.count
                VStack(alignment: .leading, spacing: 11) {
                    scene(index, phase: reduceMotion ? 1.4 : phase)
                        .frame(height: 114)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
                        .allowsHitTesting(false).accessibilityHidden(true)
                    ZStack(alignment: .topLeading) {
                        ForEach(steps.indices, id: \.self) { i in
                            Text(steps[i]).opacity(i == index ? 1 : 0).accessibilityHidden(i != index)
                        }
                    }.fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                if !permission.broad {
                    Button(adding ? L10n.tr("Back") : L10n.tr("Can’t find it?")) {
                        adding.toggle(); frozen = 0; started = .now
                    }.buttonStyle(.link)
                }
                Spacer()
                if reduceMotion {
                    Button(L10n.tr("Next")) { frozen = Double((Int((frozen / 3.8).rounded()) + 1) % steps.count) * 3.8; paused = true }.disabled(steps.count == 1)
                } else {
                    Button {
                        if paused { started = Date.now.addingTimeInterval(-frozen) }
                        else { frozen = Date.now.timeIntervalSince(started) }
                        paused.toggle()
                    } label: { Image(systemName: paused ? "play.fill" : "pause.fill") }
                    .accessibilityLabel(paused ? L10n.tr("Play") : L10n.tr("Pause"))
                    Button { started = .now; frozen = 0; paused = false } label: { Image(systemName: "arrow.counterclockwise") }
                        .accessibilityLabel(L10n.tr("Replay"))
                }
            }.buttonStyle(.plain).foregroundStyle(.secondary)
            if permission.broad || permission == .previews {
                DisclosureGroup(permission.broad ? L10n.tr("Why macOS mentions personal data") : L10n.tr("If ProperTaskbar quits"), isExpanded: $details) {
                    Text(permission.broad
                         ? L10n.tr("The same permission can give apps access to personal information. macOS describes that broader access when you request it.")
                         : L10n.tr("If ProperTaskbar quits, open it again to continue here."))
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            if permission == .previews {
                HStack {
                    Spacer()
                    Button(L10n.tr("Done")) { guide.end() }.keyboardShortcut(.cancelAction).setupButton()
                }
            }
        }.padding(20).frame(width: 320)
    }

    private func scene(_ step: Int, phase: Double) -> some View {
        let list = adding || permission.broad
        let toggle = !list && step == 0
        let pressed = phase >= 1.55 && !reduceMotion
        let progress = min(1, max(0, (phase - 0.35) / 1.0))
        let travel = CGFloat(progress * progress * (3 - 2 * progress))
        let plus = list && step == 0
        return VStack(alignment: .leading, spacing: 8) {
            Text(list && step == 1 ? (adding ? L10n.tr("Applications") : L10n.tr("Recently Requested")) : permission.pane)
                .font(.caption.bold()).foregroundStyle(.secondary)
            HStack {
                if list && step == 2 {
                    Text(L10n.tr("Override System Protections")).font(.callout.weight(.medium))
                } else if !list && step > 0 {
                    Text(step == 1 ? L10n.tr("Later") : L10n.tr("Allow")).font(.headline)
                } else if plus {
                    Image(systemName: "app.dashed").font(.title2)
                    Capsule().fill(.secondary.opacity(0.3)).frame(width: 92, height: 6)
                } else {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 22, height: 22)
                    Text("ProperTaskbar").font(.callout)
                }
                Spacer()
                if toggle {
                    Capsule().fill(pressed ? Color.accentColor : .secondary.opacity(0.34))
                        .frame(width: 34, height: 20)
                        .overlay { Circle().fill(.white).padding(2).offset(x: pressed ? 7 : -7) }
                        .animation(.easeOut(duration: 0.18), value: pressed)
                }
            }.padding(8).background(!plus && !toggle && travel == 1 ? Color.accentColor.opacity(0.18) : .primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: toggle ? .trailing : .leading) {
                    if !plus { pointer(travel, phase).padding(toggle ? .trailing : .leading, toggle ? 9 : 34) }
                }
            if plus {
                HStack { Image(systemName: "plus"); Divider(); Image(systemName: "minus") }.frame(height: 14)
                    .overlay(alignment: .leading) { pointer(travel, phase) }
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pointer(_ travel: CGFloat, _ phase: Double) -> some View {
        DemoPointer().scaleEffect(!reduceMotion && phase > 1.45 && phase < 1.66 ? 0.82 : 1)
            .offset(x: 6 + (1 - travel) * 68 * (adding || permission.broad ? 1 : -1), y: 7 - (1 - travel) * 30)
            .opacity(reduceMotion ? 1 : min(1, max(0, (3.45 - phase) * 4)))
    }
}

@MainActor final class PermissionGuide: NSObject, NSWindowDelegate {
    unowned let controller: TaskbarController
    private var requestedAccessibility = false
    private var review: NSWindow?
    private var hud: NSPanel?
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
            let size = NSSize(width: 496, height: (NSScreen.main?.visibleFrame.height ?? 600) - 56)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled,.closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.title = "ProperTaskbar"
            window.contentViewController = NSHostingController(rootView: PrivacyReview(guide: self).frame(width: size.width).frame(maxHeight: size.height))
            window.setContentSize(window.contentView!.fittingSize)
            window.center()
            review = window
            host?.orderOut(nil)
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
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
            var needsPreviewCheck = true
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
                                checkPreviews(front.processIdentifier)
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
                    }
                } else if anchor != nil {
                    // The picker prompt can arrive before Done. Show the explanation
                    // behind it without taking focus from the system buttons.
                    if permission == .previews, workspace.frontmostApplication?.bundleIdentifier == "com.apple.UserNotificationCenter" {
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
        let width = min(320, visible.width)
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
        if let pid = previewSettingsPID, !controller.snapshots.permitted { checkPreviews(pid) }
        let settingsPID = previewSettingsPID
        previewSettingsPID = nil
        hud?.orderOut(nil)
        hud = nil
        review?.orderOut(nil)
        review = nil
        if let host {
            if let settingsPID, host === controller.onboarding?.window {
                // The picker alert can arrive after Done, even after a successful capture.
                // Only follow the system handoff, never a switch to another app.
                let workspace = NSWorkspace.shared
                let events = workspace.notificationCenter.notifications(named: NSWorkspace.didActivateApplicationNotification)
                var inPrompt = workspace.frontmostApplication?.bundleIdentifier == "com.apple.UserNotificationCenter"
                session = Task { [weak self, weak host] in
                    for await event in events {
                        guard !Task.isCancelled, let self, let host, host.isVisible,
                              let setup = controller.onboarding, setup.window === host, setup.page == .permissions,
                              let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                        if app.bundleIdentifier == "com.apple.UserNotificationCenter" {
                            inPrompt = true
                            host.orderFrontRegardless()
                            continue
                        }
                        // Done activates us before the alert. Returning to us after it ends the handoff.
                        if !inPrompt && app.processIdentifier == getpid() { continue }
                        if inPrompt, app.processIdentifier == settingsPID,
                           workspace.frontmostApplication?.processIdentifier == settingsPID {
                            setup.show()
                        }
                        return
                    }
                }
            }
            NSApp.activate()
            host.makeKeyAndOrderFront(nil)
            host.orderFrontRegardless()
            self.host = nil
        }
        controller.refreshSetupAlerts()
        controller.onboarding?.objectWillChange.send()
    }
}
