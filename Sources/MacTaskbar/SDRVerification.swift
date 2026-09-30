import AppKit
import ScreenCaptureKit
import CoreImage
import ApplicationServices

// E2E-only calibrated luminance sampling. App previews continue capturing SDR.
@available(macOS 26.0, *) extension E2ERunner {
    func peakLuminance(_ rect: NSRect, capsule: Bool = false, expectedWindow: UInt32? = nil) async throws -> Double {
        let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly: true)
        let cgRect = NSRect(x: rect.minX,y: DisplayState.primaryHeight-rect.maxY,width: rect.width,height: rect.height)
        guard let display = content.displays.first(where: { $0.frame.contains(NSPoint(x: cgRect.midX,y: cgRect.midY)) }) else {
            throw NSError(domain: "SDR verification display unavailable",code: 1)
        }
        func verifyVisibility() throws {
            guard let expectedWindow else { return }
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
            guard let index = windows.firstIndex(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == expectedWindow }),
                  let raw = windows[index][kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw), bounds.contains(cgRect) else {
                throw NSError(domain: "SDR target is not onscreen",code: 4)
            }
            for window in windows.prefix(index) {
                // SCK showsCursor=false omits the hardware cursor from this
                // capture. Diagnostic/app-drawn cursors remain real occluders.
                if window[kCGWindowOwnerName as String] as? String == "Window Server",
                   window[kCGWindowName as String] as? String == "Cursor",
                   (window[kCGWindowLayer as String] as? NSNumber)?.int32Value == CGWindowLevelForKey(.cursorWindow) { continue }
                guard (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 0 > 0,
                      let raw = window[kCGWindowBounds as String] as? NSDictionary,
                      let bounds = CGRect(dictionaryRepresentation: raw) else { continue }
                if bounds.intersects(cgRect) {
                    // Dock and Notification Center can advertise transparent
                    // full-display windows even while their UI is closed.
                    // Only exempt it when native hit testing reaches our target
                    // through the overlapping region; do not ignore a visible Dock.
                    let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
                    if let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                       ["com.apple.dock","com.apple.notificationcenterui"].contains(bundle) {
                        let overlap = bounds.intersection(cgRect).insetBy(dx: 1,dy: 1)
                        let points = [CGPoint(x: overlap.minX,y: overlap.minY),CGPoint(x: overlap.maxX,y: overlap.minY),
                                      CGPoint(x: overlap.midX,y: overlap.midY),CGPoint(x: overlap.minX,y: overlap.maxY),CGPoint(x: overlap.maxX,y: overlap.maxY)]
                        let targetPID = (windows[index][kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
                        let passesThrough = !overlap.isEmpty && points.allSatisfy { point in
                            var hit: AXUIElement?; var owner: pid_t = 0
                            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success, let hit else { return false }
                            AXUIElementGetPid(hit,&owner)
                            return owner == targetPID
                        }
                        if passesThrough { continue }
                    }
                    throw NSError(domain: "SDR target is occluded by window \(window[kCGWindowNumber as String] ?? "unknown")",code: 5)
                }
            }
        }
        try verifyVisibility()
        let config = SCStreamConfiguration(preset: .captureHDRScreenshotLocalDisplay)
        // SCK quantizes crops to whole logical points. Half-point crops with
        // odd pixel widths resample even SDR edges into false HDR peaks.
        let scale = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.displayID }?.backingScaleFactor ?? 2
        let source = cgRect.offsetBy(dx: -display.frame.minX,dy: -display.frame.minY)
        config.sourceRect = source.integral
        config.width = max(1,Int(config.sourceRect.width*scale)); config.height = max(1,Int(config.sourceRect.height*scale)); config.showsCursor = false
        let offset = CGPoint(x:config.sourceRect.minX-source.minX,y:config.sourceRect.minY-source.minY)
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display,excludingWindows: []),configuration: config)
        try verifyVisibility()
        guard image.bitsPerComponent >= 16 else { throw NSError(domain: "HDR capture was not preserved",code: 2) }
        let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let context = CIContext(options: [.workingColorSpace:space,.outputColorSpace:space])
        var pixels = [Float](repeating: 0,count: image.width*image.height*4)
        pixels.withUnsafeMutableBytes { bytes in
            context.render(CIImage(cgImage: image),toBitmap: bytes.baseAddress!,rowBytes: image.width*16,
                           bounds: CGRect(x: 0,y: 0,width: image.width,height: image.height),format: .RGBAf,colorSpace: space)
        }
        var peak: Float = 0
        for i in stride(from: 0,to: pixels.count,by: 4) {
            let n = i/4, x = (CGFloat(n % image.width)+0.5)/scale+offset.x
            let y = (CGFloat(n/image.width)+0.5)/scale+offset.y
            guard x >= 0, y >= 0, x < rect.width, y < rect.height else { continue }
            if capsule {
                let r = rect.height/2
                let dx = max(r-x,0,x-(rect.width-r)), dy = abs(y-r)
                if dx*dx+dy*dy > (r-0.75)*(r-0.75) { continue }
            }
            peak = max(peak,0.2126*pixels[i]+0.7152*pixels[i+1]+0.0722*pixels[i+2])
        }
        return Double(peak)
    }
    func visiblePeak(_ view: NSView, capsule: Bool = false) async throws -> Double {
        guard let window = view.window, window.isVisible, !view.isHiddenOrHasHiddenAncestor,
              view.visibleRect.contains(view.bounds) else {
            throw NSError(domain: "SDR view is detached or clipped",code: 6)
        }
        return try await peakLuminance(controller.screenRect(view),capsule: capsule,expectedWindow: UInt32(window.windowNumber))
    }
    func verifySDROutput() async {
        let previousTheme = controller.settings.theme, previousLayout = controller.settings.floatingCapsules
        let previousOpacity = controller.settings.backgroundOpacity
        var measurements: [[String:Any]] = []
        func record(_ name: String, _ value: Double, reference: Bool = false) {
            measurements.append(["name":name,"peakRelativeToSDRWhite":value])
            check(name,reference ? value > 1.05 : value <= 1.005,detail: String(format: "Peak %.5f × SDR white",value))
        }
        do {
            controller.preview.hide(); controller.settingsWindow?.window.orderOut(nil)
            controller.settings.backgroundOpacity = 0
            command(["materialProbe":true,"hdr":true]); await pause(1)
            guard let panel = controller.panels[CGMainDisplayID()] else {
                throw NSError(domain: "Missing SDR fixture controls",code: 3)
            }
            let calibration = NSRect(x: panel.frame.minX+20,y: panel.frame.minY+90,width: 20,height: 20)
            await screenshot("sdr-calibration")
            let reference = try await peakLuminance(calibration)
            record("HDR fixture validates the production-bar measurement",reference,reference: true)
            guard reference > 1.05 else {
                throw NSError(domain: "HDR headroom calibration unavailable; app SDR samples are not valid",code: 8)
            }
            for dark in [false,true] {
                controller.settings.theme = dark ? "black" : "white"
                for floating in [false,true] {
                    controller.settings.floatingCapsules = floating; await pause(0.4)
                    guard let button = panel.buttons.first(where: { $0.accessibilityIdentifier().hasPrefix("window-") }), button.window === panel else {
                        throw NSError(domain: "Missing attached SDR control after style change",code: 7)
                    }
                    let name = "SDR \(dark ? "dark" : "light") \(floating ? "floating" : "continuous")"
                    record(name+" capsule over external HDR",try await visiblePeak(button,capsule: true))
                    record(name+" launcher over external HDR",try await visiblePeak(panel.shelfButton,capsule: true))
                    if !floating {
                        record(name+" backing strip over external HDR",try await peakLuminance(NSRect(x: panel.frame.midX,y: panel.frame.minY+2,width: 40,height: panel.frame.height-4),expectedWindow: UInt32(panel.windowNumber)))
                    }
                    await hover(controller.screenRect(button)); await pause(0.5)
                    record(name+" hovered capsule over external HDR",try await visiblePeak(button,capsule: true))
                    if let preview = controller.preview.panel, preview.isVisible {
                        record(name+" preview content",try await peakLuminance(preview.frame.insetBy(dx: 20,dy: 20),expectedWindow: UInt32(preview.windowNumber)))
                        if !floating, let actions = controller.preview.cards.first?.actions {
                            for (title,button) in [("Quit",actions.quit),("Close",actions.close),("Minimize",actions.minimize),("New Window",actions.newWindow)] {
                                await hover(controller.screenRect(button)); await pause(0.15)
                                record(name+" hovered preview "+title,try await visiblePeak(actions))
                            }
                        }
                    } else {
                        check(name+" preview is visible before sampling",false,detail: "No preview surface; SDR preview coverage is incomplete")
                    }
                    controller.preview.hide()
                }
            }
            controller.settings.backgroundOpacity = 0.6
            for dark in [false,true] {
                controller.settings.theme = dark ? "black" : "white"
                for floating in [false,true] {
                    controller.settings.floatingCapsules = floating; await pause(0.4)
                    guard let button = panel.buttons.first(where: { $0.accessibilityIdentifier().hasPrefix("window-") }), button.window === panel else {
                        throw NSError(domain: "Missing attached SDR control after style change",code: 7)
                    }
                    let name = "SDR Overlay \(dark ? "dark" : "light") \(floating ? "floating" : "continuous")"
                    record(name+" rounded control over external HDR",try await visiblePeak(button,capsule: true))
                    record(name+" launcher over external HDR",try await visiblePeak(panel.shelfButton,capsule: true))
                    if !floating {
                        record(name+" backing strip over external HDR",try await peakLuminance(NSRect(x: panel.frame.midX,y: panel.frame.minY+2,width: 40,height: panel.frame.height-4),expectedWindow: UInt32(panel.windowNumber)))
                    }
                }
            }
            command(["materialProbe":false]); await pause(0.4)
            controller.settings.floatingCapsules = false
            controller.showSettings(); await pause(0.4)
            if let settings = controller.settingsWindow {
                record("SDR settings content",try await peakLuminance(settings.window.frame.insetBy(dx: 16,dy: 32),expectedWindow: UInt32(settings.window.windowNumber)))
                settings.window.orderOut(nil)
            }
        } catch { check("Complete production SDR measurement",false,detail: error.localizedDescription) }
        command(["materialProbe":false]); controller.preview.hide()
        controller.settings.theme = previousTheme; controller.settings.floatingCapsules = previousLayout
        controller.settings.backgroundOpacity = previousOpacity
        if let data = try? JSONSerialization.data(withJSONObject: measurements,options: [.prettyPrinted,.sortedKeys]) {
            try? data.write(to: folder.appendingPathComponent("sdr-luminance.json"),options: .atomic)
        }
    }
}
