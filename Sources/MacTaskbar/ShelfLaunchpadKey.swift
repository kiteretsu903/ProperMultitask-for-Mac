import AppKit
import ApplicationServices

/// Apple vendor keyboard Launchpad (FF01/04), or the unambiguous modern
/// Consumer Show All Applications (0C/02A2). HID usage definitions follow
/// Apple's tables and pqrs/cpp-hid. Spotlight, Dashboard, Fn-F4 and the
/// ambiguous legacy Consumer 02A0 are deliberately not classified as Launchpad.
final class ShelfLaunchpadKeyDecoder {
    private typealias Copy = @convention(c) (CGEvent) -> Unmanaged<CFTypeRef>?
    private typealias GetType = @convention(c) (CFTypeRef) -> UInt32
    private typealias Integer = @convention(c) (CFTypeRef,UInt32) -> Int64
    private typealias Children = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private let handles: [UnsafeMutableRawPointer]
    private let copy: Copy?
    private let type: GetType?
    private let integer: Integer?
    private let children: Children?
    init() {
        let paths: [String] = ["/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight","/System/Library/Frameworks/IOKit.framework/IOKit"]
        let handles = paths.compactMap { dlopen($0,RTLD_LAZY|RTLD_LOCAL) }
        self.handles = handles
        func symbol<T>(_ name: String, _ value: T.Type) -> T? {
            handles.lazy.compactMap { dlsym($0,name) }.first.map { unsafeBitCast($0,to:value) }
        }
        copy = symbol("CGEventCopyIOHIDEvent",Copy.self); type = symbol("IOHIDEventGetType",GetType.self)
        integer = symbol("IOHIDEventGetIntegerValue",Integer.self); children = symbol("IOHIDEventGetChildren",Children.self)
    }
    var available: Bool { copy != nil && type != nil && integer != nil && children != nil }
    func decode(_ event: CGEvent) -> Bool? {
        guard [10,11,14].contains(event.type.rawValue),
              let copy, let payload = copy(event)?.takeRetainedValue() else { return nil }
        return decodePayload(payload)
    }
    func decodePayload(_ payload: CFTypeRef) -> Bool? {
        guard let type, let integer, let children else { return nil }
        var remaining = 32
        func visit(_ value: CFTypeRef, depth: Int) -> Bool? {
            guard depth <= 4, remaining > 0 else { return nil }; remaining -= 1
            if type(value) == 3 {
                let page = integer(value,3<<16), usage = integer(value,(3<<16)+1)
                if (page == 0xff01 && usage == 4) || (page == 0x0c && usage == 0x2a2) {
                    let down = integer(value,(3<<16)+2)
                    return down == 0 ? false : down == 1 ? true : nil
                }
                // Keyboard children can be pre-remapping history. The root
                // keyboard usage is the effective action, so it is terminal.
                return nil
            }
            if let items = children(value)?.takeUnretainedValue() {
                for index in 0..<min(32,CFArrayGetCount(items)) {
                    guard let pointer = CFArrayGetValueAtIndex(items,index) else { continue }
                    let item = Unmanaged<CFTypeRef>.fromOpaque(pointer).takeUnretainedValue()
                    if let result = visit(item,depth:depth+1) { return result }
                }
            }
            return nil
        }
        return visit(payload,depth:0)
    }
    deinit { for handle in handles { dlclose(handle) } }
}

private let shelfLaunchpadKeyCallback: CGEventTapCallBack = { _,type,event,context in
    guard let context else { return Unmanaged.passUnretained(event) }
    return MainActor.assumeIsolated {
        Unmanaged<ShelfLaunchpadKeyCapture>.fromOpaque(context).takeUnretainedValue().receive(type:type,event:event)
    }
}

@MainActor final class ShelfLaunchpadKeyCapture {
    private let decoder = ShelfLaunchpadKeyDecoder()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var enabled = false
    private var pressed = false
    private var passedPress = false
    private var drainDeadline: DispatchWorkItem?
    var trigger: (() -> Void)?
    var failed: (() -> Void)?
    var active: Bool { enabled && tap.map { CGEvent.tapIsEnabled(tap:$0) } == true }
    func start() -> Bool {
        guard AXIsProcessTrusted(), decoder.available else { return false }
        drainDeadline?.cancel(); drainDeadline = nil
        if let tap { enabled = CGEvent.tapIsEnabled(tap:tap); return enabled }
        let mask: CGEventMask = (1<<10)|(1<<11)|(1<<14)
        guard let port = CGEvent.tapCreate(tap:.cghidEventTap,place:.headInsertEventTap,options:.defaultTap,eventsOfInterest:mask,callback:shelfLaunchpadKeyCallback,userInfo:Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil,port,0) else { return false }
        tap = port; self.source = source; enabled = true
        CFRunLoopAddSource(CFRunLoopGetMain(),source,.commonModes); CGEvent.tapEnable(tap:port,enable:true)
        return active
    }
    func receive(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { tearDown(); failed?(); return Unmanaged.passUnretained(event) }
        guard let down = decoder.decode(event) else { return Unmanaged.passUnretained(event) }
        return receiveKey(down:down,modifiers:event.flags.rawValue) ? nil : Unmanaged.passUnretained(event)
    }
    /// Latch repetition and finish an owned release even if Settings disables
    /// capture while the physical key is still held.
    func receiveKey(down: Bool, modifiers: UInt64 = 0) -> Bool {
        guard enabled || pressed || passedPress else { return false }
        if passedPress {
            if !down { passedPress = false; if !enabled { tearDown() } }
            return false
        }
        if down, !pressed, modifiers & UInt64(ShelfShortcut.modifierMask) != 0 {
            passedPress = true; return false
        }
        if down {
            if !pressed { pressed = true; if enabled { trigger?() } }
        } else {
            guard pressed else { return false }
            pressed = false; if !enabled { tearDown() }
        }
        return true
    }
    func stop() {
        enabled = false
        if !pressed && !passedPress { tearDown(); return }
        let work = DispatchWorkItem { [weak self] in self?.tearDown() }
        drainDeadline?.cancel(); drainDeadline = work
        DispatchQueue.main.asyncAfter(deadline:.now()+2,execute:work)
    }
    private func tearDown() {
        drainDeadline?.cancel(); drainDeadline = nil; enabled = false; pressed = false; passedPress = false
        if let tap { CGEvent.tapEnable(tap:tap,enable:false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(),source,.commonModes) }
        source = nil; tap = nil
    }
    deinit {
        drainDeadline?.cancel()
        if let tap { CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(),source,.commonModes) }
    }
}
