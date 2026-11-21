import AppKit

let args = CommandLine.arguments
let stateURL: URL = {
    if let i = args.firstIndex(of: "--state-dir"),i+1 < args.count { return URL(fileURLWithPath: args[i+1]) }
    return URL(fileURLWithPath: "/tmp/taskbar-fixture")
}()
try FileManager.default.createDirectory(at: stateURL,withIntermediateDirectories: true)

final class Canvas: NSView {
    let index: Int
    init(index: Int) { self.index = index; super.init(frame: .zero); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedRed: 0.08,green: 0.10,blue: 0.15,alpha: 1).setFill(); bounds.fill()
        let colors = [NSColor.systemTeal,.systemOrange,.systemPurple]
        let color = colors[(index-1)%3]
        color.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: NSRect(x: 24,y: 24,width: max(10,bounds.width-48),height: max(10,bounds.height-48)),xRadius: 16,yRadius: 16).fill()
        "WINDOW \(index)".draw(at: CGPoint(x: 48,y: bounds.height-72),withAttributes: [.font:NSFont.monospacedSystemFont(ofSize: 12,weight: .medium),.foregroundColor:color])
        "One window,\none place.".draw(in: NSRect(x: 48,y: bounds.height-210,width: max(10,bounds.width-96),height: 122),withAttributes: [.font:NSFont.systemFont(ofSize: 38,weight: .semibold),.foregroundColor:NSColor.white])
        "Mac Taskbar · native E2E fixture".draw(at: CGPoint(x: 48,y: 54),withAttributes: [.font:NSFont.systemFont(ofSize: 12),.foregroundColor:NSColor.lightGray])
    }
}

final class MaterialPattern: NSView {
    var solidWhite = false
    var solidBlack = false
    var clicks = 0
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        clicks += 1
        try? String(clicks).write(to: stateURL.appendingPathComponent("material-probe-clicks.txt"),atomically: true,encoding: .utf8)
    }
    override func draw(_ dirtyRect: NSRect) {
        if solidWhite { NSColor.white.setFill(); bounds.fill(); return }
        if solidBlack { NSColor.black.setFill(); bounds.fill(); return }
        for x in stride(from: 0, to: Int(bounds.width), by: 4) {
            let period = x < 900 ? 8 : 64
            (x % period < period/2 ? NSColor.black : .white).setFill()
            NSRect(x: CGFloat(x),y: 0,width: 4,height: bounds.height).fill()
        }
    }
}

final class FixtureDelegate: NSObject, NSApplicationDelegate {
    var windows: [NSWindow] = []
    var next = 1
    var timer: Timer?
    var materialProbe: NSWindow?
    func applicationDidFinishLaunching(_ n: Notification) {
        let menu = NSMenu(); let appItem = NSMenuItem(); let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Taskbar Fixture",action: #selector(NSApplication.terminate(_:)),keyEquivalent: "q")
        appItem.submenu = appMenu; menu.addItem(appItem)
        let fileItem = NSMenuItem(); let fileMenu = NSMenu(title: "File")
        let newWindow = NSMenuItem(title: "New Window",action: #selector(createFromMenu),keyEquivalent: "n")
        newWindow.target = self; fileMenu.addItem(newWindow); fileItem.submenu = fileMenu; menu.addItem(fileItem)
        NSApp.mainMenu = menu
        for _ in 0..<3 { create() }
        NSApp.activate(ignoringOtherApps: true)
        timer = Timer.scheduledTimer(withTimeInterval: 0.2,repeats: true) { [weak self] _ in self?.tick() }
        tick()
    }
    func create() {
        let i = next; next += 1
        let screen = NSScreen.screens.first?.visibleFrame ?? NSRect(x: 0,y: 0,width: 1200,height: 800)
        let window = NSWindow(contentRect: NSRect(x: screen.minX+70+CGFloat((i-1)%5)*80,y: screen.minY+100+CGFloat((i-1)%3)*45,width: 480,height: 350),
                              styleMask: [.titled,.closable,.miniaturizable,.resizable],backing: .buffered,defer: false)
        window.title = "Taskbar Test — Window \(i)"; window.isReleasedWhenClosed = false; window.tabbingMode = .disallowed
        let canvas = Canvas(index: i); window.contentView = canvas
        window.makeKeyAndOrderFront(nil); windows.append(window)
    }
    @objc func createFromMenu() { create(); tick() }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        try? "normal quit".write(to: stateURL.appendingPathComponent("quit-observed.txt"),atomically: true,encoding: .utf8)
        return .terminateNow
    }
    func tick() {
        let command = stateURL.appendingPathComponent("fixture-command.json")
        if let data = try? Data(contentsOf: command), let json = try? JSONSerialization.jsonObject(with: data) as? [String:Any] {
            try? FileManager.default.removeItem(at: command)
            if let count = json["add"] as? Int { for _ in 0..<min(40,count) { create() } }
            if let id = json["close"] as? Int { windows.first { $0.windowNumber == id }?.close() }
            if let id = json["fullscreen"] as? Int { windows.first { $0.windowNumber == id }?.toggleFullScreen(nil) }
            if let id = json["move"] as? Int, let origin = json["origin"] as? [Double], origin.count == 2,
               let window = windows.first(where: { $0.windowNumber == id }) {
                let height = CGDisplayBounds(CGMainDisplayID()).height
                window.setFrameOrigin(NSPoint(x:origin[0],y:height-origin[1]-window.frame.height))
            }
            if let enabled = json["materialProbe"] as? Bool {
                materialProbe?.close(); materialProbe = nil
                if enabled, let screen = NSScreen.screens.first {
                    let w = NSWindow(contentRect: NSRect(x: screen.frame.minX,y: screen.frame.minY,width: screen.frame.width,height: 160),styleMask: .borderless,backing: .buffered,defer: false)
                    w.isReleasedWhenClosed = false; w.title = "Taskbar Material Probe"
                    let pattern = MaterialPattern(); pattern.solidWhite = json["solidWhite"] as? Bool == true
                    pattern.solidBlack = json["solidBlack"] as? Bool == true
                    try? "0".write(to: stateURL.appendingPathComponent("material-probe-clicks.txt"),atomically: true,encoding: .utf8)
                    // Keep the backdrop below floating taskbar panels, including after
                    // the probe receives a click. A covering HDR fixture invalidates SDR samples.
                    w.contentView = pattern; w.level = .normal
                    if #available(macOS 26.0, *), json["hdr"] as? Bool == true {
                        pattern.wantsLayer = true
                        pattern.layer?.preferredDynamicRange = .high
                        pattern.layer?.contentsFormat = .RGBA16Float
                        let hdr = CALayer(); hdr.frame = NSRect(x: 0,y: 0,width: screen.frame.width,height: 160)
                        hdr.preferredDynamicRange = .high; hdr.contentsHeadroom = 2
                        hdr.backgroundColor = NSColor(red: 1,green: 1,blue: 1,alpha: 1,linearExposure: 2).cgColor
                        pattern.layer?.addSublayer(hdr)
                    }
                    w.orderFrontRegardless(); materialProbe = w
                }
            }
            if json["hide"] as? Bool == true { NSApp.hide(nil) }
            if json["quit"] as? Bool == true { NSApp.terminate(nil) }
        }
        let height = CGDisplayBounds(CGMainDisplayID()).height
        let rows: [[String:Any]] = windows.filter { $0.isVisible || $0.isMiniaturized }.map { w in
            ["id":w.windowNumber,"title":w.title,"visible":w.isVisible,"minimized":w.isMiniaturized,"key":w.isKeyWindow,
             "frame":[w.frame.minX,height-w.frame.maxY,w.frame.width,w.frame.height]]
        }
        let json: [String:Any] = ["pid":getpid(),"windows":rows]
        if let data = try? JSONSerialization.data(withJSONObject: json,options: [.prettyPrinted,.sortedKeys]) {
            try? data.write(to: stateURL.appendingPathComponent("fixture.json"),options: .atomic)
        }
    }
}
let app = NSApplication.shared; app.setActivationPolicy(.regular)
let delegate = FixtureDelegate(); app.delegate = delegate; app.run()
