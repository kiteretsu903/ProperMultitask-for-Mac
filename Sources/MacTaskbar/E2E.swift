import AppKit
import ApplicationServices
import ScreenCaptureKit
import TaskbarCore

// Legacy native E2E: a separate process owns the test windows; CGEvent injects mouse events;
// fixture.json is independent observation from the owner, not the taskbar's state model.
@MainActor final class E2ERunner {
    unowned let controller: TaskbarController
    var checks: [[String:Any]] = []
    var timer: Timer?
    var fixturePID: Int32?
    var running = false
    var inputBlocked = false
    var stage = "waiting_for_permissions"
    init(controller: TaskbarController) { self.controller = controller }
    var folder: URL { controller.stateDirectory }
    var windowActionsOnly: Bool { CommandLine.arguments.contains("--window-actions-only") }
    func start() {
        report()
        let fixture = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Taskbar Fixture.app")
        let config = NSWorkspace.OpenConfiguration()
        config.arguments = ["--state-dir",folder.path]
        config.activates = true
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: fixture,configuration: config) { app,error in
            DispatchQueue.main.async {
                guard let app else { self.check("Launch independent fixture",false,detail: error?.localizedDescription ?? "No process"); self.stage = "failed"; self.report(); return }
                self.fixturePID = app.processIdentifier; self.controller.service.onlyPID = app.processIdentifier
                self.controller.refresh()
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1,repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
            guard let self, !self.running, self.fixturePID != nil else { return }
            if AXIsProcessTrusted() && (self.windowActionsOnly || self.controller.snapshots.permitted) {
                self.running = true; self.timer?.invalidate()
                Task {
                    if #available(macOS 26.0, *), CommandLine.arguments.contains("--verify-sdr-only") {
                        self.stage = "running"; self.report()
                        let ready = await self.wait { self.controller.windows.count == 3 }
                        self.check("Independent fixture ready for SDR verification",ready)
                        if ready { await self.verifySDROutput() }
                        self.stage = self.checks.allSatisfy { $0["passed"] as? Bool == true } ? "passed" : "failed"
                        self.report(); self.controller.writeStatus()
                    } else if CommandLine.arguments.contains("--material-probe") { await self.runMaterialProbe() }
                    else { await self.run() }
                }
            } else { self.controller.writeStatus(); self.report() }
            }
        }
    }
    func check(_ name: String, _ passed: Bool, detail: String = "") {
        checks.append(["name":name,"passed":passed,"detail":detail]); report()
    }
    func report() {
        let result: [String:Any] = ["stage":stage,"checks":checks,"macOS":ProcessInfo.processInfo.operatingSystemVersionString,
            "accessibility":AXIsProcessTrusted(),"screenRecording":CGPreflightScreenCaptureAccess(),
            "physicalDisplayCount":controller.displays.count,"timestamp":ISO8601DateFormatter().string(from: Date()),
            "fixturePID":fixturePID ?? 0]
        if let data = try? JSONSerialization.data(withJSONObject: result,options: [.prettyPrinted,.sortedKeys]) {
            try? data.write(to: folder.appendingPathComponent("e2e-results.json"),options: .atomic)
        }
    }
    func currentAnchor(for window: TrackedWindow) -> NSRect {
        guard let current = controller.windows.first(where: { $0.identity == window.identity }) else {
            check("Window target still exists before input",false,detail: window.identity.token)
            inputBlocked = true
            return .zero
        }
        return controller.anchor(for: current)
    }
    func floatingGap(in panel: BarPanel) -> NSRect? {
        let controls = ([panel.shelfButton]+panel.buttons).map { controller.screenRect($0) }.sorted { $0.minX < $1.minX }
        for (left,right) in zip(controls,controls.dropFirst()) where right.minX-left.maxX > 1 {
            return NSRect(x: (left.maxX+right.minX)/2,y: left.midY,width: 1,height: 1)
        }
        return nil
    }
    func clickSetting(_ control: NSControl, fraction: CGFloat = 0.5) async {
        controller.settingsWindow?.show()
        control.scrollToVisible(control.bounds)
        control.window?.contentView?.layoutSubtreeIfNeeded()
        await pause(0.15)
        guard !control.isHidden, control.isEnabled, control.window?.isVisible == true,
              control.visibleRect.contains(control.bounds) else {
            check("Settings control is visible before click",false,detail: control.accessibilityLabel() ?? String(describing: type(of: control)))
            return
        }
        var hit = controller.screenRect(control)
        hit.origin.x += hit.width * fraction; hit.size.width = 1
        await click(hit); await pause()
    }
    func fixtureWindow(_ id: UInt32) -> [String:Any]? {
        fixtureWindows().first { ($0["id"] as? NSNumber)?.uint32Value == id }
    }
    func pause(_ seconds: Double = 0.6) async { try? await Task.sleep(nanoseconds: UInt64(seconds*1_000_000_000)) }
    func wait(_ seconds: Double = 6, until condition: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        repeat { if condition() { return true }; controller.refresh(); await pause(0.25) } while Date() < deadline
        return condition()
    }
    func fixtureWindows() -> [[String:Any]] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("fixture.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String:Any] else { return [] }
        return json["windows"] as? [[String:Any]] ?? []
    }
    func frame(_ id: UInt32) -> CGRect? {
        guard let row = fixtureWindow(id),
              let f = row["frame"] as? [Double], f.count == 4 else { return nil }
        return CGRect(x: f[0],y: f[1],width: f[2],height: f[3])
    }
    func click(_ rect: NSRect, refreshDuringPress: Bool = false) async {
        guard !inputBlocked else { return }
        let point = CGPoint(x: rect.midX,y: DisplayState.primaryHeight-rect.midY)
        // Floating panels update click-through from the actual cursor position.
        CGEvent(mouseEventSource: nil,mouseType: .mouseMoved,mouseCursorPosition: point,mouseButton: .left)?.post(tap: .cghidEventTap)
        await pause(0.1)
        var hit: AXUIElement?
        let hitResult = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit)
        var hitPID: pid_t = 0
        if let hit { AXUIElementGetPid(hit,&hitPID) }
        let owner: pid_t? = hitResult == .success ? hitPID : nil
        guard owner == getpid() || (fixturePID != nil && owner == fixturePID) else {
            inputBlocked = true
            check("Native input target belongs to this test",false,detail: "Unexpected covering window; automatic clicks stopped. Approve system prompts manually before rerunning.")
            return
        }
        for kind in [CGEventType.leftMouseDown,.leftMouseUp] {
            CGEvent(mouseEventSource: nil,mouseType: kind,mouseCursorPosition: point,mouseButton: .left)?.post(tap: .cghidEventTap)
            if kind == .leftMouseDown && refreshDuringPress { controller.refresh(); await pause(0.4) }
            await pause(0.05)
        }
    }
    func hover(_ rect: NSRect) async {
        guard !inputBlocked else { return }
        // Re-enter from outside: a click deliberately dismisses its current preview.
        CGEvent(mouseEventSource: nil,mouseType: .mouseMoved,mouseCursorPosition: CGPoint(x: rect.midX,y: DisplayState.primaryHeight-rect.maxY-260),mouseButton: .left)?.post(tap: .cghidEventTap)
        await pause(0.15)
        CGEvent(mouseEventSource: nil,mouseType: .mouseMoved,mouseCursorPosition: CGPoint(x: rect.midX,y: DisplayState.primaryHeight-rect.midY),mouseButton: .left)?.post(tap: .cghidEventTap)
    }
    func command(_ json: [String:Any]) {
        if let d = try? JSONSerialization.data(withJSONObject: json) { try? d.write(to: folder.appendingPathComponent("fixture-command.json"),options: .atomic) }
    }
    func screenshot(_ name: String) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { return }
            let scale = NSScreen.screens.first(where: {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.displayID
            })?.backingScaleFactor ?? 1
            let config = SCStreamConfiguration(); if #available(macOS 15.0, *) { config.captureDynamicRange = .SDR }
            config.width = Int(CGFloat(display.width)*scale); config.height = Int(CGFloat(display.height)*scale)
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display,excludingWindows: []),configuration: config)
            let rep = NSBitmapImageRep(cgImage: image)
            try rep.representation(using: .png,properties: [:])?.write(to: folder.appendingPathComponent(name+".png"))
        } catch { check("Screenshot \(name)",false,detail: error.localizedDescription) }
    }
    func appearanceBrightness(_ rect: NSRect) async throws -> Double {
        let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
            throw NSError(domain: "Missing appearance display",code: 1)
        }
        let config = SCStreamConfiguration()
        if #available(macOS 15.0, *) { config.captureDynamicRange = .SDR }
        config.sourceRect = NSRect(x: rect.minX-display.frame.minX,
                                   y: DisplayState.primaryHeight-rect.maxY-display.frame.minY,
                                   width: rect.width,height: rect.height)
        config.width = Int(rect.width*2); config.height = Int(rect.height*2); config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display,excludingWindows: []),configuration: config)
        let bitmap = NSBitmapImageRep(cgImage: image)
        var sum = 0.0
        for y in 0..<bitmap.pixelsHigh { for x in 0..<bitmap.pixelsWide {
            guard let color = bitmap.colorAt(x: x,y: y)?.usingColorSpace(.sRGB) else {
                throw NSError(domain: "Appearance pixel conversion",code: 2)
            }
            sum += (color.redComponent+color.greenComponent+color.blueComponent)/3
        } }
        return sum/Double(bitmap.pixelsWide*bitmap.pixelsHigh)
    }
    func verifyFloatingBackdrop(_ name: String) async {
        // A delayed hover preview can cover the exposed reference strip.
        CGEvent(mouseEventSource: nil,mouseType: .mouseMoved,mouseCursorPosition: CGPoint(x: 20,y: 200),mouseButton: .left)?.post(tap: .cghidEventTap)
        await pause(0.3); controller.preview.hide()
        let previousTheme = controller.settings.theme
        controller.settings.theme = "white"
        defer { controller.settings.theme = previousTheme }
        guard let panel = controller.panels[CGMainDisplayID()], let button = panel.buttons.first else {
            check(name+" backdrop measurement",false,detail: "Missing floating button"); return
        }
        let rect = controller.screenRect(button)
        // Empty space between the label and right edge, away from the rim.
        let sample = NSRect(x: rect.maxX-8,y: rect.midY-4,width: 4,height: 8)
        let reference = NSRect(x: panel.frame.midX,y: panel.frame.minY+90,width: 8,height: 8)
        do {
            command(["materialProbe":true,"solidWhite":true]); await pause(0.6)
            let white = try await appearanceBrightness(sample), whiteReference = try await appearanceBrightness(reference)
            await screenshot(name+"-white")
            command(["materialProbe":true,"solidBlack":true]); await pause(0.6)
            let black = try await appearanceBrightness(sample), blackReference = try await appearanceBrightness(reference)
            await screenshot(name+"-black")
            check(name+" visibly responds to the backdrop",whiteReference > 0.95 && blackReference < 0.05 && white-black > 0.04,
                  detail: String(format: "Capsule white %.4f / black %.4f; exposed reference %.4f / %.4f",white,black,whiteReference,blackReference))
        } catch { check(name+" backdrop measurement",false,detail: error.localizedDescription) }
        command(["materialProbe":false]); await pause(0.4)
    }
    private func fixtureFrames(excluding id: UInt32) -> [(UInt32,CGRect)]? {
        let ids = controller.windows.filter { $0.identity.windowID != id }.map(\.identity.windowID)
        let frames = ids.compactMap { sibling in frame(sibling).map { (sibling,$0) } }
        return !ids.isEmpty && frames.count == ids.count ? frames : nil
    }
    private func fixtureWindowsAreVisible(at frames: [(UInt32,CGRect)]?) -> Bool {
        frames?.allSatisfy { id, original in
            fixtureWindow(id)?["visible"] as? Bool == true &&
                fixtureWindow(id)?["minimized"] as? Bool == false &&
                frame(id).map { Geometry.approximatelyEqual($0,original) } == true
        } == true
    }
    private func fixtureHasFocus(_ id: WindowIdentity) -> Bool {
        fixtureWindow(id.windowID)?["key"] as? Bool == true &&
            NSWorkspace.shared.frontmostApplication?.processIdentifier == id.pid
    }
    func verifyNativeMinimize(_ window: TrackedWindow, original: CGRect) async {
        let id = window.identity
        let siblings = fixtureFrames(excluding:id.windowID)
        controller.preview.hide(animated:false)
        controller.cancelPreviewHover()
        let focused = await wait {
            self.fixtureHasFocus(id) && self.controller.focusFeedback == nil &&
                self.controller.windows.first(where: { $0.identity == id })?.focused == true
        }
        check("Target is focused before the native minimize test",focused)
        guard focused else { return }

        await click(currentAnchor(for: window))
        let minimized = await wait {
            self.fixtureWindow(id.windowID)?["minimized"] as? Bool == true &&
                self.controller.focusFeedback == nil &&
                self.controller.windows.first(where: { $0.identity == id })?.minimized == true
        }
        check("Clicking the active capsule uses native minimize",minimized,detail: controller.notice)
        check("Native minimize preserves the target frame and leaves siblings visible in place",
              minimized && frame(id.windowID).map { Geometry.approximatelyEqual($0,original) } == true &&
              fixtureWindowsAreVisible(at:siblings))
        guard minimized else { return }

        await click(currentAnchor(for: window))
        let restored = await wait {
            self.fixtureWindow(id.windowID)?["minimized"] as? Bool == false &&
                self.fixtureHasFocus(id) &&
                self.frame(id.windowID).map { Geometry.approximatelyEqual($0,original) } == true
        }
        check("Clicking the minimized capsule restores its original frame and focus",restored)
        check("Restoring the target leaves siblings visible in place",restored && fixtureWindowsAreVisible(at:siblings))
    }
    func verifyNativeUnhide(_ window: TrackedWindow, original: CGRect, previousFocus: TrackedWindow) async {
        let id = window.identity
        let siblings = fixtureFrames(excluding:id.windowID)
        _ = await controller.action(previousFocus.identity,"focus")
        let siblingFocused = await wait {
            self.fixtureHasFocus(previousFocus.identity) && self.controller.focusFeedback == nil
        }
        check("A different fixture window is focused before hiding the app",siblingFocused)
        guard siblingFocused else { return }

        command(["hide":true])
        let hidden = await wait {
            NSRunningApplication(processIdentifier:id.pid)?.isHidden == true &&
                self.controller.focusFeedback == nil &&
                self.controller.windows.first(where: { $0.identity == id })?.appHidden == true
        }
        check("Fixture app is hidden and its window remains in the inventory",hidden)
        guard hidden else { return }

        await click(currentAnchor(for: window))
        let activated = await wait {
            NSRunningApplication(processIdentifier:id.pid)?.isHidden == false && self.fixtureHasFocus(id) &&
                self.fixtureWindowsAreVisible(at:[(id.windowID,original)])
        }
        check("Clicking a hidden window capsule unhides its app and activates the target",activated)
        check("Unhiding the app returns siblings to their original frames",activated && fixtureWindowsAreVisible(at:siblings))
    }
    func verifyWindowActionsSurface(_ window: TrackedWindow) {
        check("Window context menu offers native actions",
              controller.contextMenu(window).items.filter { !$0.isSeparatorItem }.map(\.title) ==
              ["Activate","Minimize using macOS","Close window"])
        check("Menu-bar item offers settings and quit",
              controller.statusItem.menu?.items.filter { !$0.isSeparatorItem }.map(\.title) ==
              ["Settings…","Quit Mac Taskbar"])
        check("Fresh state directory has no legacy window recovery journal",
              !FileManager.default.fileExists(atPath:folder.appendingPathComponent("recovery.json").path))
    }
    func finish() {
        stage = checks.allSatisfy { $0["passed"] as? Bool == true } ? "passed" : "failed"
        report()
        controller.notice = "E2E \(stage). Results saved in \(folder.path)."
        controller.writeStatus()
    }

    func run() async {
        stage = "running"; report()
        controller.settingsWindow?.window.orderOut(nil)
        let discovered = await wait { self.controller.windows.count == 3 && self.controller.windows.allSatisfy { $0.identity.pid == self.fixturePID } }
        check("Discover three windows in a separate process",discovered)
        guard discovered, let first = controller.windows.first, let sibling = controller.windows.dropFirst().first,
              let original = frame(first.identity.windowID) else { stage = "failed"; report(); return }
        let expectedHeight = controller.settings.style.metrics.barHeight
        let expectedControlHeight = controller.settings.style.metrics.controlHeight
        check("Separate labeled buttons",controller.panels.values.flatMap(\.buttons).filter { $0.accessibilityIdentifier().hasPrefix("window-") }.count == 3)
        if !windowActionsOnly {
            check("Compact controls with material-appropriate margins on every display",controller.panels.count == controller.displays.count && controller.panels.values.allSatisfy { $0.frame.height == expectedHeight && $0.buttons.allSatisfy { $0.frame.height == expectedControlHeight } })
            check("Default standard-blur tint is 0%; current-Space filtering is enabled",controller.settings.backgroundOpacity == 0 && !controller.settings.allSpaces)
            check("Continuous bar is the default layout",!controller.settings.floatingCapsules)
            check("Frosted capsules use standard material and image views default to SDR",NSImageView.defaultPreferredImageDynamicRange == .standard && controller.panels.values.flatMap(\.buttons).allSatisfy(\.usesNativeFrost))
        }
        _ = await controller.action(sibling.identity,"focus")
        let ready = await wait { self.controller.windows.first { $0.identity == sibling.identity }?.focused == true }
        check("Sibling is focused before activation click",ready)
        await click(currentAnchor(for: first),refreshDuringPress: true)
        let focused = await wait { self.controller.windows.first { $0.identity == first.identity }?.focused == true }
        check("Real click survives inventory refresh and activates the selected window",focused,detail: "Target \(first.identity.windowID), focused \(controller.windows.filter(\.focused).map { $0.identity.windowID }), front app \(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0), notice \(controller.notice)")
        if windowActionsOnly {
            if focused {
                await verifyNativeMinimize(first,original:original)
                await verifyNativeUnhide(first,original:original,previousFocus:sibling)
            }
            verifyWindowActionsSurface(first)
            finish()
            return
        }
        await screenshot("01-taskbar")
        await hover(currentAnchor(for: first)); await pause(1.5)
        check("Hover opens a preview panel",controller.preview.panel?.isVisible == true)
        check("Preview has a real captured image",controller.snapshots.cached(first.identity) != nil)
        await screenshot("02-preview")
        await verifyPreviewActions(first)
        if !CommandLine.arguments.contains("--appearance-only") {
        await verifyNativeMinimize(first,original:original)
        await verifyNativeUnhide(first,original:original,previousFocus:sibling)
        await screenshot("03-restored")
        for display in controller.displays.dropFirst() {
            let target = CGRect(x: display.geometry.frame.minX+180,y: display.geometry.frame.minY+100,width: original.width,height: original.height)
            command(["move":first.identity.windowID,"origin":[target.minX,target.minY]])
            let routed = await wait { self.controller.windows(on: display).contains { $0.identity == first.identity } }
            check("Window moves to physical display \(display.geometry.id)'s bar",routed)
            if routed {
                _ = await controller.action(first.identity,"focus")
                let focused = await wait { self.controller.windows.first { $0.identity == first.identity }?.focused == true }
                check("Window is focused on physical display \(display.geometry.id)",focused)
                if focused { await verifyNativeMinimize(first,original:target) }
            }
            command(["move":first.identity.windowID,"origin":[original.minX,original.minY]])
            _ = await wait {
                self.frame(first.identity.windowID).map { Geometry.approximatelyEqual($0,original) } == true &&
                    self.controller.windows(on: self.controller.displays[0]).contains { $0.identity == first.identity }
            }
        }
        if let display = controller.displays.first {
            let originalSpace = controller.activeSpace(for: display)
            command(["fullscreen":first.identity.windowID])
            let entered = await wait(10) { self.controller.windows.first { $0.identity == first.identity }?.fullScreen == true && self.controller.panels[display.geometry.id]?.isVisible == false }
            check("Native full-screen Space hides only its own display's taskbar",entered && controller.displays.dropFirst().allSatisfy { controller.panels[$0.geometry.id]?.isVisible == true })
            // Reconcile more than once to catch AX temporarily omitting other-Space windows.
            await pause(1); controller.refresh(); await pause(1)
            check("Other-desktop windows survive full-screen inventory reconciliation",controller.windows.count == 3)
            check("Current-Space filter excludes sibling desktop windows",controller.windows(on: display).map(\.identity) == [first.identity])
            controller.settings.allSpaces = true
            check("All-Spaces filter retains all three windows during full screen",controller.windows(on: display).count == 3)
            controller.settings.allSpaces = false
            command(["fullscreen":first.identity.windowID])
            let exited = await wait(10) { self.controller.activeSpace(for: display) == originalSpace && self.controller.panels[display.geometry.id]?.isVisible == true && self.controller.windows(on: display).count == 3 }
            check("Leaving full screen restores the desktop's bar and three buttons",exited)
        }
        }
        if let panel = controller.panels.values.first {
            await click(controller.screenRect(panel.shelfButton)); await pause()
            if let button = controller.shelf.canvas?.settingsButton { await click(controller.screenRect(button)); await pause() }
            check("App Panel gear opens settings",controller.settingsWindow?.window.isVisible == true)
            if let settings = controller.settingsWindow {
                check("Unified native material uses one overlay",controller.panels.values.allSatisfy { $0.background.effectAlpha == 1 && $0.buttons.allSatisfy { $0.usesNativeFrost } })
                _ = await controller.action(sibling.identity,"focus")
                _ = await wait { self.controller.windows.first { $0.identity == sibling.identity }?.focused == true }
                await click(currentAnchor(for: first),refreshDuringPress: true)
                let standardFocused = await wait { self.controller.windows.first { $0.identity == first.identity }?.focused == true }
                check("Standard rounded button activates its window through a real held click",standardFocused)
                settings.show(page:.taskbar); await pause()
                await screenshot("06-standard-blur")
                settings.model.overlay.wrappedValue = 25
                let savedBlurOpacity = controller.settings.backgroundOpacity
                check("Overlay form binding persists",savedBlurOpacity > 0 && savedBlurOpacity < 0.5 && Settings(suite: "app.mactaskbar.e2e").backgroundOpacity == savedBlurOpacity)
                if #available(macOS 26.0, *) {
                    check("Overlay opacity persists with one native material",abs(settings.model.overlay.wrappedValue/100-savedBlurOpacity) < 0.001 && controller.panels.values.allSatisfy { $0.background.materialOpacity == savedBlurOpacity && $0.background.usesNativeFrost })
                    await screenshot("07-native-overlay")
                    settings.model.binding(\Settings.layout).wrappedValue = .floating
                    check("Floating capsules are optional and persist from Settings",controller.settings.floatingCapsules && Settings(suite: "app.mactaskbar.e2e").floatingCapsules && controller.panels.values.allSatisfy { $0.frame.height == expectedHeight && $0.background.hasFrostControls && $0.buttons.allSatisfy { $0.frame.minY == self.controller.settings.style.metrics.controlY && $0.frame.height == expectedControlHeight } })
                    settings.window.orderOut(nil)
                    command(["materialProbe":true]); await pause(0.8)
                    if let panel = controller.panels[CGMainDisplayID()] {
                        // The probe click can raise its fixture above the bar, so capture first.
                        await screenshot("09-floating-capsules")
                        if let gap = floatingGap(in: panel) { await click(gap) }
                        else { check("Floating layout exposes a measured gap",false) }
                        await pause(0.4)
                        let clicks = (try? String(contentsOf: folder.appendingPathComponent("material-probe-clicks.txt"),encoding: .utf8)).flatMap(Int.init) ?? 0
                        check("Floating layout gaps deliver real clicks to the external window",clicks > 0)
                    }
                    command(["materialProbe":true,"solidWhite":true]); await pause(0.4)
                    await screenshot("10-floating-white-background")
                    command(["materialProbe":false]); await pause(0.4)
                    await verifyFloatingBackdrop("11-floating-overlay")
                    settings.show(page:.taskbar); await pause()
                    controller.settings.backgroundOpacity = 0
                    settings.window.orderOut(nil); await pause()
                    await verifyFloatingBackdrop("12-floating-standard-zero-tint")
                    _ = await controller.action(sibling.identity,"focus")
                    _ = await wait { self.controller.windows.first { $0.identity == sibling.identity }?.focused == true }
                    await click(currentAnchor(for: first),refreshDuringPress: true)
                    let floatingFocused = await wait { self.controller.windows.first { $0.identity == first.identity }?.focused == true }
                    check("Standard floating capsule activates through a real held click",floatingFocused)
                    if let panel = controller.panels[CGMainDisplayID()] {
                        command(["materialProbe":true]); await pause(0.6)
                        let before = (try? String(contentsOf: folder.appendingPathComponent("material-probe-clicks.txt"),encoding: .utf8)).flatMap(Int.init) ?? 0
                        await screenshot("13-floating-standard-blur")
                        if let gap = floatingGap(in: panel) { await click(gap) }
                        else { check("Floating layout exposes a measured gap",false) }; await pause(0.4)
                        let after = (try? String(contentsOf: folder.appendingPathComponent("material-probe-clicks.txt"),encoding: .utf8)).flatMap(Int.init) ?? 0
                        check("Standard floating gaps deliver real clicks to the external window",after > before,detail: "Fixture clicks before \(before), after \(after)")
                    }
                    command(["materialProbe":false]); await pause(0.4)
                    let tintTheme = controller.settings.theme
                    controller.settings.theme = "white"
                    settings.show(page:.taskbar); await pause()
                    settings.model.overlay.wrappedValue = 99
                    check("Standard floating tint is adjustable and persists through its form binding",controller.settings.backgroundOpacity > 0.95 && Settings(suite: "app.mactaskbar.e2e").backgroundOpacity == controller.settings.backgroundOpacity)
                    settings.window.orderOut(nil)
                    command(["materialProbe":true,"solidBlack":true]); await pause(0.6)
                    // Creating the external probe can obscure the taskbar until
                    // its next render. Give both tint samples the same z-order;
                    // the zero-tint settings change below already renders it.
                    controller.render(); await pause(0.2)
                    if let button = controller.panels[CGMainDisplayID()]?.buttons.first {
                        let rect = controller.screenRect(button)
                        let sample = NSRect(x: rect.maxX-8,y: rect.midY-4,width: 4,height: 8)
                        do {
                            await screenshot("15-floating-tint-max")
                            let tinted = try await appearanceBrightness(sample)
                            controller.settings.backgroundOpacity = 0; await pause(0.4)
                            let untinted = try await appearanceBrightness(sample)
                            check("Standard floating tint visibly changes the capsule face",tinted-untinted > 0.10,
                                  detail: String(format: "White tint %.4f / zero tint %.4f over black",tinted,untinted)+"; theme \(controller.settings.theme), sample \(sample)")
                        } catch { check("Standard floating tint measurement",false,detail: error.localizedDescription) }
                    }
                    command(["materialProbe":false]); await pause(0.4)
                    controller.settings.theme = tintTheme
                    controller.settings.backgroundOpacity = savedBlurOpacity
                    settings.show(page:.taskbar); await pause()
                    settings.model.binding(\Settings.layout).wrappedValue = .continuous
                    check("Continuous layout restores and persists on both monitors",!controller.settings.floatingCapsules && !Settings(suite: "app.mactaskbar.e2e").floatingCapsules && controller.panels.values.allSatisfy { $0.frame.height == expectedHeight && !$0.ignoresMouseEvents })
                }
                settings.model.binding(\Settings.allSpaces).wrappedValue.toggle()
                check("Settings form binding changes desktop filter",controller.settings.allSpaces)
                check("Desktop setting persisted",Settings(suite: "app.mactaskbar.e2e").allSpaces)
                await screenshot("04-settings")
                settings.model.binding(\Settings.allSpaces).wrappedValue.toggle()
                settings.window.orderOut(nil)
            }
        }
        if #available(macOS 26.0, *), CommandLine.arguments.contains("--verify-sdr") { await verifySDROutput() }
        await verifyAppIconRendering()
        command(["add":min(38,Int((controller.displays.first?.geometry.frame.width ?? 1400)/100)+3)])
        let crowded = await wait(15) { self.controller.panels.values.contains { $0.buttons.contains { $0.count > 1 } } }
        check("Crowding automatically groups same-app windows",crowded)
        if let button = controller.panels.values.flatMap(\.buttons).first(where: { $0.count > 1 }) {
            await click(controller.screenRect(button)); await pause(1)
            check("Grouped button opens window chooser",controller.preview.panel?.isVisible == true)
            await screenshot("05-grouped")
            let card = controller.preview.cards.first { $0.identity == first.identity }
            if let card {
                card.scrollToVisible(card.bounds); await pause(0.3)
                await hover(controller.screenRect(card.actions.close)); await click(controller.screenRect(card.actions.close)); await pause()
            }
            else { check("Locate selected window close button in grouped preview",false) }
        }
        let removed = await wait(8) { !self.controller.windows.contains { $0.identity == first.identity } }
        check("Preview close button closes the external window and removes its taskbar item",removed && !fixtureWindows().contains { ($0["id"] as? NSNumber)?.uint32Value == first.identity.windowID })
        verifyWindowActionsSurface(first)
        await verifyPreviewQuit()
        finish()
    }

    func runMaterialProbe() async {
        stage = "probing_materials"; report()
        controller.settingsWindow?.window.orderOut(nil)
        command(["materialProbe":true]); await pause(1)
        controller.settings.theme = "white"
        for opacity in [0.0,0.5,1.0] {
            controller.settings.backgroundOpacity = opacity
            await pause(1)
            await screenshot("probe-overlay-\(Int(opacity*100))")
        }
        command(["materialProbe":false]); controller.settings.backgroundOpacity = 0
        stage = "probe_captured"; report()
    }
}
