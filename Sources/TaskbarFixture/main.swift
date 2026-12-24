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
        "ProperTaskbar · native E2E fixture".draw(at: CGPoint(x: 48,y: 54),withAttributes: [.font:NSFont.systemFont(ofSize: 12),.foregroundColor:NSColor.lightGray])
    }
}

final class FixtureDelegate: NSObject, NSApplicationDelegate {
    var windows: [NSWindow] = []
    var next = 1
    var timer: Timer?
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
        window.title = "Taskbar Test Window \(i)"; window.isReleasedWhenClosed = false; window.tabbingMode = .disallowed
        let canvas = Canvas(index: i); window.contentView = canvas
        window.makeKeyAndOrderFront(nil); windows.append(window)
    }
    @objc func createFromMenu() { create(); tick() }
    func tick() {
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
