import AppKit
import ScreenCaptureKit
import CoreImage

// E2E-only calibrated luminance sampling. App previews continue capturing SDR.
@available(macOS 26.0, *) extension E2ERunner {
    func peakLuminance(_ rect: NSRect, capsule: Bool = false) async throws -> Double {
        let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly: true)
        let cgRect = NSRect(x: rect.minX,y: DisplayState.primaryHeight-rect.maxY,width: rect.width,height: rect.height)
        guard let display = content.displays.first(where: { $0.frame.contains(NSPoint(x: cgRect.midX,y: cgRect.midY)) }) else {
            throw NSError(domain: "SDR verification display unavailable",code: 1)
        }
        let config = SCStreamConfiguration(preset: .captureHDRScreenshotLocalDisplay)
        config.sourceRect = cgRect.offsetBy(dx: -display.frame.minX,dy: -display.frame.minY)
        config.width = max(1,Int(rect.width*2)); config.height = max(1,Int(rect.height*2)); config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display,excludingWindows: []),configuration: config)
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
            if capsule {
                let n = i/4, x = (CGFloat(n % image.width)+0.5)*rect.width/CGFloat(image.width)
                let y = (CGFloat(n/image.width)+0.5)*rect.height/CGFloat(image.height), r = rect.height/2
                let dx = max(r-x,0,x-(rect.width-r)), dy = abs(y-r)
                if dx*dx+dy*dy > (r-0.75)*(r-0.75) { continue }
            }
            peak = max(peak,0.2126*pixels[i]+0.7152*pixels[i+1]+0.0722*pixels[i+2])
        }
        return Double(peak)
    }
    func verifySDROutput() async {
        let previousTheme = controller.settings.theme, previousLayout = controller.settings.floatingCapsules
        let previousFrosted = controller.settings.frosted
        let previousOpacity = controller.settings.backgroundOpacity
        var measurements: [[String:Any]] = []
        func record(_ name: String, _ value: Double, reference: Bool = false) {
            measurements.append(["name":name,"peakRelativeToSDRWhite":value])
            check(name,reference ? value > 1.05 : value <= 1.005,detail: String(format: "Peak %.5f × SDR white",value))
        }
        do {
            controller.preview.hide(); controller.settingsWindow?.window.orderOut(nil)
            controller.settings.frosted = true
            command(["materialProbe":true,"hdr":true]); await pause(1)
            guard let panel = controller.panels[CGMainDisplayID()],
                  let button = panel.buttons.first(where: { $0.accessibilityIdentifier().hasPrefix("window-") }) else {
                throw NSError(domain: "Missing SDR fixture controls",code: 3)
            }
            let calibration = NSRect(x: panel.frame.minX+20,y: panel.frame.minY+90,width: 20,height: 20)
            record("HDR fixture validates the production-bar measurement",try await peakLuminance(calibration),reference: true)
            for dark in [false,true] {
                controller.settings.theme = dark ? "black" : "white"
                for floating in [false,true] {
                    controller.settings.floatingCapsules = floating; await pause(0.4)
                    let name = "SDR \(dark ? "dark" : "light") \(floating ? "floating" : "continuous")"
                    record(name+" capsule over external HDR",try await peakLuminance(controller.screenRect(button),capsule: true))
                    record(name+" launcher over external HDR",try await peakLuminance(controller.screenRect(panel.shelfButton),capsule: true))
                    if !floating {
                        record(name+" backing strip over external HDR",try await peakLuminance(NSRect(x: panel.frame.midX,y: panel.frame.minY+2,width: 40,height: panel.frame.height-4)))
                    }
                    await hover(controller.screenRect(button)); await pause(0.5)
                    record(name+" hovered capsule over external HDR",try await peakLuminance(controller.screenRect(button),capsule: true))
                    if let preview = controller.preview.panel, preview.isVisible {
                        record(name+" preview content",try await peakLuminance(preview.frame.insetBy(dx: 20,dy: 20)))
                        if !floating, let actions = controller.preview.cards.first?.actions {
                            for (title,button) in [("Quit",actions.quit),("Close",actions.close),("Minimize",actions.minimize),("New Window",actions.newWindow)] {
                                await hover(controller.screenRect(button)); await pause(0.15)
                                record(name+" hovered preview "+title,try await peakLuminance(controller.screenRect(actions)))
                            }
                        }
                    }
                    controller.preview.hide()
                }
            }
            controller.settings.frosted = false
            controller.settings.backgroundOpacity = 0
            for dark in [false,true] {
                controller.settings.theme = dark ? "black" : "white"
                for floating in [false,true] {
                    controller.settings.floatingCapsules = floating; await pause(0.4)
                    let name = "SDR Standard \(dark ? "dark" : "light") \(floating ? "floating" : "continuous")"
                    record(name+" rounded control over external HDR",try await peakLuminance(controller.screenRect(button),capsule: true))
                    record(name+" launcher over external HDR",try await peakLuminance(controller.screenRect(panel.shelfButton),capsule: true))
                    if !floating {
                        record(name+" backing strip over external HDR",try await peakLuminance(NSRect(x: panel.frame.midX,y: panel.frame.minY+2,width: 40,height: panel.frame.height-4)))
                    }
                }
            }
            command(["materialProbe":false]); await pause(0.4)
            controller.settings.floatingCapsules = false
            controller.showSettings(); await pause(0.4)
            if let settings = controller.settingsWindow {
                record("SDR settings content",try await peakLuminance(settings.window.frame.insetBy(dx: 16,dy: 32)))
                settings.window.orderOut(nil)
            }
        } catch { check("Complete production SDR measurement",false,detail: error.localizedDescription) }
        command(["materialProbe":false]); controller.preview.hide()
        controller.settings.theme = previousTheme; controller.settings.floatingCapsules = previousLayout
        controller.settings.frosted = previousFrosted
        controller.settings.backgroundOpacity = previousOpacity
        if let data = try? JSONSerialization.data(withJSONObject: measurements,options: [.prettyPrinted,.sortedKeys]) {
            try? data.write(to: folder.appendingPathComponent("sdr-luminance.json"),options: .atomic)
        }
    }
}
