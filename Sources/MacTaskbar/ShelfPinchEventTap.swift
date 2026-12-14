import AppKit

struct ShelfDockPinch {
    let phase: Int
    let progress: Double
}

/// macOS 27 stores Dock gestures in an IOHIDEvent payload. Older versions
/// expose DockSwipe subtype=23, Scale motion=3 and phase in CGEvent fields.
final class ShelfDockPinchDecoder {
    private typealias CopyHID = @convention(c) (CGEvent) -> Unmanaged<CFTypeRef>?
    private typealias GetType = @convention(c) (CFTypeRef) -> UInt32
    private typealias GetFlags = @convention(c) (CFTypeRef) -> UInt32
    private typealias GetInteger = @convention(c) (CFTypeRef,UInt32) -> Int64
    private typealias GetFloat = @convention(c) (CFTypeRef,UInt32) -> Double
    private var copy: CopyHID?
    private var type: GetType?
    private var flags: GetFlags?
    private var integer: GetInteger?
    private var float: GetFloat?
    private var handles: [UnsafeMutableRawPointer] = []
    init() {
        for path in ["/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight","/System/Library/Frameworks/IOKit.framework/IOKit"] {
            if let handle = dlopen(path,RTLD_LAZY|RTLD_LOCAL) { handles.append(handle) }
        }
        func symbol<T>(_ name: String, _ type: T.Type) -> T? {
            for handle in handles { if let value = dlsym(handle,name) { return unsafeBitCast(value,to:type) } }
            return nil
        }
        copy = symbol("CGEventCopyIOHIDEvent",CopyHID.self)
        type = symbol("IOHIDEventGetType",GetType.self); flags = symbol("IOHIDEventGetEventFlags",GetFlags.self)
        integer = symbol("IOHIDEventGetIntegerValue",GetInteger.self); float = symbol("IOHIDEventGetFloatValue",GetFloat.self)
    }
    var available: Bool {
        if #available(macOS 27, *) { return copy != nil && type != nil && flags != nil && integer != nil && float != nil }
        return true
    }
    func decode(_ event: CGEvent) -> ShelfDockPinch? {
        guard [29,30].contains(event.type.rawValue) else { return nil }
        if let copy, let type, let flags, let integer, let float, let payload = copy(event)?.takeRetainedValue() {
            guard type(payload) == 23, integer(payload,(23<<16)+1) == 3 else { return nil }
            let value = float(payload,(23<<16)+2)
            guard value.isFinite else { return nil }
            return .init(phase:Int((flags(payload)>>24)&0xff),progress:value)
        }
        if #available(macOS 27, *) { return nil }
        guard event.getIntegerValueField(CGEventField(rawValue:110)!) == 23,
              event.getIntegerValueField(CGEventField(rawValue:123)!) == 3 else { return nil }
        let progress = event.getDoubleValueField(CGEventField(rawValue:124)!)
        guard progress.isFinite else { return nil }
        return .init(phase:Int(event.getIntegerValueField(CGEventField(rawValue:132)!)),progress:progress)
    }
    deinit { for handle in handles { dlclose(handle) } }
}

/// Hold the real pinch prefix until raw contacts establish its direction. A
/// passthrough replays that prefix downstream in order using the tap's proxy.
/// Never buffer ordinary zoom, scroll, or horizontal/vertical Dock swipes.
struct ShelfPinchCapture {
    enum Decision { case pending, own, pass }
    private(set) var decision: Decision = .pass
    private(set) var active = false
    private var began = 0.0
    mutating func receive(phase: Int, snapshot: ShelfPinchSnapshot, time: Double) -> Decision {
        if phase & 1 != 0 || !active { active = true; began = time; decision = .pending }
        if decision == .pending {
            if snapshot.direction != nil { decision = snapshot.ownsGesture ? .own : .pass }
            else if time-began >= 0.18 || phase & (4|8) != 0 { decision = .pass }
        }
        let result = decision
        if phase & (4|8) != 0 { active = false }
        return result
    }
    mutating func abandon() { decision = .pass; active = false }
}

private let shelfPinchTapCallback: CGEventTapCallBack = { proxy,type,event,context in
    guard let context else { return Unmanaged.passUnretained(event) }
    return MainActor.assumeIsolated {
        Unmanaged<ShelfPinchEventTap>.fromOpaque(context).takeUnretainedValue().receive(proxy:proxy,type:type,event:event)
    }
}

@MainActor protocol ShelfGestureCapture: AnyObject {
    var failed: (() -> Void)? { get set }
    var active: Bool { get }
    var decisionChanged: ((ShelfPinchCapture.Decision,UInt) -> Void)? { get set }
    func owns(_ token: UInt) -> Bool
    func allowsRawFallback(_ direction: ShelfPinchDirection) -> Bool
    func start() -> Bool
    func recover() -> Bool
    func stop()
    func invalidateSession()
}
@MainActor final class ShelfPinchEventTap: ShelfGestureCapture {
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var decoder: ShelfDockPinchDecoder?
    private var capture = ShelfPinchCapture()
    private var prefix: [CGEvent] = []
    private var captureToken: UInt?
    private var ownedToken: UInt?
    private var fallbackSettings: (token:UInt,value:ShelfGestureSystemSettings)?
    func allowsRawFallback(_ direction: ShelfPinchDirection) -> Bool {
        guard active, !capture.active else { return false }
        let token=source.snapshot().token
        if fallbackSettings?.token != token { fallbackSettings=(token,ShelfGestureSystemSettings.read()) }
        return fallbackSettings?.value.allowsRawFallback(direction) == true
    }
    var decisionChanged: ((ShelfPinchCapture.Decision,UInt) -> Void)?
    func owns(_ token: UInt) -> Bool { ownedToken == token }
    private let source: any ShelfTrackpadInputProviding
    var failed: (() -> Void)?
    var active: Bool { tap.map { CGEvent.tapIsEnabled(tap:$0) } ?? false }
    init(source: any ShelfTrackpadInputProviding) { self.source = source }
    func start() -> Bool {
        guard tap == nil else { return active }
        let decoder = ShelfDockPinchDecoder()
        guard decoder.available else { return false }
        let mask: CGEventMask = (1<<29)|(1<<30)
        guard let tap = CGEvent.tapCreate(tap:.cgSessionEventTap,place:.headInsertEventTap,options:.defaultTap,eventsOfInterest:mask,
                                         callback:shelfPinchTapCallback,userInfo:Unmanaged.passUnretained(self).toOpaque()),
              let runLoopSource = CFMachPortCreateRunLoopSource(nil,tap,0) else { return false }
        self.decoder = decoder; self.tap = tap; self.runLoopSource = runLoopSource
        CFRunLoopAddSource(CFRunLoopGetMain(),runLoopSource,.commonModes)
        CGEvent.tapEnable(tap:tap,enable:true)
        return active
    }
    private func teardownTap() {
        if let tap { CGEvent.tapEnable(tap:tap,enable:false); CFMachPortInvalidate(tap) }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(),runLoopSource,.commonModes) }
        tap = nil; runLoopSource = nil; decoder = nil
    }
    private func resetInterruptedSession() {
        let snap = source.snapshot()
        let activeCaptureToken = capture.active ? (ownedToken ?? captureToken) : nil
        let rawToken = snap.direction != nil ? snap.token : nil
        capture.abandon(); prefix = []; captureToken = nil; ownedToken = nil; fallbackSettings = nil
        source.invalidateSession()
        if let activeCaptureToken { decisionChanged?(.pass,activeCaptureToken) }
        if let rawToken, rawToken != activeCaptureToken { decisionChanged?(.pass,rawToken) }
    }
    @discardableResult private func reenableOrRecreateTap() -> Bool {
        if let tap {
            if !active { CGEvent.tapEnable(tap:tap,enable:true) }
            if active { return true }
        }
        teardownTap()
        return start()
    }
    func recover() -> Bool {
        if active { return true }
        resetInterruptedSession()
        return reenableOrRecreateTap()
    }
    func stop() {
        teardownTap()
        capture.abandon(); prefix = []; captureToken = nil; ownedToken = nil; fallbackSettings = nil
    }
    func invalidateSession() { source.invalidateSession() }
    func receive(proxy: CGEventTapProxy,type: CGEventType,event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout {
            if capture.decision == .pending { replay(proxy) }
            resetInterruptedSession()
            if !reenableOrRecreateTap() { stop(); failed?() }
            return Unmanaged.passUnretained(event)
        }
        if type == .tapDisabledByUserInput {
            if capture.decision == .pending { replay(proxy) }
            resetInterruptedSession(); stop(); failed?()
            return Unmanaged.passUnretained(event)
        }
        guard let pinch = decoder?.decode(event) else { return Unmanaged.passUnretained(event) }
        // Ignore an orphan terminal packet: it must not cancel a later raw session.
        if pinch.phase & (4|8) != 0, !capture.active { return Unmanaged.passUnretained(event) }
        let snapshot = source.snapshot()
        let newSession = pinch.phase & 1 != 0 || !capture.active
        let wasPending = capture.decision == .pending
        if newSession { captureToken = snapshot.token; ownedToken = nil }
        let decision = capture.receive(phase:pinch.phase,snapshot:snapshot,time:ProcessInfo.processInfo.systemUptime)
        let ended = pinch.phase & (4|8) != 0
        switch decision {
        case .pending:
            if prefix.count < 64, let copy = event.copy() { prefix.append(copy); return nil }
            let token = captureToken ?? snapshot.token
            capture.abandon(); replay(proxy); source.cancelSession(token)
            decisionChanged?(.pass,token); return Unmanaged.passUnretained(event)
        case .own:
            if ownedToken == nil { ownedToken = snapshot.token; captureToken = snapshot.token }
            prefix = []
            if let token = ownedToken { decisionChanged?(.own,token); if ended { source.finishCapture(token) } }
            return nil
        case .pass:
            replay(proxy)
            if newSession || wasPending {
                // A terminal event may arrive after all-lift or after a new raw
                // session. Cancel only the session associated with this prefix.
                let token = !ended && snapshot.direction != nil ? snapshot.token : captureToken ?? snapshot.token
                decisionChanged?(.pass,token); source.cancelSession(token)
            }
            if ended, let token = captureToken { source.finishCapture(token) }
            return Unmanaged.passUnretained(event)
        }
    }
    private func replay(_ proxy: CGEventTapProxy) {
        for event in prefix { event.tapPostEvent(proxy) }
        prefix = []
    }
    deinit {
        if let tap { CGEvent.tapEnable(tap:tap,enable:false); CFMachPortInvalidate(tap) }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(),runLoopSource,.commonModes) }
    }
}
