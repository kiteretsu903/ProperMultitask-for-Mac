import AppKit
import IOKit
import TrackpadInput

struct ShelfPinchTrackingSample {
    let time: TimeInterval
    let rawAmount: Double
}

struct ShelfPinchTrackingHistory {
    let confirmedAt: TimeInterval
    let samples: [ShelfPinchTrackingSample]
}

typealias ShelfPinchFirstDisplayInput = (pose: ShelfPinchSnapshot, history: ShelfPinchTrackingHistory?)

protocol ShelfTrackpadInputProviding: AnyObject {
    var update: (@Sendable (ShelfPinchSnapshot) -> Void)? { get set }
    var action: (@Sendable (ShelfPinchDirection,UInt) -> Void)? { get set }
    var deviceCount: Int { get }
    func start() -> Bool
    func stop()
    func updateVisible(_ value: Bool)
    func updateEligibility(inward: Bool, outward: Bool)
    func invalidateSession()
    func cancelSession(_ token: UInt)
    func finishCapture(_ token: UInt)
    func snapshot() -> ShelfPinchSnapshot
    func presentationSnapshot() -> ShelfPinchSnapshot
    func presentationSnapshotWithTrackingSamples() -> (ShelfPinchSnapshot,[ShelfPinchTrackingSample])
    func accepts(_ token: UInt) -> Bool
}
extension ShelfTrackpadInputProviding {
    func presentationSnapshot() -> ShelfPinchSnapshot { snapshot() }
    func presentationSnapshotWithTrackingSamples() -> (ShelfPinchSnapshot,[ShelfPinchTrackingSample]) {
        (presentationSnapshot(),[])
    }
    var update: (@Sendable (ShelfPinchSnapshot) -> Void)? { get { nil } set {} }
    func updateEligibility(inward: Bool, outward: Bool) {}
}
protocol ShelfGestureDeviceMonitor: AnyObject {
    func start() -> Bool
    func stop()
}

private let shelfSourceRoutingLock = NSLock()
private weak var shelfActiveTrackpadSource: ShelfTrackpadSource?
private let shelfContactCallback: TaskbarMTCallback = { device, touches, count, timestamp, _ in
    guard let device, (0...32).contains(count) else { return 0 }
    shelfSourceRoutingLock.lock(); let source = shelfActiveTrackpadSource; shelfSourceRoutingLock.unlock()
    guard let source, let token = source.beginCallback() else { return 0 }
    defer { source.endCallback() }
    var contacts: [ShelfPinchContact] = []
    if let touches {
        for index in 0..<Int(count) where touches[index].state == 4 {
            let touch = touches[index]
            contacts.append(.init(id:Int(touch.identifier),x:Double(touch.normalized.position.x),y:Double(touch.normalized.position.y)))
        }
    }
    source.receive(device:UInt(bitPattern:device),contacts:contacts,time:timestamp,expectedGeneration:token)
    return 0
}

/// Device lifetime and synchronous contact publication follow Rectangle's
/// unmerged TrackpadMultitouchTouchSource; radial recognition is Taskbar-specific.
final class ShelfTrackpadSource: ShelfTrackpadInputProviding, @unchecked Sendable {
    private let lock = NSLock()
    private let callbacks = DispatchGroup()
    private var accepting = false
    private var generation: UInt = 0
    private var callbackEpoch: UInt = 0
    private var lastFrameEpoch: [UInt:UInt] = [:]
    private var recognizer = ShelfPinchRecognizer()
    private var visible = false
    private var inwardAllowed = true
    private var outwardAllowed = true
    private var completedSnapshot: ShelfPinchSnapshot?
    private var presentationTerminal: ShelfPinchSnapshot?
    private var completedAt = 0.0
    private var inputReceivedAt: Double?
    private var inputEndedAt: Double?
    private var trackingHistoryToken: UInt?
    private var trackingHistory: [ShelfPinchTrackingSample] = []
    private var finishedToken: UInt?
    private var deviceList: CFArray?
    private var devices: [UnsafeMutableRawPointer] = []
    private var api: ShelfMultitouchAPI?
    var update: (@Sendable (ShelfPinchSnapshot) -> Void)?
    var action: (@Sendable (ShelfPinchDirection,UInt) -> Void)?
    init(acceptingFrames: Bool = false) { accepting = acceptingFrames }
    var deviceCount: Int { devices.count } // Main-thread lifecycle only.
    func start() -> Bool {
        guard devices.isEmpty else { return true }
        guard let api = ShelfMultitouchAPI.shared else { return false }
        shelfSourceRoutingLock.lock()
        guard shelfActiveTrackpadSource == nil || shelfActiveTrackpadSource === self else { shelfSourceRoutingLock.unlock(); return false }
        shelfActiveTrackpadSource = self; shelfSourceRoutingLock.unlock()
        self.api = api
        deviceList = api.createList()?.takeRetainedValue()
        if let deviceList {
            devices = (0..<CFArrayGetCount(deviceList)).compactMap { index in
                CFArrayGetValueAtIndex(deviceList,index).map { UnsafeMutableRawPointer(mutating:$0) }
            }
        }
        lock.lock(); recognizer.retainDevices(Set(devices.map { UInt(bitPattern:$0) })); accepting = true; callbackEpoch &+= 1; generation &+= 1; completedSnapshot = nil; presentationTerminal = nil; lock.unlock()
        for device in devices { api.register(device,shelfContactCallback); api.start(device,0) }
        return true
    }
    func stop() {
        lock.lock(); accepting = false; callbackEpoch &+= 1; generation &+= 1; recognizer.cancelUntilLift(); completedSnapshot = nil; presentationTerminal = nil; lock.unlock()
        if let api { for device in devices { api.stop(device); api.unregister(device,shelfContactCallback) } }
        callbacks.wait()
        devices = []; deviceList = nil; api = nil
        shelfSourceRoutingLock.lock()
        if shelfActiveTrackpadSource === self { shelfActiveTrackpadSource = nil }
        shelfSourceRoutingLock.unlock()
    }
    func updateVisible(_ value: Bool) { lock.lock(); visible = value; lock.unlock() }
    func updateEligibility(inward: Bool, outward: Bool) {
        lock.lock(); defer { lock.unlock() }
        if (inwardAllowed && !inward) || (outwardAllowed && !outward) {
            callbackEpoch &+= 1; generation &+= 1; recognizer.cancelUntilLift(); completedSnapshot = nil; presentationTerminal = nil
        }
        inwardAllowed = inward; outwardAllowed = outward
    }
    func invalidateSession() { lock.lock(); callbackEpoch &+= 1; generation &+= 1; recognizer.cancelUntilLift(); completedSnapshot = nil; presentationTerminal = nil; lock.unlock() }
    func cancelSession(_ token: UInt) {
        lock.lock(); defer { lock.unlock() }
        guard generation == token else { return }
        callbackEpoch &+= 1; generation &+= 1; recognizer.cancelUntilLift(); completedSnapshot = nil; presentationTerminal = nil
    }
    func finishCapture(_ token: UInt) {
        lock.lock(); defer { lock.unlock() }
        if generation == token { finishedToken = token }
        if completedSnapshot?.token == token { completedSnapshot = nil }
    }
    func snapshot() -> ShelfPinchSnapshot {
        lock.lock(); defer { lock.unlock() }
        guard accepting else { return .init() }
        var value = recognizer.snapshot
        // The native terminal can arrive after a partial lift and its tail.
        // Keep that same release available even if the recognizer is blocked.
        if let completedSnapshot, ProcessInfo.processInfo.systemUptime-completedAt < 1 {
            return completedSnapshot
        }
        if value.phase == .ended { return .init(token:generation) }
        value.receivedTime = inputReceivedAt
        value.token = generation; return value
    }
    /// Native capture retirement must not erase the pose that is already
    /// queued for presentation. This read never restores native ownership.
    func presentationSnapshot() -> ShelfPinchSnapshot {
        lock.lock(); defer { lock.unlock() }
        return presentationSnapshotLocked()
    }
    func presentationSnapshotWithTrackingSamples() -> (ShelfPinchSnapshot,[ShelfPinchTrackingSample]) {
        lock.lock(); defer { lock.unlock() }
        let pose = presentationSnapshotLocked()
        let samples = accepting && pose.phase == .tracking && pose.token == trackingHistoryToken ? trackingHistory : []
        return (pose,samples)
    }
    private func presentationSnapshotLocked() -> ShelfPinchSnapshot {
        guard accepting else { return .init() }
        if let terminal = presentationTerminal, terminal.token == generation { return terminal }
        var value = recognizer.snapshot
        if value.phase == .ended { return .init(token:generation) }
        value.receivedTime = inputReceivedAt
        value.token = generation; return value
    }
    func accepts(_ token: UInt) -> Bool { lock.lock(); defer { lock.unlock() }; return accepting && generation == token }
    func beginCallback() -> UInt? {
        lock.lock(); defer { lock.unlock() }
        guard accepting else { return nil }
        callbacks.enter(); return callbackEpoch
    }
    func endCallback() { callbacks.leave() }
    func receive(device: UInt, contacts: [ShelfPinchContact], time: Double, expectedGeneration: UInt) {
        lock.lock()
        guard accepting else { lock.unlock(); return }
        guard callbackEpoch == expectedGeneration else {
            // An entered lift may complete after cancellation. Retire old
            // contacts only if this device has not published a newer epoch.
            if contacts.isEmpty, lastFrameEpoch[device] == expectedGeneration {
                _ = recognizer.receive(device:device,contacts:[],time:time,visible:visible)
                lastFrameEpoch[device] = callbackEpoch
            }
            lock.unlock(); return
        }
        lastFrameEpoch[device] = callbackEpoch
        let previous = recognizer.releaseSnapshot(at:time), wasBlocked = recognizer.isBlocked, priorToken = generation
        let deviceOverlap = !contacts.isEmpty && recognizer.hasContacts && !recognizer.hasContacts(on:device)
        if !recognizer.hasContacts, !contacts.isEmpty {
            generation &+= 1; completedSnapshot = nil; presentationTerminal = nil; inputReceivedAt = nil; inputEndedAt = nil
        }
        var state = recognizer.receive(device:device,contacts:contacts,time:time,visible:visible,inwardAllowed:inwardAllowed,outwardAllowed:outwardAllowed)
        if contacts.count == 4, state.direction != nil, state.phase == .tracking {
            inputReceivedAt = ProcessInfo.processInfo.systemUptime
        }
        // A same-device tail cannot revoke a release. A different device
        // invalidates native capture so its gesture cannot borrow the release.
        if deviceOverlap || (!wasBlocked && recognizer.isBlocked && previous.phase == .tracking) {
            generation &+= 1; completedSnapshot = nil; presentationTerminal = nil
        }
        let token = generation; state.token = token
        var progress = state
        if !recognizer.hasContacts, previous.direction != nil {
            progress = previous; progress.token = token; progress.trigger = nil; progress.phase = .ended
        }
        else if recognizer.isBlocked, previous.phase == .tracking, previous.direction != nil {
            progress = previous; progress.token = priorToken; progress.phase = .cancelled
        }
        progress.receivedTime = inputReceivedAt
        if progress.phase == .tracking, progress.direction == .inward, progress.ownsGesture,
           let received = inputReceivedAt {
            if trackingHistoryToken != token {
                trackingHistoryToken = token
                trackingHistory.removeAll(keepingCapacity:true)
            }
            trackingHistory.append(.init(time:received,rawAmount:progress.rawAmount ?? progress.amount))
            if trackingHistory.count > 64 { trackingHistory.removeFirst() }
        }
        if progress.phase == .ended, inputEndedAt == nil { inputEndedAt = ProcessInfo.processInfo.systemUptime }
        progress.terminalReceivedTime = inputEndedAt
        if progress.phase == .ended, progress.direction != nil, presentationTerminal?.token != token {
            presentationTerminal = progress
        }
        if progress.phase == .ended, progress.direction != nil, finishedToken != token, completedSnapshot?.token != token {
            completedSnapshot = progress; completedAt = ProcessInfo.processInfo.systemUptime
        }
        let action = self.action, update = self.update
        lock.unlock()
        if progress.direction != nil { update?(progress) }
        if let trigger = state.trigger { action?(trigger,token) }
    }
    deinit { stop() }
}

private final class ShelfMultitouchAPI {
    typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    typealias Register = @convention(c) (UnsafeMutableRawPointer?,TaskbarMTCallback?) -> Void
    typealias Start = @convention(c) (UnsafeMutableRawPointer?,Int32) -> Void
    typealias Stop = @convention(c) (UnsafeMutableRawPointer?) -> Void
    static let shared = ShelfMultitouchAPI()
    let createList: CreateList, register: Register, unregister: Register, start: Start, stop: Stop
    private let handle: UnsafeMutableRawPointer
    private init?() {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport",RTLD_LAZY|RTLD_LOCAL) else { return nil }
        guard let create = dlsym(handle,"MTDeviceCreateList"), let register = dlsym(handle,"MTRegisterContactFrameCallback"),
              let unregister = dlsym(handle,"MTUnregisterContactFrameCallback"), let start = dlsym(handle,"MTDeviceStart"), let stop = dlsym(handle,"MTDeviceStop") else {
            dlclose(handle); return nil
        }
        self.handle = handle
        createList = unsafeBitCast(create,to:CreateList.self); self.register = unsafeBitCast(register,to:Register.self)
        self.unregister = unsafeBitCast(unregister,to:Register.self); self.start = unsafeBitCast(start,to:Start.self); self.stop = unsafeBitCast(stop,to:Stop.self)
    }
}

/// IOKit notifications are armed by draining the initial matching iterator.
/// Coalesce hotplug notifications before re-enumerating MultitouchSupport devices.
final class ShelfTrackpadMonitor: ShelfGestureDeviceMonitor {
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var pending = false
    private var generation: UInt = 0
    let changed: () -> Void
    init(changed: @escaping () -> Void) { self.changed = changed }
    @discardableResult func start() -> Bool {
        guard port == nil else { return true }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return false }
        self.port = port; IONotificationPortSetDispatchQueue(port,.main)
        for name in [kIOFirstMatchNotification,kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let result = IOServiceAddMatchingNotification(port,name,IOServiceMatching("AppleMultitouchDevice"),{ context, iterator in
                guard let context else { return }
                let monitor = Unmanaged<ShelfTrackpadMonitor>.fromOpaque(context).takeUnretainedValue()
                if ShelfTrackpadMonitor.drain(iterator) { monitor.scheduleChange() }
            },Unmanaged.passUnretained(self).toOpaque(),&iterator)
            guard result == KERN_SUCCESS else { if iterator != 0 { IOObjectRelease(iterator) }; stop(); return false }
            iterators.append(iterator); _ = Self.drain(iterator)
        }
        return true
    }
    func stop() {
        generation &+= 1; pending = false
        for iterator in iterators { IOObjectRelease(iterator) }; iterators = []
        if let port { IONotificationPortDestroy(port) }; port = nil
    }
    private static func drain(_ iterator: io_iterator_t) -> Bool {
        var any = false
        while case let device = IOIteratorNext(iterator), device != 0 { any = true; IOObjectRelease(device) }
        return any
    }
    private func scheduleChange() {
        guard !pending else { return }; pending = true; let token = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.port != nil, self.generation == token else { return }
            self.pending = false; self.changed()
        }
    }
    deinit { stop() }
}
