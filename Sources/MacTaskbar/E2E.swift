import AppKit
import ApplicationServices
import ScreenCaptureKit
import TaskbarCore

// Native E2E: separate process owns the test windows; CGEvent supplies real mouse input;
// fixture.json is independent observation from the owner, not the taskbar's state model.
@MainActor final class E2ERunner {
    unowned let controller: TaskbarController
    var checks: [[String:Any]] = []
    var timer: Timer?
    var fixturePID: Int32?
    var running = false
    var stage = "waiting_for_permissions"
    init(controller: TaskbarController) { self.controller = controller }
    var folder: URL { controller.stateDirectory }
    func start() {
        report()
        let fixture = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Taskbar Fixture.app")
        let config = NSWorkspace.OpenConfiguration(); config.arguments = ["--state-dir",folder.path]; config.activates = true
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
            if AXIsProcessTrusted() && self.controller.snapshots.permitted {
                self.running = true; self.timer?.invalidate()
                Task {
                    if CommandLine.arguments.contains("--material-probe") { await self.runMaterialProbe() }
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
        guard let row = fixtureWindows().first(where: { ($0["id"] as? NSNumber)?.uint32Value == id }),
              let f = row["frame"] as? [Double], f.count == 4 else { return nil }
        return CGRect(x: f[0],y: f[1],width: f[2],height: f[3])
    }
    func click(_ rect: NSRect, refreshDuringPress: Bool = false) async {
        let point = CGPoint(x: rect.midX,y: DisplayState.primaryHeight-rect.midY)
        for kind in [CGEventType.mouseMoved,.leftMouseDown,.leftMouseUp] {
            CGEvent(mouseEventSource: nil,mouseType: kind,mouseCursorPosition: point,mouseButton: .left)?.post(tap: .cghidEventTap)
            if kind == .leftMouseDown && refreshDuringPress { controller.refresh(); await pause(0.4) }
            await pause(0.05)
        }
    }
    func hover(_ rect: NSRect) async {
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
            let config = SCStreamConfiguration(); config.width = display.width; config.height = display.height; config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display,excludingWindows: []),configuration: config)
            let rep = NSBitmapImageRep(cgImage: image)
            try rep.representation(using: .png,properties: [:])?.write(to: folder.appendingPathComponent(name+".png"))
        } catch { check("Screenshot \(name)",false,detail: error.localizedDescription) }
    }
    func run() async {
        stage = "running"; report()
        controller.settingsWindow?.window.orderOut(nil)
        let discovered = await wait { self.controller.windows.count == 3 && self.controller.windows.allSatisfy { $0.identity.pid == self.fixturePID } }
        check("Discover three windows in a separate process",discovered)
        guard discovered, let first = controller.windows.first, let sibling = controller.windows.dropFirst().first,
              let original = frame(first.identity.windowID), let siblingOriginal = frame(sibling.identity.windowID) else { stage = "failed"; report(); return }
        let expectedHeight = BarMetrics.standardHeight
        let expectedControlHeight: CGFloat = controller.settings.liquidGlass ? 26 : 32
        check("Compact controls with material-appropriate margins on every display",controller.panels.count == controller.displays.count && controller.panels.values.allSatisfy { $0.frame.height == expectedHeight && $0.buttons.allSatisfy { $0.frame.height == expectedControlHeight } })
        check("Default standard-blur tint is 0%; current-Space filtering is enabled",controller.settings.backgroundOpacity == 0 && !controller.settings.allSpaces)
        check("Separate labeled buttons",controller.panels.values.flatMap(\.buttons).filter { $0.accessibilityIdentifier().hasPrefix("window-") }.count == 3)
        check("Continuous bar is the default layout",!controller.settings.floatingCapsules)
        if #available(macOS 27.0, *), controller.settings.liquidGlass {
            check("Native interactive glass is enabled on every capsule",controller.panels.values.flatMap(\.buttons).allSatisfy(\.hasInteractiveGlass))
        }
        _ = await controller.action(sibling.identity,"focus")
        let ready = await wait { self.controller.windows.first { $0.identity == sibling.identity }?.focused == true }
        check("Sibling is focused before activation click",ready)
        await click(controller.anchor(for: first),refreshDuringPress: true)
        let focused = await wait { self.controller.windows.first { $0.identity == first.identity }?.focused == true }
        check("Real click survives inventory refresh and activates the selected window",focused)
        await screenshot("01-taskbar")
        await hover(controller.anchor(for: first)); await pause(1.5)
        check("Hover opens a preview panel",controller.preview.panel?.isVisible == true)
        check("Preview has a real captured image",controller.snapshots.cached(first.identity) != nil)
        await screenshot("02-preview")
        if !CommandLine.arguments.contains("--appearance-only") {
        controller.preview.hide()
        await click(controller.anchor(for: first)); await pause(1)
        let hidden = await wait { self.controller.parked[first.identity] != nil && !self.controller.busy }
        check("Real click parks selected window",hidden,detail: controller.notice)
        let actual = frame(first.identity.windowID)
        check("Fixture independently confirms safe corner placement",actual.map { Geometry.isSafelyParked($0,owner: controller.parked[first.identity]?.displayID ?? 0,displays: controller.displays.map(\.geometry)) } ?? false,
              detail: actual.map(NSStringFromRect) ?? "No fixture frame")
        check("Sibling window stays in its original position",frame(sibling.identity.windowID).map { Geometry.approximatelyEqual($0,siblingOriginal) } ?? false)
        check("Parked window is not natively minimized",fixtureWindows().first { ($0["id"] as? NSNumber)?.uint32Value == first.identity.windowID }?["minimized"] as? Bool == false)
        check("Recovery journal written",RecoveryJournal.read(controller.journalURL)?.windows.contains { $0.identity == first.identity } == true)
        check("Custom minimize animation ran",controller.animationCount > 0 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        await screenshot("03-parked")
        await click(controller.anchor(for: first)); await pause(1)
        let restored = await wait { self.controller.parked[first.identity] == nil && (self.frame(first.identity.windowID).map { Geometry.approximatelyEqual($0,original) } ?? false) }
        check("Real click restores original window frame",restored)
        check("Successful restore clears journal entry",RecoveryJournal.read(controller.journalURL)?.windows.isEmpty == true)
        for display in controller.displays.dropFirst() {
            let target = CGRect(x: display.geometry.frame.minX+180,y: display.geometry.frame.minY+100,width: original.width,height: original.height)
            _ = await controller.move(first.identity,to: target)
            let routed = await wait { self.controller.windows(on: display).contains { $0.identity == first.identity } }
            check("Window moves to physical display \(display.geometry.id)'s bar",routed)
            _ = await controller.action(first.identity,"focus")
            _ = await wait { self.controller.windows.first { $0.identity == first.identity }?.focused == true }
            await click(controller.anchor(for: first)); await pause(1)
            let parkedThere = await wait { self.controller.parked[first.identity]?.displayID == display.geometry.id && !self.controller.busy }
            check("Corner hide works on physical display \(display.geometry.id)",parkedThere,detail: controller.notice)
            check("Other display's sibling remains in place",frame(sibling.identity.windowID).map { Geometry.approximatelyEqual($0,siblingOriginal) } ?? false)
            await click(controller.anchor(for: first)); await pause(1)
            let restoredThere = await wait { self.frame(first.identity.windowID).map { Geometry.approximatelyEqual($0,target) } ?? false }
            check("Restore returns to physical display \(display.geometry.id)",restoredThere)
            _ = await controller.move(first.identity,to: original)
            _ = await wait { self.controller.windows(on: self.controller.displays[0]).contains { $0.identity == first.identity } }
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
            await click(controller.screenRect(panel.gear)); await pause()
            check("Gear opens settings",controller.settingsWindow?.window.isVisible == true)
            if let settings = controller.settingsWindow {
                let effectRect = controller.screenRect(settings.effect)
                var segment = effectRect; segment.size.width /= 2
                await click(segment); await pause()
                check("Native settings switches both displays to standard blur and persists",!controller.settings.liquidGlass && !Settings(suite: "app.mactaskbar.e2e").liquidGlass && controller.panels.values.allSatisfy { !$0.background.liquidGlass && $0.buttons.allSatisfy { !$0.liquidGlass } && $0.background.materialOpacity == 0 && $0.background.effectAlpha == 1 })
                await screenshot("06-standard-blur")
                var opacityHit = controller.screenRect(settings.opacity)
                opacityHit.origin.x += opacityHit.width * 0.25; opacityHit.size.width = 1
                await click(opacityHit); await pause()
                let savedBlurOpacity = controller.settings.backgroundOpacity
                check("Standard blur tint changes through its visible slider and persists",!settings.opacity.isHidden && savedBlurOpacity < 0.5 && Settings(suite: "app.mactaskbar.e2e").backgroundOpacity == savedBlurOpacity)
                if #available(macOS 26.0, *) {
                    segment.origin.x += segment.width
                    await click(segment); await pause()
                    check("Native settings switches both displays to Liquid Glass and persists",controller.settings.liquidGlass && Settings(suite: "app.mactaskbar.e2e").liquidGlass && controller.panels.values.allSatisfy { $0.background.liquidGlass && $0.background.materialOpacity == nil && $0.background.glassUsesSystemOpacity && $0.background.effectAlpha == 1 && $0.buttons.allSatisfy { $0.alphaValue == 1 && $0.liquidGlass && $0.hasGlassSurface && $0.glassUsesSystemOpacity } })
                    check("Liquid Glass exposes no app opacity controls",settings.opacity.isHidden && !settings.opacity.isEnabled && settings.opacityLabel.isHidden && settings.amount.isHidden && !settings.systemGlassNote.isHidden)
                    // Returning to standard blur must retain that mode's own preference.
                    segment.origin.x -= segment.width
                    await click(segment); await pause()
                    check("Returning to standard blur restores its saved tint control",!settings.opacity.isHidden && settings.opacity.isEnabled && abs(settings.opacity.doubleValue/100-savedBlurOpacity) < 0.001)
                    segment.origin.x += segment.width
                    await click(segment); await pause()
                    await screenshot("07-liquid-glass")
                    var layoutHit = controller.screenRect(settings.layout); layoutHit.size.width /= 2
                    layoutHit.origin.x += layoutHit.width
                    await click(layoutHit); await pause()
                    check("Floating capsules are optional and persist from Settings",controller.settings.floatingCapsules && Settings(suite: "app.mactaskbar.e2e").floatingCapsules && controller.panels.values.allSatisfy { $0.frame.height == BarMetrics.glassHeight && $0.background.hasGlassContainer && $0.buttons.allSatisfy { $0.frame.minY == BarMetrics.shadowInset && $0.frame.height == 32 } })
                    settings.window.orderOut(nil)
                    command(["materialProbe":true]); await pause(0.8)
                    if let panel = controller.panels[CGMainDisplayID()] {
                        // The probe click can raise its fixture above the bar, so capture first.
                        await screenshot("09-floating-capsules")
                        await click(NSRect(x: panel.frame.midX,y: panel.frame.minY+24,width: 1,height: 1))
                        await pause(0.4)
                        let clicks = (try? String(contentsOf: folder.appendingPathComponent("material-probe-clicks.txt"),encoding: .utf8)).flatMap(Int.init) ?? 0
                        check("Floating layout gaps deliver real clicks to the external window",clicks > 0)
                    }
                    command(["materialProbe":false]); await pause(0.4)
                    settings.show(); await pause()
                    layoutHit.origin.x -= layoutHit.width
                    await click(layoutHit); await pause()
                    check("Continuous layout restores and persists on both monitors",!controller.settings.floatingCapsules && !Settings(suite: "app.mactaskbar.e2e").floatingCapsules && controller.panels.values.allSatisfy { $0.frame.height == 32 && !$0.ignoresMouseEvents })
                }
                var hit = controller.screenRect(settings.spaceToggle); hit.size.width = 20
                await click(hit); await pause()
                check("Actual settings checkbox changes desktop filter",controller.settings.allSpaces)
                check("Desktop setting persisted",Settings(suite: "app.mactaskbar.e2e").allSpaces)
                await screenshot("04-settings")
                await click(hit); await pause()
                settings.window.orderOut(nil)
            }
        }
        command(["add":min(38,Int((controller.displays.first?.geometry.frame.width ?? 1400)/100)+3)])
        let crowded = await wait(15) { self.controller.panels.values.contains { $0.buttons.contains { $0.count > 1 } } }
        check("Crowding automatically groups same-app windows",crowded)
        if let button = controller.panels.values.flatMap(\.buttons).first(where: { $0.count > 1 }) {
            await click(controller.screenRect(button)); await pause(1)
            check("Grouped button opens window chooser",controller.preview.panel?.isVisible == true)
            await screenshot("05-grouped")
            var previewContent = controller.preview.panel?.contentView
            if #available(macOS 26.0, *), let glass = previewContent as? NSGlassEffectView { previewContent = glass.contentView }
            let scroll = previewContent?.subviews.first as? NSScrollView
            let card = scroll?.documentView?.subviews.compactMap { $0 as? PreviewCard }.first { $0.label.stringValue == first.title }
            if let card { await click(controller.screenRect(card.close)); await pause() }
            else { check("Locate selected window close button in grouped preview",false) }
        }
        let removed = await wait(8) { !self.controller.windows.contains { $0.identity == first.identity } }
        check("Preview close button closes the external window and removes its taskbar item",removed && !fixtureWindows().contains { ($0["id"] as? NSNumber)?.uint32Value == first.identity.windowID })
        if CommandLine.arguments.contains("--prepare-recovery"), let window = controller.windows.first {
            await controller.park(window,anchor: controller.anchor(for: window))
            check("Fixture window parked for independent recovery test",controller.parked[window.identity] != nil,detail: controller.notice)
        }
        stage = checks.allSatisfy { $0["passed"] as? Bool == true } ? "passed" : "failed"
        report()
        controller.notice = "E2E \(stage). Results saved in \(folder.path)."
        controller.writeStatus()
    }

    func runMaterialProbe() async {
        stage = "probing_materials"; report()
        controller.settingsWindow?.window.orderOut(nil)
        command(["materialProbe":true]); await pause(1)
        controller.settings.theme = "white"
        for glass in [false,true] {
            if glass { if #available(macOS 26.0, *) {} else { continue } }
            controller.settings.liquidGlass = glass
            for opacity in (glass ? [0.85] : [0.85,1.0]) {
                controller.settings.backgroundOpacity = opacity
                await pause(1)
                await screenshot(glass ? "probe-glass-system" : "probe-blur-\(Int(opacity*100))")
            }
        }
        command(["materialProbe":false]); controller.settings.backgroundOpacity = 0
        stage = "probe_captured"; report()
    }
}
