import AppKit
import ScreenCaptureKit

extension E2ERunner {
    func previewImageRect(_ card:PreviewCard) -> CGRect {
        guard let rect = card.imageScreenRect else { check("Rendered preview image exists before input",false); inputBlocked = true; return .zero }
        return rect
    }
    func previewActionRect(_ card:PreviewCard,_ kind:PreviewAction) -> CGRect {
        guard let rect = card.actionScreenRect(kind) else { check("Rendered preview action geometry exists before input",false); inputBlocked = true; return .zero }
        return rect
    }

    func verifyPreviewActions(_ window: TrackedWindow) async {
        await hover(controller.anchor(for: window)); await pause(0.5)
        guard let card = controller.preview.cards.first(where: { $0.identity == window.identity }) else {
            check("Locate preview action row",false); return
        }
        check("Preview title spans the card and controls sit inside the snapshot",
              card.geometry.title == NSRect(x:8,y:card.geometry.image.maxY+8,width:card.geometry.size.width-16,height:32) &&
              card.geometry.image.contains(card.geometry.actions) &&
              card.displayName == (window.title.isEmpty ? window.appName : window.title))
        await verifyActionReveal(card)
        await click(previewActionRect(card,.minimizeWindow))
        let minimized = await wait(8) { self.fixtureWindows().first { ($0["id"] as? NSNumber)?.uint32Value == window.identity.windowID }?["minimized"] as? Bool == true }
        check("Native preview minimize button minimizes the selected external window",minimized)
        _ = await controller.action(window.identity,"focus")
        let restored = await wait(8) { self.fixtureWindows().first { ($0["id"] as? NSNumber)?.uint32Value == window.identity.windowID }?["minimized"] as? Bool == false }
        check("Preview-minimized window restores through normal activation",restored)
        await hover(controller.anchor(for: window)); await pause(0.5)
        let available = await wait(5) { self.controller.preview.cards.first?.newWindowAvailable == true }
        check("Preview discovers the external app's New Window menu command",available)
        let existing = Set(fixtureWindows().compactMap { ($0["id"] as? NSNumber)?.uint32Value })
        if let card = controller.preview.cards.first, available { await hover(previewActionRect(card,.newWindow)); await click(previewActionRect(card,.newWindow)) }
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

    func verifyActionReveal(_ card: PreviewCard) async {
        check("Preview action group starts hidden",!card.actionsPresented)
        await hover(previewImageRect(card)); await pause(0.2)
        check("Hover presents the window action group",card.actionsPresented)
        await screenshot("preview-actions-hover")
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
            samples.append(["seconds":Date().timeIntervalSince(start),"y":Double((controller.preview.presentationFrame ?? .zero).minY),"alpha":Double(controller.preview.presentationAlpha)])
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
        let from = (controller.preview.presentationFrame ?? .zero)
        let rect = controller.screenRect(targetButton)
        CGEvent(mouseEventSource: nil,mouseType: .mouseMoved,
                mouseCursorPosition: CGPoint(x: rect.midX,y: DisplayState.primaryHeight-rect.midY),mouseButton: .left)?.post(tap: .cghidEventTap)
        var samples: [[String:Any]] = []
        let start = Date()
        for _ in 0..<24 {
            samples.append(["seconds":Date().timeIntervalSince(start),"x":Double((controller.preview.presentationFrame ?? .zero).minX),
                            "y":Double((controller.preview.presentationFrame ?? .zero).minY),"alpha":Double(controller.preview.presentationAlpha),
                            "samePanel":controller.preview.panel === originalPanel])
            await pause(0.02)
        }
        let destination = (controller.preview.presentationFrame ?? .zero)
        let moving = samples.compactMap { $0["x"] as? Double }.contains { abs($0-from.minX) > 1 && abs($0-destination.minX) > 1 }
        check("Hover switches previews through one visible horizontally moving panel",
              controller.preview.cards.first?.identity == target.identity && abs(destination.minX-from.minX) > 10 &&
              samples.allSatisfy { ($0["samePanel"] as? Bool) == true && ($0["alpha"] as? Double ?? 0) >= 0.99 && abs(($0["y"] as? Double ?? 0)-from.minY) <= 1 } &&
              (NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || moving),
              detail: "From x \(from.minX) to \(destination.minX); intermediate motion \(moving)")
        controller.showPreview([window],button: button,display: display); await pause(0.05)
        let interrupted = (controller.preview.presentationFrame ?? .zero)
        controller.showPreview([target],button: targetButton,display: display)
        let continued = (controller.preview.presentationFrame ?? .zero)
        await pause(0.3)
        check("Rapid preview retargeting continues from its current position",
              controller.preview.panel === originalPanel && abs(interrupted.minX-continued.minX) <= 1 &&
              abs((controller.preview.presentationFrame ?? .zero).minX-destination.minX) <= 1 && !controller.preview.isSwitching)

        controller.preview.hide(animated: false)
        controller.showPreview([window],button: button,display: display); await pause(0.04)
        let opening = controller.preview.panel!, openingAlpha = controller.preview.presentationAlpha
        controller.showPreview([target],button: targetButton,display: display)
        let switchAlpha = controller.preview.presentationAlpha
        await pause(0.3)
        check("Switching during popup opening keeps the same panel and fade progress",
              controller.preview.panel === opening && switchAlpha >= openingAlpha-0.01 && controller.preview.presentationAlpha >= 0.99 &&
              controller.preview.cards.first?.identity == target.identity && !controller.preview.isSwitching)

        let smallWidth = (controller.preview.presentationFrame ?? .zero).width
        controller.showPreview([window]+others,button: button,display: display)
        await pause(0.05)
        let intermediateWidth = (controller.preview.presentationFrame ?? .zero).width
        await pause(0.3)
        check("Switching to a grouped preview resizes the existing popup smoothly",
              controller.preview.panel === opening && controller.preview.cards.count == others.count+1 && controller.preview.presentationAlpha >= 0.99 &&
              (controller.preview.presentationFrame ?? .zero).width > smallWidth && (NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ||
                (intermediateWidth > smallWidth && intermediateWidth < (controller.preview.presentationFrame ?? .zero).width)))
        await screenshot("16-preview-switch-group")
        controller.showPreview([target],button: targetButton,display: display); await pause(0.3)
        if let card = controller.preview.cards.first { await click(previewImageRect(card)) }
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
            card.scrollToVisible(); await pause(0.3)
            await hover(previewActionRect(card,.quitApp)); await click(previewActionRect(card,.quitApp))
        } else { check("Locate preview Quit button",false); return }
        let terminated = await wait(8) { NSRunningApplication(processIdentifier: window.identity.pid)?.isTerminated != false }
        check("Preview Quit requests normal termination of the selected app",terminated && FileManager.default.fileExists(atPath: folder.appendingPathComponent("quit-observed.txt").path))
    }
}
