import AppKit
import ScreenCaptureKit

extension E2ERunner {
    func verifyPreviewActions(_ window: TrackedWindow) async {
        await hover(controller.anchor(for: window)); await pause(0.5)
        guard let card = controller.preview.cards.first(where: { $0.identity == window.identity }) else {
            check("Locate preview action row",false); return
        }
        check("Preview title and action row are above the snapshot",card.titleLabel.superview?.frame.midY == card.actions.frame.midY && card.actions.frame.minY > card.image.frame.maxY && card.titleLabel.stringValue == (window.title.isEmpty ? window.appName : window.title))
        await verifyIdleActionColors(card.actions)
        await click(controller.screenRect(card.actions.minimize))
        let minimized = await wait(8) { self.fixtureWindows().first { ($0["id"] as? NSNumber)?.uint32Value == window.identity.windowID }?["minimized"] as? Bool == true }
        check("Native preview minimize button minimizes the selected external window",minimized)
        _ = await controller.action(window.identity,"focus")
        let restored = await wait(8) { self.fixtureWindows().first { ($0["id"] as? NSNumber)?.uint32Value == window.identity.windowID }?["minimized"] as? Bool == false }
        check("Preview-minimized window restores through normal activation",restored)
        await hover(controller.anchor(for: window)); await pause(0.5)
        let available = await wait(5) { self.controller.preview.cards.first?.actions.newWindow.isEnabled == true }
        check("Preview discovers the external app's New Window menu command",available)
        let existing = Set(fixtureWindows().compactMap { ($0["id"] as? NSNumber)?.uint32Value })
        if let button = controller.preview.cards.first?.actions.newWindow, available { await click(controller.screenRect(button)) }
        let created = await wait(8) { self.fixtureWindows().contains { !existing.contains(($0["id"] as? NSNumber)?.uint32Value ?? 0) } }
        check("Preview plus invokes New Window in the selected app",created)
        _ = await wait { self.controller.windows.contains { !existing.contains($0.identity.windowID) } }
        if let extra = controller.windows.first(where: { !existing.contains($0.identity.windowID) }) {
            _ = await controller.action(extra.identity,"close")
            _ = await wait { self.controller.windows.count == existing.count }
        }
        check("New-window test cleans up only its additional fixture window",controller.windows.count == existing.count && fixtureWindows().count == existing.count)
        _ = await controller.action(window.identity,"focus")
        await pause(0.4)
        await verifyPreviewTransition(window)
    }

    func verifyIdleActionColors(_ bar: PreviewActionBar) async {
        // Capture before any action is clicked. Measure colored silhouettes,
        // independently of button flags or layer configuration.
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly: true)
            let rect = controller.screenRect(bar)
            let cg = NSRect(x: rect.minX,y: DisplayState.primaryHeight-rect.maxY,width: rect.width,height: rect.height)
            guard let display = content.displays.first(where: { $0.frame.contains(NSPoint(x: cg.midX,y: cg.midY)) }) else {
                check("Locate display for idle action colors",false); return
            }
            let config = SCStreamConfiguration(); config.sourceRect = cg.offsetBy(dx: -display.frame.minX,dy: -display.frame.minY)
            config.width = Int(rect.width*2); config.height = Int(rect.height*2); config.showsCursor = false
            if #available(macOS 15.0, *) { config.captureDynamicRange = .SDR }
            let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display,excludingWindows: []),configuration: config)
            let bitmap = NSBitmapImageRep(cgImage: image)
            try bitmap.representation(using: .png,properties: [:])?.write(to: folder.appendingPathComponent("preview-actions-idle.png"))
            var dimensions: [(Int,Int)] = []
            for (i,button) in [bar.quit,bar.close,bar.minimize,bar.newWindow].enumerated() {
                var pixels: [(Int,Int)] = []
                for y in 8..<56 { for x in Int(button.frame.minX*2)..<Int(button.frame.maxX*2) {
                    guard let color = bitmap.colorAt(x: x,y: y)?.usingColorSpace(.sRGB) else { continue }
                    let r = color.redComponent, g = color.greenComponent, b = color.blueComponent
                    let matches: Bool
                    switch i {
                    case 0: matches = r > 0.45 && b > 0.5 && g < min(r,b)*0.65
                    case 1: matches = r > 0.65 && r > g+0.2 && r > b+0.2
                    case 2: matches = r > 0.7 && g > 0.55 && b < 0.4
                    default: matches = b > 0.7 && b > r+0.25 && b > g+0.15
                    }
                    if matches { pixels.append((x,y)) }
                } }
                let xs = pixels.map(\.0), ys = pixels.map(\.1)
                dimensions.append(pixels.isEmpty ? (0,0) : (xs.max()!-xs.min()!+1,ys.max()!-ys.min()!+1))

            }
            check("All four idle action circles are colored and the same size",dimensions.allSatisfy { (22...26).contains($0.0) && (22...26).contains($0.1) } &&
                  (dimensions.map(\.0).max()! - dimensions.map(\.0).min()! <= 2),
                  detail: "Purple/red/yellow/blue silhouette sizes at 2x: \(dimensions)")
            check("Preview action symbols remain hidden outside hover",[bar.quit,bar.close,bar.minimize,bar.newWindow].allSatisfy { !$0.symbolsVisible })
        } catch { check("Capture idle action colors",false,detail: error.localizedDescription) }
    }

    func verifyPreviewTransition(_ window: TrackedWindow) async {
        guard let display = controller.displays.first(where: { controller.panels[$0.geometry.id]?.buttons.contains(where: { $0.accessibilityIdentifier() == "window-\(window.identity.windowID)" }) == true }),
              let button = controller.panels[display.geometry.id]?.buttons.first(where: { $0.accessibilityIdentifier() == "window-\(window.identity.windowID)" }) else { return }
        controller.preview.hide(animated: false)
        controller.showPreview([window],button: button,display: display)
        guard let opening = controller.preview.panel else { check("Preview transition creates a panel",false); return }
        var samples: [[String:Any]] = []
        let start = Date()
        for _ in 0..<16 {
            samples.append(["seconds":Date().timeIntervalSince(start),"y":Double(opening.frame.minY),"alpha":Double(opening.alphaValue)])
            await pause(0.02)
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
           let first = samples.first?["y"] as? Double, let last = samples.last?["y"] as? Double {
            let intermediates = samples.compactMap { $0["y"] as? Double }.filter { $0 > first && $0 < last }
            check("Preview opening visibly progresses and settles",last-first > 5 && !intermediates.isEmpty && !controller.preview.isPresenting,
                  detail: "Start y \(first), settled y \(last), intermediate frames \(intermediates.count)")
            let early = samples.first { (($0["seconds"] as? Double) ?? 1) > 0.04 }
            let progress = early?["alpha"] as? Double ?? 0
            let elapsed = early?["seconds"] as? Double ?? 1
            check("Preview opening follows a nonlinear ease-out",elapsed < 0.15 && progress > elapsed/0.22+0.15,
                  detail: "Opacity \(progress) after \(elapsed) seconds of 0.22")
        }
        controller.preview.hide()
        await pause(0.07)
        let duringClose = opening.isVisible
        await pause(0.25)
        check("Preview collapse completes and removes its panel",!opening.isVisible && !controller.preview.isDismissing && (NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || duringClose))
        controller.showPreview([window],button: button,display: display); await pause(0.04)
        controller.preview.hide(); await pause(0.03)
        controller.showPreview([window],button: button,display: display)
        let replacement = controller.preview.panel
        await pause(0.35)
        check("Rapid preview reopen survives the older collapse completion",replacement?.isVisible == true && controller.preview.panel === replacement && !controller.preview.isPresenting)
        if let data = try? JSONSerialization.data(withJSONObject: samples,options: [.prettyPrinted,.sortedKeys]) {
            try? data.write(to: folder.appendingPathComponent("preview-opening-frames.json"),options: .atomic)
        }
        await screenshot("14-preview-action-layout")
        await verifyPreviewSwitching(window,button: button,display: display)
        controller.preview.hide(animated: false)
    }

    func verifyPreviewSwitching(_ window: TrackedWindow, button: TaskButton, display: DisplayState) async {
        let others = controller.windows(on: display).filter { $0.identity != window.identity }
        guard let target = others.last, let targetButton = controller.panels[display.geometry.id]?.buttons.first(where: {
            $0.accessibilityIdentifier() == "window-\(target.identity.windowID)"
        }), let originalPanel = controller.preview.panel else {
            check("Locate distinct fixture previews for switching",false); return
        }
        let from = originalPanel.frame
        let rect = controller.screenRect(targetButton)
        CGEvent(mouseEventSource: nil,mouseType: .mouseMoved,
                mouseCursorPosition: CGPoint(x: rect.midX,y: DisplayState.primaryHeight-rect.midY),mouseButton: .left)?.post(tap: .cghidEventTap)
        var samples: [[String:Any]] = []
        let start = Date()
        for _ in 0..<24 {
            samples.append(["seconds":Date().timeIntervalSince(start),"x":Double(originalPanel.frame.minX),
                            "y":Double(originalPanel.frame.minY),"alpha":Double(originalPanel.alphaValue),
                            "samePanel":controller.preview.panel === originalPanel])
            await pause(0.02)
        }
        let destination = originalPanel.frame
        let moving = samples.compactMap { $0["x"] as? Double }.contains { abs($0-from.minX) > 1 && abs($0-destination.minX) > 1 }
        check("Hover switches previews through one visible horizontally moving panel",
              controller.preview.cards.first?.identity == target.identity && abs(destination.minX-from.minX) > 10 &&
              samples.allSatisfy { ($0["samePanel"] as? Bool) == true && ($0["alpha"] as? Double ?? 0) >= 0.99 && abs(($0["y"] as? Double ?? 0)-from.minY) <= 1 } &&
              (NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || moving),
              detail: "From x \(from.minX) to \(destination.minX); intermediate motion \(moving)")
        controller.showPreview([window],button: button,display: display); await pause(0.05)
        let interrupted = originalPanel.frame
        controller.showPreview([target],button: targetButton,display: display)
        let continued = originalPanel.frame
        await pause(0.3)
        check("Rapid preview retargeting continues from its current position",
              controller.preview.panel === originalPanel && abs(interrupted.minX-continued.minX) <= 1 &&
              abs(originalPanel.frame.minX-destination.minX) <= 1 && !controller.preview.isSwitching)

        controller.preview.hide(animated: false)
        controller.showPreview([window],button: button,display: display); await pause(0.04)
        let opening = controller.preview.panel!, openingAlpha = opening.alphaValue
        controller.showPreview([target],button: targetButton,display: display)
        let switchAlpha = opening.alphaValue
        await pause(0.3)
        check("Switching during popup opening keeps the same panel and fade progress",
              controller.preview.panel === opening && switchAlpha >= openingAlpha-0.01 && opening.alphaValue >= 0.99 &&
              controller.preview.cards.first?.identity == target.identity && !controller.preview.isSwitching)

        let smallWidth = opening.frame.width
        controller.showPreview([window]+others,button: button,display: display)
        await pause(0.05)
        let intermediateWidth = opening.frame.width
        await pause(0.3)
        check("Switching to a grouped preview resizes the existing popup smoothly",
              controller.preview.panel === opening && controller.preview.cards.count == others.count+1 && opening.alphaValue >= 0.99 &&
              opening.frame.width > smallWidth && (NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ||
                (intermediateWidth > smallWidth && intermediateWidth < opening.frame.width)))
        await screenshot("16-preview-switch-group")
        controller.showPreview([target],button: targetButton,display: display); await pause(0.3)
        if let select = controller.preview.cards.first?.select { await click(controller.screenRect(select)) }
        let focused = await wait { self.controller.windows.first { $0.identity == target.identity }?.focused == true }
        check("Switched preview activates its new target through a real click",focused)
        _ = await controller.action(window.identity,"focus")
        _ = await wait { self.controller.windows.first { $0.identity == window.identity }?.focused == true }
        if let data = try? JSONSerialization.data(withJSONObject: samples,options: [.prettyPrinted,.sortedKeys]) {
            try? data.write(to: folder.appendingPathComponent("preview-switch-frames.json"),options: .atomic)
        }
    }

    func verifyPreviewQuit() async {
        guard let window = controller.windows.first else { check("Locate fixture for preview Quit",false); return }
        // A grouped hover still identifies this exact fixture window's action row.
        await hover(controller.anchor(for: window)); await pause(0.7)
        if let card = controller.preview.cards.first(where: { $0.identity == window.identity }) {
            card.scrollToVisible(card.bounds); await pause(0.3)
            await click(controller.screenRect(card.actions.quit))
        } else { check("Locate preview Quit button",false); return }
        let terminated = await wait(8) { NSRunningApplication(processIdentifier: window.identity.pid)?.isTerminated != false }
        check("Preview Quit requests normal termination of the selected app",terminated && FileManager.default.fileExists(atPath: folder.appendingPathComponent("quit-observed.txt").path))
    }
}
