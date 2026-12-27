import AppKit
import SwiftUI
import TaskbarCore

struct SourceCodeLink: View {
    var body: some View {
        Link(destination: URL(string: "https://github.com/kiteretsu903/ProperTaskbar-for-Mac")!) {
            Label(L10n.tr("Source code on GitHub (private repository)"), systemImage: "arrow.up.right.square")
        }
    }
}

private struct PrivacyDetails: View {
    @State private var expanded = false
    var body: some View {
        DisclosureGroup(L10n.tr("How we use this permission"), isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.tr("Choose Apps limits control to the apps you select. Override System Protections allows control of your entire Mac and all apps."))
                Text(L10n.tr("Files and accounts • App removal moves selected apps to the Trash. Stickies are saved locally and can be exported to a file you choose."))
                Text(L10n.tr("Photos • We never access your photo library."))
                Text(L10n.tr("Browsing • We don’t read your history or use your signed-in accounts. A window title or preview may show the current page."))
                Text(L10n.tr("Control • ProperTaskbar manages windows in the background, reads Dock badges and responds to gestures."))
                Text(L10n.tr("Input and windows • We use keyboard shortcuts without logging what you type. We read window titles and positions to manage windows, including those in the background."))
            }.font(.callout).padding(.top, 6).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct PrivacyReview: View {
    let guide: PermissionGuide
    var body: some View {
        VStack(spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Image(systemName: "checkmark.shield.fill").font(.system(size: 40)).foregroundStyle(.green)
                    Text(L10n.tr("Your privacy comes first.")).font(.largeTitle.bold())
                    Text(L10n.tr("ProperTaskbar needs permission to manage windows across all your apps. macOS may show warnings about access to personal data when you grant this permission."))
                    Text(L10n.tr("We don’t need your photos, messages, or browsing history. We will never collect them.")).bold()
                    VStack(alignment: .leading, spacing: 6) {
                        Label(L10n.tr("No analytics or tracking."), systemImage: "checkmark")
                        Label(L10n.tr("No keystroke logging."), systemImage: "checkmark")
                        Label(L10n.tr("No screen recordings saved or uploaded."), systemImage: "checkmark")
                    }
                    Text(L10n.tr("Your data stays on your Mac.")).bold()
                    PrivacyDetails()
                    SourceCodeLink()
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8)
            }
            HStack {
                Button(L10n.tr("Back")) { guide.end() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.tr("Continue")) { guide.request(.windows) }.keyboardShortcut(.defaultAction)
            }.controlSize(.large)
        }.padding(26)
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

private struct GuideCard: View {
    let guide: PermissionGuide
    let permission: SetupPermission
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32)
                Text("ProperTaskbar").font(.headline)
                Spacer()
                Button { guide.end() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel(L10n.tr("Close"))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(permission.title).font(.title2.bold())
                    Text(L10n.tr("Privacy & Security") + " › " + permission.pane).foregroundStyle(.secondary)
                    if permission.broad {
                        Text(L10n.tr("Click + at the bottom and select ProperTaskbar under Recently Requested."))
                        Text(L10n.tr("Choose Override System Protections to manage windows across all your apps."))
                        Text(L10n.tr("We will never collect your photos, messages, or browsing history.")).bold()
                        PrivacyDetails()
                    } else {
                        HStack {
                            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 26, height: 26)
                            Text("ProperTaskbar")
                            Spacer()
                            Capsule().fill(.secondary.opacity(0.35)).frame(width: 34, height: 20)
                                .overlay(alignment: .leading) { Circle().fill(.white).padding(2) }
                        }.padding(10).background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityHidden(true)
                        Text(L10n.tr("Turn on ProperTaskbar. If it’s missing, click + to add it."))
                        if permission == .previews {
                            Text(L10n.tr("If asked, click Later to keep setting up ProperTaskbar.")).bold()
                            if #available(macOS 15, *) {
                                PreviewPickerGuidance()
                            }
                            if guide.controller.onboarding != nil {
                                Text(L10n.tr("If ProperTaskbar quits, open it again to continue here.")).foregroundStyle(.secondary)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 3)
            }
            Button(permission == .previews ? L10n.tr("Done") : L10n.tr("Back")) {
                guide.end()
            }.keyboardShortcut(.cancelAction)
        }.padding(20)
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
        host = controller.onboarding?.window ?? controller.settingsWindow?.window
        if host?.isVisible == false { host = nil }
        if permission.granted(controller) {
            if permission == .windows { SettingsWindow.openWindowControlSettings() }
            else { SettingsWindow.openScreenCaptureSettings() }
            host = nil
            return
        }
        if permission.broad {
            let size = NSSize(width: 528, height: min(540, (NSScreen.main?.visibleFrame.height ?? 600) - 50))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled,.closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.title = permission.title
            window.contentViewController = NSHostingController(rootView: PrivacyReview(guide: self).frame(width: size.width, height: size.height))
            window.setContentSize(size)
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
        view.sizingOptions = []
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
                    if anchor != rect {
                        place(panel, beside: rect, permission: permission)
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

    private func place(_ panel: NSPanel, beside rect: CGRect?, permission: SetupPermission) {
        let screen = rect.flatMap { r in NSScreen.screens.max { a, b in
            let x = a.frame.intersection(r), y = b.frame.intersection(r)
            return x.width * x.height < y.width * y.height
        }} ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let width = min(320, visible.width)
        let previewHeight: CGFloat
        if #available(macOS 15, *) { previewHeight = 522 } else { previewHeight = 426 }
        let height = min(permission == .previews ? previewHeight : permission.broad ? 398 : 288, visible.height)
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
