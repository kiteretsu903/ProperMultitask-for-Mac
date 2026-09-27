import AppKit
import ScreenCaptureKit

extension E2ERunner {
    func verifyAppIconRendering() async {
        let icon = NSImage(size: NSSize(width: 16,height: 16),flipped: false) { _ in
            for (rect,color) in [(NSRect(x: 0,y: 8,width: 8,height: 8),NSColor.red),
                                 (NSRect(x: 8,y: 8,width: 8,height: 8),NSColor.green),
                                 (NSRect(x: 0,y: 0,width: 8,height: 8),NSColor.blue),
                                 (NSRect(x: 8,y: 0,width: 8,height: 8),NSColor.yellow)] {
                color.setFill(); rect.fill()
            }
            return true
        }
        icon.isTemplate = false
        let p = NSPanel(contentRect: NSRect(x: 120,y: 180,width: 260,height: 48),styleMask: [.borderless,.nonactivatingPanel],backing: .buffered,defer: false)
        p.level = .statusBar; p.backgroundColor = .white; p.isOpaque = true; p.hasShadow = false
        let root = NSView(frame: NSRect(x: 0,y: 0,width: 260,height: 48)); p.contentView = root
        let button = TaskButton(); button.frame = NSRect(x: 12,y: 11,width: 176,height: 26)
        button.icon = icon; button.text = "Icon color check"; root.addSubview(button)
        let reference = NSImageView(frame: NSRect(x: 226,y: 16,width: 16,height: 16))
        reference.image = icon; reference.imageScaling = .scaleProportionallyUpOrDown; root.addSubview(reference)
        defer { p.orderOut(nil) }
        do {
            for floating in [false,true] {
                for dark in [false,true] {
                    button.selected = true
                    button.applyStyle(TaskbarStyle(layout: floating ? .floating : .continuous,dark: dark)); p.orderFrontRegardless(); await pause(0.2)
                    guard let rect = button.iconRect else { throw NSError(domain: "Missing icon rectangle",code: 1) }
                    let cg = NSRect(x: rect.minX,y: DisplayState.primaryHeight-rect.maxY,width: rect.width,height: rect.height)
                    let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly: true)
                    guard let display = content.displays.first(where: { $0.frame.contains(NSPoint(x: cg.midX,y: cg.midY)) }) else { throw NSError(domain: "Missing icon display",code: 2) }
                    let config = SCStreamConfiguration(); config.width = 32; config.height = 32
                    if #available(macOS 15.0, *) { config.captureDynamicRange = .SDR }
                    config.showsCursor = false; config.sourceRect = cg.offsetBy(dx: -display.frame.minX,dy: -display.frame.minY)
                    let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display,excludingWindows: []),configuration: config)
                    let bitmap = NSBitmapImageRep(cgImage: image)
                    let points = [(8,8),(24,8),(8,24),(24,24)]
                    let actual = points.compactMap { bitmap.colorAt(x: $0.0,y: $0.1)?.usingColorSpace(.sRGB) }
                    let referenceRect = p.convertToScreen(reference.convert(reference.bounds,to: nil))
                    let referenceCG = NSRect(x: referenceRect.minX,y: DisplayState.primaryHeight-referenceRect.maxY,width: 16,height: 16)
                    config.sourceRect = referenceCG.offsetBy(dx: -display.frame.minX,dy: -display.frame.minY)
                    let referenceImage = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display,excludingWindows: []),configuration: config)
                    let referenceBitmap = NSBitmapImageRep(cgImage: referenceImage)
                    let expected = points.compactMap { referenceBitmap.colorAt(x: $0.0,y: $0.1)?.usingColorSpace(.sRGB) }
                    // Compare against the same image outside any effect to accommodate
                    // the display profile, while checking the reference's orientation.
                    let upright = expected.count == 4 && expected[0].redComponent > expected[0].blueComponent+0.3 &&
                        expected[1].greenComponent > expected[1].blueComponent+0.3 &&
                        expected[2].blueComponent > expected[2].redComponent+0.3 && expected[3].redComponent > expected[3].blueComponent+0.3
                    let correct = upright && actual.count == 4 && zip(actual,expected).allSatisfy { c,e in
                        abs(c.redComponent-e.redComponent) < 0.04 && abs(c.greenComponent-e.greenComponent) < 0.04 && abs(c.blueComponent-e.blueComponent) < 0.04
                    }
                    let name = "\(floating ? "Floating" : "Continuous") \(dark ? "dark" : "light") app icons retain color and upright orientation"
                    check(name,correct,detail: actual.map { String(format: "%.2f,%.2f,%.2f",$0.redComponent,$0.greenComponent,$0.blueComponent) }.joined(separator: "; "))
                    try bitmap.representation(using: .png,properties: [:])?.write(to: folder.appendingPathComponent("icon-\(floating)-\(dark).png"))
                }
            }
        } catch { check("Complete native icon color/orientation verification",false,detail: error.localizedDescription) }
    }
}
