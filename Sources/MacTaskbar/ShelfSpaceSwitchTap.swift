import AppKit

/// WindowServer and NSWorkspace post Space notifications only after the slide
/// settles. The triggering symbolic hot key or committed horizontal Dock swipe
/// crosses the session tap before the slide, so the App Panel can close with it.
@MainActor final class ShelfSpaceSwitchTap {
    /// Move left/right a Space (79-82) and Switch to Desktop 1-16 (118-133).
    static let symbolicHotKeys: [UInt32] = Array(79...82)+Array(118...133)
    private static let modifierMask: UInt64 = CGEventFlags([.maskShift,.maskControl,.maskAlternate,.maskCommand]).rawValue
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let decoder = ShelfDockGestureDecoder()
    private var bindings: [ShelfSystemHotKeyState]?
    private var active = false
    private let onSwitch: () -> Void
    init(onSwitch: @escaping () -> Void) { self.onSwitch = onSwitch }

    static func matches(keyCode: Int64, flags: CGEventFlags, bindings: [ShelfSystemHotKeyState]) -> Bool {
        let modifiers = flags.rawValue & modifierMask
        return bindings.contains { $0.enabled && Int64($0.keyCode) == keyCode && $0.modifiers & modifierMask == modifiers }
    }
    /// Creating the first tap costs tens of milliseconds; keep that work off
    /// the opening path. The tap stays disabled until a visible session.
    func prepare() {
        guard tap == nil else { return }
        let mask: CGEventMask = (1<<CGEventType.keyDown.rawValue)|(1<<29)|(1<<30)
        // Accessibility authorizes this filtering tap; it never alters events.
        guard let tap = CGEvent.tapCreate(tap:.cgSessionEventTap,place:.tailAppendEventTap,options:.defaultTap,eventsOfInterest:mask,
                                          callback:shelfSpaceSwitchTapCallback,userInfo:Unmanaged.passUnretained(self).toOpaque()),
              let runLoopSource = CFMachPortCreateRunLoopSource(nil,tap,0) else { return }
        CGEvent.tapEnable(tap:tap,enable:false)
        self.tap = tap; self.runLoopSource = runLoopSource
        CFRunLoopAddSource(CFRunLoopGetMain(),runLoopSource,.commonModes)
    }
    func setActive(_ value: Bool) {
        if value { prepare() }
        active = value; bindings = nil
        if let tap { CGEvent.tapEnable(tap:tap,enable:value) }
    }
    fileprivate func receive(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if active, let tap { CGEvent.tapEnable(tap:tap,enable:true) }
            return
        }
        guard active else { return }
        if type == .keyDown {
            // Read live bindings once per session, on its first key.
            let bindings = bindings ?? Self.symbolicHotKeys.compactMap { ShelfSystemHotKey.shared.binding($0) }
            self.bindings = bindings
            if Self.matches(keyCode:event.getIntegerValueField(.keyboardEventKeycode),flags:event.flags,bindings:bindings) { onSwitch() }
        } else if let gesture = decoder.decode(event), gesture.motion == .horizontal, gesture.phase & 4 != 0 {
            // Phase 4 commits the swipe; a cancelled swipe (8) keeps this Space.
            onSwitch()
        }
    }
    deinit {
        if let tap { CGEvent.tapEnable(tap:tap,enable:false); CFMachPortInvalidate(tap) }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(),runLoopSource,.commonModes) }
    }
}

private let shelfSpaceSwitchTapCallback: CGEventTapCallBack = { _,type,event,context in
    guard let context else { return Unmanaged.passUnretained(event) }
    MainActor.assumeIsolated {
        Unmanaged<ShelfSpaceSwitchTap>.fromOpaque(context).takeUnretainedValue().receive(type:type,event:event)
    }
    return Unmanaged.passUnretained(event)
}
