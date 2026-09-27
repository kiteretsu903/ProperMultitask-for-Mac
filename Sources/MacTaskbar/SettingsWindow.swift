import AppKit
import ApplicationServices
import TaskbarCore

@MainActor final class SettingsWindow: NSObject, NSWindowDelegate {
    weak var controller: TaskbarController?
    let window: NSWindow
    private var presentingRectangleRestart = false
    private var shelfSettings: ShelfSettingsWindow?
    let access = NSTextField(wrappingLabelWithString: "")
    let recording = NSTextField(labelWithString: "")
    let status = NSTextField(wrappingLabelWithString: "")
    let autoHideToggle = NSButton(checkboxWithTitle: "Auto-hide outside fullscreen",target: nil,action: nil)
    let workAreaToggle = NSButton(checkboxWithTitle: "Keep maximized and tiled windows clear",target: nil,action: nil)
    let rectangleToggle = NSButton(checkboxWithTitle: "Rectangle compatibility",target: nil,action: nil)
    let rectangleStatus = NSTextField(wrappingLabelWithString: "")
    let rectangleRestart = NSButton(title: "Restart Rectangle…",target: nil,action: nil)
    let liveBlurToggle = NSButton(checkboxWithTitle: "Experimental: live blur across desktops",target: nil,action: nil)
    let spaceToggle = NSButton(checkboxWithTitle: "Show windows from all desktops",target: nil,action: nil)
    let groupToggle = NSButton(checkboxWithTitle: "Group items by app",target: nil,action: nil)
    let mergeMode = NSSegmentedControl(labels: AppMergeMode.allCases.map(\.title),trackingMode: .selectOne,target: nil,action: nil)
    let mergedNameToggle = NSButton(checkboxWithTitle: "Show app name on merged items",target: nil,action: nil)
    let edgeIconsToggle = NSButton(checkboxWithTitle: "App icons fill capsule height (100%)",target: nil,action: nil)
    let previewToggle = NSButton(checkboxWithTitle: "Show window previews on hover",target: nil,action: nil)
    let animationToggle = NSButton(checkboxWithTitle: "Animate windows into the taskbar using corner hiding",target: nil,action: nil)
    let theme = NSPopUpButton()
    let opacity = NSSlider(value: 0,minValue: 0,maxValue: 100,target: nil,action: nil)
    let alignment = NSSegmentedControl(labels: ["Left","Center"],trackingMode: .selectOne,target: nil,action: nil)
    let layoutLabel = NSTextField(labelWithString: "Layout")
    let layout = NSSegmentedControl(labels: TaskbarLayout.allCases.map(\.title),trackingMode: .selectOne,target: nil,action: nil)
    let barSize = NSSegmentedControl(labels: TaskbarSize.allCases.map(\.title),trackingMode: .selectOne,target: nil,action: nil)
    let buttonWidth = NSSlider(value: 164,minValue: Settings.buttonWidthRange.lowerBound,maxValue: Settings.buttonWidthRange.upperBound,target: nil,action: nil)
    let floatingGap = NSSlider(value: TaskbarSpacing.defaultGap,minValue: 0,maxValue: 24,target: nil,action: nil)
    let floatingGapAmount = NSTextField(labelWithString: "1 pt")
    let capsuleGap = NSSlider(value: TaskbarSpacing.defaultCapsuleGap,minValue: 0,maxValue: TaskbarSpacing.maximumCapsuleGap,target: nil,action: nil)
    let capsuleGapAmount = NSTextField(labelWithString: "5 pt")
    let previewHeight = NSSlider(value: PreviewLayout.defaultHeight,minValue: PreviewLayout.heightRange.lowerBound,maxValue: PreviewLayout.heightRange.upperBound,target: nil,action: nil)
    let previewShowDelay = NSSlider(value: 100,minValue: 0,maxValue: 1500,target: nil,action: nil)
    let previewHideDelay = NSSlider(value: 100,minValue: 0,maxValue: 1500,target: nil,action: nil)
    let previewShowAmount = NSTextField(labelWithString: "100 ms")
    let previewHideAmount = NSTextField(labelWithString: "100 ms")
    let previewHeightAmount = NSTextField(labelWithString: "180 pt")
    let fullscreenRevealDelay = NSSlider(value: FullscreenReveal.defaultDelay,minValue: 0,maxValue: 3,target: nil,action: nil)
    let fullscreenRevealAmount = NSTextField(labelWithString: String(format: "%.1f s",FullscreenReveal.defaultDelay))
    let buttonWidthAmount = NSTextField(labelWithString: "164 pt")
    let amount = NSTextField(labelWithString: "0%")
    let opacityLabel = NSTextField(wrappingLabelWithString: "Overlay opacity")
    init(controller: TaskbarController) {
        self.controller = controller
        let visibleHeight = min(1350,max(480,(NSScreen.main?.visibleFrame.height ?? 978)-70))
        window = NSWindow(contentRect: NSRect(x: 0,y: 0,width: 530,height: visibleHeight),styleMask: [.titled,.closable,.miniaturizable],backing: .buffered,defer: false)
        super.init()
        window.delegate = self
        window.title = "Mac Taskbar Settings"; window.isReleasedWhenClosed = false; window.center()
        let content = NSView(frame: NSRect(x: 0,y: 0,width: 530,height: 1350))
        let scroll = NSScrollView(frame: NSRect(x: 0,y: 0,width: 530,height: visibleHeight))
        scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay; scroll.drawsBackground = false
        scroll.documentView = content; window.contentView = scroll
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
        if #available(macOS 27.0, *) {
            access.frame = NSRect(x: 24,y: 396,width: 322,height: 32)
            ax.title = "Open Settings…"
            ax.frame = NSRect(x: 352,y: 402,width: 158,height: 30)
            ax.toolTip = "Open \(WindowControlPermission.name) in System Settings."
            ax.setAccessibilityLabel("Open \(WindowControlPermission.name) settings")
        }
        let sc = NSButton(title: "Allow Screen Recording…",target: self,action: #selector(openSC)); sc.bezelStyle = .rounded
        sc.frame = NSRect(x: 304,y: 366,width: 206,height: 30); content.addSubview(sc)
        let line = NSBox(frame: NSRect(x: 24,y: 346,width: 482,height: 1)); line.boxType = .separator; content.addSubview(line)
        theme.addItems(withTitles: ["Follow system","Black","White"])
        theme.frame = NSRect(x: 165,y: 298,width: 180,height: 28); theme.target = self; theme.action = #selector(changeTheme)
        label("Background",y: 288,width: 130); content.addSubview(theme)
        opacity.frame = NSRect(x: 165,y: 267,width: 255,height: 24); opacity.target = self; opacity.action = #selector(changeOpacity); opacity.isContinuous = true
        opacity.setAccessibilityLabel("Overlay opacity")
        opacity.toolTip = "0% adds no tint. Increase to add a black or white overlay matching the background theme."
        opacityLabel.frame = NSRect(x: 24,y: 255,width: 130,height: 34); opacityLabel.font = .systemFont(ofSize: 12)
        content.addSubview(opacityLabel); content.addSubview(opacity)
        amount.frame = NSRect(x: 438,y: 270,width: 50,height: 18); content.addSubview(amount)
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
        for view in content.subviews where view.frame.minY >= 255 { view.frame.origin.y += 40 }
        layoutLabel.frame = NSRect(x: 24,y: 263,width: 130,height: 24)
        layoutLabel.font = .systemFont(ofSize: 12); content.addSubview(layoutLabel)
        layout.frame = NSRect(x: 165,y: 259,width: 330,height: 28)
        layout.target = self; layout.action = #selector(changeLayout)
        layout.setAccessibilityLabel("Taskbar layout"); content.addSubview(layout)
        for view in content.subviews where view.frame.minY >= 255 { view.frame.origin.y += 60 }
        label("Button width",y: 277,width: 130)
        buttonWidth.frame = NSRect(x: 165,y: 287,width: 255,height: 24)
        buttonWidth.target = self; buttonWidth.action = #selector(changeButtonWidth)
        buttonWidth.isContinuous = true
        buttonWidth.setAccessibilityLabel("Fixed capsule width")
        buttonWidth.toolTip = "All window and app-group buttons use this width in either layout. Long titles are truncated."
        content.addSubview(buttonWidth)
        buttonWidthAmount.frame = NSRect(x: 438,y: 290,width: 68,height: 18)
        content.addSubview(buttonWidthAmount)
        label("All window buttons have equal width. Long titles are truncated.",y: 249,size: 11)
        for view in content.subviews where view.frame.minY >= 249 { view.frame.origin.y += 70 }
        label("Reveal delay",y: 268,width: 130)
        fullscreenRevealDelay.frame = NSRect(x: 165,y: 278,width: 255,height: 24)
        fullscreenRevealDelay.target = self; fullscreenRevealDelay.action = #selector(changeFullscreenRevealDelay)
        fullscreenRevealDelay.isContinuous = true
        fullscreenRevealDelay.numberOfTickMarks = 31; fullscreenRevealDelay.allowsTickMarkValuesOnly = true
        fullscreenRevealDelay.setAccessibilityLabel("Taskbar reveal delay")
        fullscreenRevealDelay.toolTip = "How long to hold the pointer at the bottom edge before an auto-hidden taskbar appears."
        content.addSubview(fullscreenRevealDelay)
        fullscreenRevealAmount.frame = NSRect(x: 438,y: 281,width: 68,height: 18)
        content.addSubview(fullscreenRevealAmount)
        let revealHint = NSTextField(labelWithString: "Hold the pointer at the bottom edge to reveal the taskbar.")
        revealHint.frame = NSRect(x: 24,y: 251,width: 482,height: 18)
        revealHint.font = .systemFont(ofSize: 11); revealHint.textColor = .secondaryLabelColor
        content.addSubview(revealHint)
        for view in content.subviews where view.frame.minY >= 319 { view.frame.origin.y += 32 }
        autoHideToggle.frame = NSRect(x: 24,y: 312,width: 482,height: 26)
        autoHideToggle.target = self; autoHideToggle.action = #selector(changeAutoHide)
        content.addSubview(autoHideToggle)
        for view in content.subviews where view.frame.minY >= 222 { view.frame.origin.y += 31 }
        groupToggle.frame = NSRect(x: 24,y: 222,width: 482,height: 26)
        groupToggle.target = self; groupToggle.action = #selector(changeGrouping)
        groupToggle.toolTip = "When off, drag windows independently. New windows appear at the far right."
        content.addSubview(groupToggle)
        for view in content.subviews where view.frame.minY >= 222 { view.frame.origin.y += 70 }
        label("Merge items",y: 250,width: 130)
        mergeMode.frame = NSRect(x: 165,y: 253,width: 340,height: 28)
        mergeMode.target = self; mergeMode.action = #selector(changeMergeMode)
        mergeMode.setAccessibilityLabel("Merge items")
        mergeMode.toolTip = "Requires Group items by app. Merged items show a count when the app has more than one window."
        content.addSubview(mergeMode)
        mergedNameToggle.frame = NSRect(x: 24,y: 222,width: 482,height: 26)
        mergedNameToggle.target = self; mergedNameToggle.action = #selector(changeMergedName)
        content.addSubview(mergedNameToggle)
        let sizeY = layout.frame.minY
        for view in content.subviews where view.frame.minY >= sizeY { view.frame.origin.y += 40 }
        label("Bar size",y: sizeY-6,width: 130)
        barSize.frame = NSRect(x: 165,y: sizeY,width: 330,height: 28)
        barSize.target = self; barSize.action = #selector(changeBarSize)
        barSize.setAccessibilityLabel("Bar size")
        barSize.toolTip = "Scale the bar, icons, text, and spacing. S is the default."
        content.addSubview(barSize)
        // Keep the optional desktop-rendering experiment next to desktop filtering.
        let liveBlurY = spaceToggle.frame.minY
        for view in content.subviews where view.frame.minY >= liveBlurY { view.frame.origin.y += 36 }
        liveBlurToggle.frame = NSRect(x: 24,y: liveBlurY,width: 482,height: 26)
        liveBlurToggle.target = self; liveBlurToggle.action = #selector(changeLiveBlur)
        liveBlurToggle.toolTip = "Off by default. Uses an undocumented macOS 27+ behavior to keep the background blur live while switching desktops. May change after macOS updates."
        if #available(macOS 27.0, *) {} else { liveBlurToggle.isEnabled = false }
        content.addSubview(liveBlurToggle)
        let workAreaY = autoHideToggle.frame.minY
        for view in content.subviews where view.frame.minY >= workAreaY { view.frame.origin.y += 64 }
        workAreaToggle.frame = NSRect(x: 24,y: workAreaY+28,width: 482,height: 26)
        workAreaToggle.target = self; workAreaToggle.action = #selector(changeWorkArea)
        content.addSubview(workAreaToggle)
        label("Adjusts detected fill, zoom and snap actions. Manually moved windows can overlap.\nPaused during auto-hide. Existing window sizes stay as they are when disabled.",y: workAreaY-9,size: 11)
        for view in content.subviews where view.frame.minY >= workAreaY-9 { view.frame.origin.y += 126 }
        rectangleToggle.frame = NSRect(x: 24,y: workAreaY+76,width: 482,height: 26)
        rectangleToggle.target = self; rectangleToggle.action = #selector(changeRectangle)
        content.addSubview(rectangleToggle)
        label("Matches Rectangle’s gap to the bar. Restores your previous gap when disabled.\nWhen an update is ready, closing Settings offers to restart Rectangle.",y: workAreaY+39,size: 11)
        rectangleStatus.frame = NSRect(x: 24,y: workAreaY-2,width: 300,height: 40)
        rectangleStatus.font = .systemFont(ofSize: 11); rectangleStatus.textColor = .secondaryLabelColor
        content.addSubview(rectangleStatus)
        rectangleRestart.frame = NSRect(x: 334,y: workAreaY+3,width: 176,height: 30)
        rectangleRestart.bezelStyle = .rounded
        rectangleRestart.target = self; rectangleRestart.action = #selector(restartRectangle)
        content.addSubview(rectangleRestart)
        let floatingY = buttonWidth.frame.minY-38
        for view in content.subviews where view.frame.minY >= floatingY { view.frame.origin.y += 88 }
        label("Outer margins",y: floatingY+38,width: 130)
        floatingGap.frame = NSRect(x: 165,y: floatingY+48,width: 255,height: 24)
        floatingGap.target = self; floatingGap.action = #selector(changeFloatingGap)
        floatingGap.setAccessibilityLabel("Outer margins")
        floatingGap.toolTip = "Equal top, bottom, left and right margins in both layouts: 0–24 pt. Capsule spacing is adjusted separately."
        content.addSubview(floatingGap)
        floatingGapAmount.frame = NSRect(x: 438,y: floatingY+51,width: 68,height: 18)
        content.addSubview(floatingGapAmount)
        label("Between capsules",y: floatingY-6,width: 130)
        capsuleGap.frame = NSRect(x: 165,y: floatingY+4,width: 255,height: 24)
        capsuleGap.numberOfTickMarks = 17
        capsuleGap.allowsTickMarkValuesOnly = true
        capsuleGap.target = self; capsuleGap.action = #selector(changeCapsuleGap)
        capsuleGap.setAccessibilityLabel("Between capsules")
        capsuleGap.toolTip = "Space between capsules in both layouts: 0–16 pt in 1 pt steps; default 5 pt. Outer margins and bar height stay unchanged."
        content.addSubview(capsuleGap)
        capsuleGapAmount.frame = NSRect(x: 438,y: floatingY+7,width: 68,height: 18)
        content.addSubview(capsuleGapAmount)
        let previewBoundary = previewToggle.frame.maxY
        let previewY = previewBoundary+8
        for view in content.subviews where view.frame.minY >= previewBoundary { view.frame.origin.y += 44 }
        label("Preview height",y: previewY-6,width: 130)
        previewHeight.frame = NSRect(x: 165,y: previewY+4,width: 255,height: 24)
        previewHeight.numberOfTickMarks = 21; previewHeight.allowsTickMarkValuesOnly = true
        previewHeight.target = self; previewHeight.action = #selector(changePreviewHeight)
        previewHeight.setAccessibilityLabel("Preview image height")
        previewHeight.toolTip = "Same image height for every window, from 120–320 pt in 10 pt steps. Width follows each window’s proportions."
        content.addSubview(previewHeight)
        previewHeightAmount.frame = NSRect(x: 438,y: previewY+7,width: 68,height: 18)
        content.addSubview(previewHeightAmount)
        let alignmentBoundary = barSize.frame.maxY
        let alignmentY = alignmentBoundary+8
        for view in content.subviews where view.frame.minY >= alignmentBoundary { view.frame.origin.y += 44 }
        label("Alignment",y: alignmentY-6,width: 130)
        alignment.frame = NSRect(x: 165,y: alignmentY+4,width: 330,height: 26)
        alignment.target = self; alignment.action = #selector(changeAlignment)
        alignment.setAccessibilityLabel("Taskbar alignment")
        alignment.toolTip = "Align window capsules to the left or center of each display. The recovery control stays on the right when needed."
        content.addSubview(alignment)
        let shelfY = alignmentY-6
        for view in content.subviews where view.frame.minY >= shelfY { view.frame.origin.y += 44 }
        label("Launchpad",y: shelfY,width: 130)
        let shelfButton = NSButton(title: "Size & Grid…",target: self,action: #selector(showShelfSettings))
        shelfButton.frame = NSRect(x: 165,y: shelfY+4,width: 330,height: 28)
        shelfButton.setAccessibilityIdentifier("shelf-settings"); content.addSubview(shelfButton)
        let delayBoundary = previewToggle.frame.maxY
        for view in content.subviews where view.frame.minY >= delayBoundary { view.frame.origin.y += 88 }
        for (index,entry) in [("Show delay",previewShowDelay,previewShowAmount,#selector(changePreviewShowDelay)),
                              ("Hide delay",previewHideDelay,previewHideAmount,#selector(changePreviewHideDelay))].enumerated() {
            let (title,slider,amount,action) = entry
            let y = delayBoundary + 8 + Double(1-index)*44
            label(title,y: y-6,width: 130)
            slider.frame = NSRect(x: 165,y: y+4,width: 255,height: 24)
            slider.numberOfTickMarks = 31; slider.allowsTickMarkValuesOnly = true
            slider.target = self; slider.action = action
            slider.setAccessibilityLabel("Preview " + title.lowercased())
            content.addSubview(slider)
            amount.frame = NSRect(x: 438,y: y+7,width: 78,height: 18); content.addSubview(amount)
        }
        let iconBoundary = capsuleGap.frame.maxY + 8
        for view in content.subviews where view.frame.minY >= iconBoundary { view.frame.origin.y += 36 }
        edgeIconsToggle.frame = NSRect(x: 24,y: iconBoundary,width: 482,height: 26)
        edgeIconsToggle.target = self; edgeIconsToggle.action = #selector(changeEdgeIcons)
        edgeIconsToggle.toolTip = "Align app icons to the left, top and bottom edges. Off: 80% height. Launchpad remains at 65%."
        content.addSubview(edgeIconsToggle)
        content.frame.size.height += 128
        scroll.contentView.scroll(to: NSPoint(x: 0,y: max(0,content.frame.height-visibleHeight)))
        scroll.reflectScrolledClipView(scroll.contentView)
        updateStatus()
    }
    func show() { updateStatus(); NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil) }
    func updateStatus() {
        guard let c = controller else { return }
        access.stringValue = AXIsProcessTrusted() ? "✓ \(WindowControlPermission.name) enabled" : "\(WindowControlPermission.name) required for window control"
        recording.stringValue = c.snapshots.permitted ? "✓ Screen Recording enabled" : "Screen Recording optional for previews"
        autoHideToggle.state = c.settings.autoHideTaskbar ? .on : .off
        workAreaToggle.state = c.settings.keepTaskbarSpaceClear ? .on : .off
        rectangleToggle.state = c.rectangle.enabled ? .on : .off
        rectangleToggle.isEnabled = c.rectangle.canEnable || (c.rectangle.enabled && !c.rectangle.restarting)
        rectangleStatus.stringValue = c.rectangle.summary(c)
        rectangleRestart.isEnabled = c.rectangle.needsRestart && !c.rectangle.restarting

        liveBlurToggle.state = c.settings.experimentalLiveBlur ? .on : .off
        spaceToggle.state = c.settings.allSpaces ? .on : .off
        groupToggle.state = c.settings.groupItemsByApp ? .on : .off
        mergeMode.selectedSegment = AppMergeMode.allCases.firstIndex(of: c.settings.mergeMode) ?? 1
        mergeMode.isEnabled = c.settings.groupItemsByApp
        mergedNameToggle.state = c.settings.showMergedAppName ? .on : .off
        mergedNameToggle.isEnabled = c.settings.groupItemsByApp && c.settings.mergeMode != .never
        edgeIconsToggle.state = c.settings.edgeToEdgeAppIcons ? .on : .off
        previewToggle.state = c.settings.previews ? .on : .off
        animationToggle.state = c.settings.cornerAnimation ? .on : .off
        theme.selectItem(at: ["system","black","white"].firstIndex(of: c.settings.theme) ?? 0)
        fullscreenRevealDelay.doubleValue = c.settings.fullscreenRevealDelay
        fullscreenRevealAmount.stringValue = "\(Int((c.settings.fullscreenRevealDelay*1000).rounded())) ms"
        buttonWidth.doubleValue = c.settings.buttonWidth
        buttonWidthAmount.stringValue = "\(Int(c.settings.buttonWidth)) pt"
        previewShowDelay.doubleValue = c.settings.previewShowDelay
        previewHideDelay.doubleValue = c.settings.previewHideDelay
        previewShowAmount.stringValue = "\(Int(previewShowDelay.doubleValue)) ms"
        previewHideAmount.stringValue = "\(Int(previewHideDelay.doubleValue)) ms"
        previewShowDelay.isEnabled = c.settings.previews
        previewHideDelay.isEnabled = c.settings.previews
        previewHeight.doubleValue = c.settings.previewHeight
        previewHeightAmount.stringValue = "\(Int(previewHeight.doubleValue)) pt"
        floatingGap.doubleValue = c.settings.floatingGap
        floatingGapAmount.stringValue = "\(Int(floatingGap.doubleValue)) pt"
        capsuleGap.doubleValue = c.settings.floatingCapsuleGap
        capsuleGap.isEnabled = true
        capsuleGapAmount.stringValue = "\(Int(capsuleGap.doubleValue)) pt"
        alignment.selectedSegment = c.settings.alignment == .left ? 0 : 1
        barSize.selectedSegment = c.settings.barSize.rawValue
        layout.selectedSegment = c.settings.layout.rawValue
        opacity.doubleValue = c.settings.backgroundOpacity*100; amount.stringValue = "\(Int(c.settings.backgroundOpacity*100))%"
        let areaStatus = c.settings.keepTaskbarSpaceClear && !c.settings.autoHideTaskbar
            ? "Fill/snap adjustment on. \(c.workArea.pausedCount) refusing/conflicting windows paused."
            : "The taskbar overlays the bottom edge; Dock settings are unchanged."
        status.stringValue = c.notice.isEmpty ? "One bar per display. Full-screen apps hide their display’s bar.\n\(areaStatus)" : c.notice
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
    @objc func changeRectangle() {
        guard let c = controller else { return }
        c.rectangle.setEnabled(rectangleToggle.state == .on,controller: c)
        updateStatus()
    }
    @objc func restartRectangle() {
        confirmRectangleRestart(closeAfter: false)
    }
    private func confirmRectangleRestart(closeAfter: Bool) {
        guard !presentingRectangleRestart, window.attachedSheet == nil,
              let c = controller, !c.rectangle.restarting else { return }
        c.rectangle.refresh(c)
        updateStatus()
        guard c.rectangle.needsRestart, c.rectangle.error.isEmpty else {
            if closeAfter { window.orderOut(nil) }
            return
        }
        presentingRectangleRestart = true
        let alert = NSAlert()
        alert.messageText = "Restart Rectangle to apply the gap?"
        alert.informativeText = "Your updated gap is saved. Restart Rectangle to use it for new window arrangements."
        alert.addButton(withTitle: "Restart Rectangle")
        alert.addButton(withTitle: closeAfter ? "Later" : "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.presentingRectangleRestart = false
            if response == .alertFirstButtonReturn {
                c.rectangle.refresh(c)
                guard c.rectangle.error.isEmpty else { self.updateStatus(); return }
                if c.rectangle.needsRestart { c.rectangle.restart() }
            }
            if closeAfter { self.window.orderOut(nil) }
        }
    }
    @objc func changeWorkArea() { controller?.settings.keepTaskbarSpaceClear = workAreaToggle.state == .on }
    @objc func changeAutoHide() { controller?.settings.autoHideTaskbar = autoHideToggle.state == .on }
    @objc func changeFullscreenRevealDelay() {
        controller?.settings.fullscreenRevealDelay = (fullscreenRevealDelay.doubleValue*10).rounded()/10
    }
    @objc func showShelfSettings() {
        guard let controller else { return }
        controller.shelf.dismiss(.settings)
        if shelfSettings == nil { shelfSettings = ShelfSettingsWindow(settings: controller.settings) }
        shelfSettings?.show()
    }
    @objc func changeAlignment() { controller?.settings.alignment = alignment.selectedSegment == 0 ? .left : .center }
    @objc func changePreviewShowDelay() { controller?.settings.previewShowDelay = previewShowDelay.doubleValue }
    @objc func changePreviewHideDelay() { controller?.settings.previewHideDelay = previewHideDelay.doubleValue }
    @objc func changePreviewHeight() { controller?.settings.previewHeight = previewHeight.doubleValue }
    @objc func changeFloatingGap() { controller?.settings.floatingGap = floatingGap.doubleValue.rounded() }
    @objc func changeCapsuleGap() { controller?.settings.floatingCapsuleGap = capsuleGap.doubleValue.rounded() }
    @objc func changeBarSize() {
        if let size = TaskbarSize(rawValue: barSize.selectedSegment) { controller?.settings.barSize = size }
    }
    @objc func changeButtonWidth() { controller?.settings.buttonWidth = buttonWidth.doubleValue.rounded() }
    @objc func changeLiveBlur() { controller?.settings.experimentalLiveBlur = liveBlurToggle.state == .on }
    @objc func changeSpaces() { controller?.settings.allSpaces = spaceToggle.state == .on }
    @objc func changeGrouping() { controller?.setGroupItemsByApp(groupToggle.state == .on) }
    @objc func changeMergeMode() {
        guard AppMergeMode.allCases.indices.contains(mergeMode.selectedSegment) else { return }
        controller?.settings.mergeMode = AppMergeMode.allCases[mergeMode.selectedSegment]
    }
    @objc func changeMergedName() { controller?.settings.showMergedAppName = mergedNameToggle.state == .on }
    @objc func changeEdgeIcons() { controller?.settings.edgeToEdgeAppIcons = edgeIconsToggle.state == .on }
    @objc func changePreview() { controller?.settings.previews = previewToggle.state == .on }
    @objc func changeAnimation() { controller?.settings.cornerAnimation = animationToggle.state == .on }
    @objc func changeTheme() { controller?.settings.theme = ["system","black","white"][theme.indexOfSelectedItem] }
    @objc func changeLayout() {
        if let selected = TaskbarLayout(rawValue: layout.selectedSegment) { controller?.settings.layout = selected }
    }
    @objc func changeOpacity() {
        guard let controller else { return }
        controller.settings.backgroundOpacity = opacity.doubleValue/100
    }
    @objc func restoreAll() { Task { await controller?.restoreAll(); controller?.refresh() } }
    @objc func close() { confirmRectangleRestart(closeAfter: true) }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        close()
        return false
    }
}
