import AppKit
import ApplicationServices

@MainActor final class SettingsWindow: NSObject {
    weak var controller: TaskbarController?
    let window: NSWindow
    let access = NSTextField(labelWithString: "")
    let recording = NSTextField(labelWithString: "")
    let status = NSTextField(wrappingLabelWithString: "")
    let spaceToggle = NSButton(checkboxWithTitle: "Show windows from all desktops",target: nil,action: nil)
    let previewToggle = NSButton(checkboxWithTitle: "Show window previews on hover",target: nil,action: nil)
    let animationToggle = NSButton(checkboxWithTitle: "Animate windows into the taskbar using corner hiding",target: nil,action: nil)
    let theme = NSPopUpButton()
    let opacity = NSSlider(value: 0,minValue: 0,maxValue: 100,target: nil,action: nil)
    let effect = NSSegmentedControl(labels: ["Standard blur","Liquid Glass"],trackingMode: .selectOne,target: nil,action: nil)
    let layoutLabel = NSTextField(labelWithString: "Glass layout")
    let layout = NSSegmentedControl(labels: ["Continuous bar","Floating capsules"],trackingMode: .selectOne,target: nil,action: nil)
    let amount = NSTextField(labelWithString: "0%")
    let opacityLabel = NSTextField(wrappingLabelWithString: "Tint opacity")
    let systemGlassNote = NSTextField(labelWithString: "Opacity follows System Settings → Appearance.")
    init(controller: TaskbarController) {
        self.controller = controller
        window = NSWindow(contentRect: NSRect(x: 0,y: 0,width: 530,height: 645),styleMask: [.titled,.closable,.miniaturizable],backing: .buffered,defer: false)
        super.init()
        window.title = "Mac Taskbar Settings"; window.isReleasedWhenClosed = false; window.center()
        let content = NSView(frame: NSRect(x: 0,y: 0,width: 530,height: 645)); window.contentView = content
        func label(_ text: String, x: CGFloat = 24, y: CGFloat, width: CGFloat = 480, size: CGFloat = 12, bold: Bool = false) {
            let l = NSTextField(wrappingLabelWithString: text); l.font = .systemFont(ofSize: size,weight: bold ? .semibold : .regular)
            l.frame = NSRect(x: x,y: y,width: width,height: 34); content.addSubview(l)
        }
        label("A place for every window.",y: 505,size: 24,bold: true)
        label("Small buttons. Separate windows. Across your displays.",y: 472,size: 12)
        label("Permissions",y: 431,size: 13,bold: true)
        access.frame = NSRect(x: 24,y: 408,width: 290,height: 20); content.addSubview(access)
        recording.frame = NSRect(x: 24,y: 372,width: 290,height: 20); content.addSubview(recording)
        let ax = NSButton(title: "Allow Accessibility…",target: self,action: #selector(openAX)); ax.bezelStyle = .rounded
        ax.frame = NSRect(x: 322,y: 402,width: 188,height: 30); content.addSubview(ax)
        let sc = NSButton(title: "Allow Screen Recording…",target: self,action: #selector(openSC)); sc.bezelStyle = .rounded
        sc.frame = NSRect(x: 304,y: 366,width: 206,height: 30); content.addSubview(sc)
        let line = NSBox(frame: NSRect(x: 24,y: 346,width: 482,height: 1)); line.boxType = .separator; content.addSubview(line)
        theme.addItems(withTitles: ["Follow system","Black","White"])
        theme.frame = NSRect(x: 165,y: 298,width: 180,height: 28); theme.target = self; theme.action = #selector(changeTheme)
        label("Background",y: 288,width: 130); content.addSubview(theme)
        opacity.frame = NSRect(x: 165,y: 267,width: 255,height: 24); opacity.target = self; opacity.action = #selector(changeOpacity)
        opacity.setAccessibilityLabel("Background tint opacity")
        opacity.toolTip = "Sets black or white tint density. Native blur stays at full strength."
        opacityLabel.frame = NSRect(x: 24,y: 255,width: 130,height: 34); opacityLabel.font = .systemFont(ofSize: 12)
        content.addSubview(opacityLabel); content.addSubview(opacity)
        amount.frame = NSRect(x: 438,y: 270,width: 50,height: 18); content.addSubview(amount)
        systemGlassNote.frame = NSRect(x: 24,y: 267,width: 482,height: 20)
        systemGlassNote.font = .systemFont(ofSize: 12); systemGlassNote.textColor = .secondaryLabelColor
        content.addSubview(systemGlassNote)
        for (button,y,selector) in [(spaceToggle,222.0,#selector(changeSpaces)),(previewToggle,191.0,#selector(changePreview)),(animationToggle,160.0,#selector(changeAnimation))] {
            button.frame = NSRect(x: 24,y: y,width: 482,height: 26); button.target = self; button.action = selector; content.addSubview(button)
        }
        label("Corner hiding is experimental. A thin window edge may remain.\nThe yellow minimize button and Command-M keep the macOS animation.",y: 101,size: 11)
        status.frame = NSRect(x: 24,y: 47,width: 482,height: 48); status.font = .systemFont(ofSize: 11); status.textColor = .secondaryLabelColor
        content.addSubview(status)
        let restore = NSButton(title: "Restore all parked windows",target: self,action: #selector(restoreAll)); restore.bezelStyle = .rounded
        restore.frame = NSRect(x: 19,y: 11,width: 230,height: 30); content.addSubview(restore)
        let quit = NSButton(title: "Quit",target: NSApp,action: #selector(NSApplication.terminate(_:))); quit.bezelStyle = .rounded
        quit.frame = NSRect(x: 320,y: 11,width: 92,height: 30); content.addSubview(quit)
        let done = NSButton(title: "Done",target: self,action: #selector(close)); done.bezelStyle = .rounded
        done.frame = NSRect(x: 418,y: 11,width: 92,height: 30); content.addSubview(done)
        // Insert the effect row above opacity while keeping the lower controls in place.
        for view in content.subviews where view.frame.minY >= 288 { view.frame.origin.y += 40 }
        label("Effect",y: 288,width: 130)
        effect.frame = NSRect(x: 165,y: 298,width: 270,height: 28)
        effect.target = self; effect.action = #selector(changeEffect)
        effect.setAccessibilityLabel("Background effect")
        if #available(macOS 26.0, *) {} else {
            effect.setEnabled(false,forSegment: 1)
            effect.toolTip = "Liquid Glass requires macOS 26 or later."
        }
        content.addSubview(effect)
        for view in content.subviews where view.frame.minY >= 255 { view.frame.origin.y += 40 }
        layoutLabel.frame = NSRect(x: 24,y: 263,width: 130,height: 24)
        layoutLabel.font = .systemFont(ofSize: 12); content.addSubview(layoutLabel)
        layout.frame = NSRect(x: 165,y: 259,width: 330,height: 28)
        layout.target = self; layout.action = #selector(changeLayout)
        layout.setAccessibilityLabel("Liquid Glass layout"); content.addSubview(layout)
        updateStatus()
    }
    func show() { updateStatus(); NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil) }
    func updateStatus() {
        guard let c = controller else { return }
        access.stringValue = AXIsProcessTrusted() ? "✓ Accessibility enabled" : "Accessibility required for window control"
        recording.stringValue = c.snapshots.permitted ? "✓ Screen Recording enabled" : "Screen Recording optional for previews"
        spaceToggle.state = c.settings.allSpaces ? .on : .off
        previewToggle.state = c.settings.previews ? .on : .off
        animationToggle.state = c.settings.cornerAnimation ? .on : .off
        theme.selectItem(at: ["system","black","white"].firstIndex(of: c.settings.theme) ?? 0)
        layout.selectedSegment = c.settings.floatingCapsules ? 1 : 0
        layout.isHidden = !c.settings.liquidGlass; layoutLabel.isHidden = !c.settings.liquidGlass
        effect.selectedSegment = c.settings.liquidGlass ? 1 : 0
        for view in [opacity,amount,opacityLabel] as [NSView] { view.isHidden = c.settings.liquidGlass }
        opacity.isEnabled = !c.settings.liquidGlass
        systemGlassNote.isHidden = !c.settings.liquidGlass
        opacity.doubleValue = c.settings.backgroundOpacity*100; amount.stringValue = "\(Int(c.settings.backgroundOpacity*100))%"
        status.stringValue = c.notice.isEmpty ? "One bar per display. Full-screen apps hide their display’s bar.\nThe taskbar overlays the bottom edge; Dock settings are unchanged." : c.notice
    }
    @objc func openAX() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc func openSC() {
        Task {
            // Make a real ScreenCaptureKit request first; preflight alone does not register
            // the app in the permission list on newer macOS versions.
            await controller?.snapshots.requestPermission()
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
            updateStatus()
        }
    }
    @objc func changeSpaces() { controller?.settings.allSpaces = spaceToggle.state == .on }
    @objc func changePreview() { controller?.settings.previews = previewToggle.state == .on }
    @objc func changeAnimation() { controller?.settings.cornerAnimation = animationToggle.state == .on }
    @objc func changeTheme() { controller?.settings.theme = ["system","black","white"][theme.indexOfSelectedItem] }
    @objc func changeLayout() { controller?.settings.floatingCapsules = layout.selectedSegment == 1 }
    @objc func changeEffect() { controller?.settings.liquidGlass = effect.selectedSegment == 1 }
    @objc func changeOpacity() {
        guard let controller, !controller.settings.liquidGlass else { return }
        controller.settings.backgroundOpacity = opacity.doubleValue/100
    }
    @objc func restoreAll() { Task { await controller?.restoreAll(); controller?.refresh() } }
    @objc func close() { window.orderOut(nil) }
}
