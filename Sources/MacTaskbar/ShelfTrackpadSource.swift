import AppKit
import IOKit
import TaskbarCore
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
    var desktopAllowsInterception: (@Sendable () -> Bool)? { get set }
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
}
protocol ShelfGestureDeviceMonitor: AnyObject {
    func start() -> Bool
    func stop()
}

struct TrackpadDeviceSession: Sendable {
    private var owner: UInt?
    private var waitingForLift = Set<UInt>()

    mutating func accepts(device: UInt, contacts: Int) -> Bool {
        if owner == device {
            if contacts == 0 { owner = nil }
            return true
        }
        if contacts == 0 {
            waitingForLift.remove(device)
            return false
        }
        guard owner == nil, waitingForLift.isEmpty else {
            waitingForLift.insert(device)
            return false
        }
        owner = device
        return true
    }
}

private let busRoutingLock = NSLock()
private weak var activeTrackpadBus: TrackpadMultitouchBus?
private let busContactCallback: TaskbarMTCallback = { device, touches, count, timestamp, _ in
    guard let device, (0...32).contains(count) else { return 0 }
    busRoutingLock.lock(); let bus = activeTrackpadBus; busRoutingLock.unlock()
    guard let bus, let epoch = bus.beginCallback() else { return 0 }
    defer { bus.endCallback() }
    var contacts: [WindowTouchContact] = []
    contacts.reserveCapacity(Int(max(count, 0)))
    if let touches {
        for index in 0..<Int(count) where touches[index].state == 4 {
            let t = touches[index]
            contacts.append(WindowTouchContact(
                identifier: Int(t.identifier),
                position: WindowTouchPoint(x: Double(t.normalized.position.x), y: Double(t.normalized.position.y)),
                velocity: WindowTouchPoint(x: Double(t.normalized.velocity.x), y: Double(t.normalized.velocity.y)),
                fingerID: Int(t.fingerID),
                handID: Int(t.handID),
                size: Double(t.size),
                majorAxis: Double(t.majorAxis)
            ))
        }
    }
    bus.deliver(device: UInt(bitPattern: device), contacts: contacts, time: timestamp, expectedEpoch: epoch)
    return 0
}

/// Shared MultitouchSupport device bus allowing App Panel radial pinch and
/// window directional swipes to coexist simultaneously with per-session arbitration.
final class TrackpadMultitouchBus: @unchecked Sendable {
    enum SessionOwner { case undecided, shelfPinch, windowSwipe }

    static let shared = TrackpadMultitouchBus()

    private let useHardware: Bool
    private let lifecycleLock = NSLock()
    private let deliveryLock = NSLock()
    private let stateLock = NSLock()
    private let callbacks = DispatchGroup()

    private weak var shelfClient: ShelfTrackpadSource?
    private weak var windowClient: WindowTrackpadSource?
    private var accepting = false
    private var callbackEpoch: UInt = 0
    private var sessionOwner: SessionOwner = .undecided
    private var activeDeviceContacts: [UInt: Int] = [:]
    private var cachedDeviceCount = 0

    private var api: ShelfMultitouchAPI?
    private var deviceList: CFArray?
    private var devices: [UnsafeMutableRawPointer] = []

    init(useHardware: Bool = true) {
        self.useHardware = useHardware
    }

    var available: Bool { !useHardware || ShelfMultitouchAPI.shared != nil }
    var deviceCount: Int { stateLock.withLock { cachedDeviceCount } }
    var isShelfSessionClaimed: Bool { stateLock.withLock { sessionOwner == .shelfPinch } }

    func registerShelf(_ client: ShelfTrackpadSource) -> Set<UInt>? {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        guard ensureHardwareStartedLocked(forceReconcile: true) else { return nil }
        return deliveryLock.withLock {
            stateLock.withLock {
                shelfClient = client
                accepting = true
                return Set(devices.map { UInt(bitPattern: $0) })
            }
        }
    }

    func unregisterShelf(_ client: ShelfTrackpadSource) {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        let shouldStopHardware = deliveryLock.withLock {
            stateLock.withLock { () -> Bool in
                guard shelfClient === client else { return false }
                shelfClient = nil
                if sessionOwner == .shelfPinch { sessionOwner = .undecided }
                guard windowClient == nil else { return false }
                accepting = false
                callbackEpoch &+= 1
                activeDeviceContacts.removeAll()
                sessionOwner = .undecided
                return true
            }
        }
        if shouldStopHardware { stopHardwareLocked() }
    }

    func registerWindow(_ client: WindowTrackpadSource) -> Bool {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        guard ensureHardwareStartedLocked(forceReconcile: true) else { return false }
        deliveryLock.withLock {
            stateLock.withLock {
                windowClient = client
                accepting = true
            }
        }
        return true
    }

    func unregisterWindow(_ client: WindowTrackpadSource) {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        let shouldStopHardware = deliveryLock.withLock {
            stateLock.withLock { () -> Bool in
                guard windowClient === client else { return false }
                windowClient = nil
                if sessionOwner == .windowSwipe { sessionOwner = .undecided }
                guard shelfClient == nil else { return false }
                accepting = false
                callbackEpoch &+= 1
                activeDeviceContacts.removeAll()
                sessionOwner = .undecided
                return true
            }
        }
        if shouldStopHardware { stopHardwareLocked() }
    }

    func refreshDevices() {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        guard stateLock.withLock({ shelfClient != nil || windowClient != nil }) else { return }
        _ = ensureHardwareStartedLocked(forceReconcile: true, forceRestart: true)
    }

    func beginCallback() -> UInt? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard accepting else { return nil }
        callbacks.enter()
        return callbackEpoch
    }

    func endCallback() { callbacks.leave() }

    func claimShelfPinch() {
        let window: WindowTrackpadSource? = stateLock.withLock {
            guard !activeDeviceContacts.isEmpty, sessionOwner == .undecided else { return nil }
            sessionOwner = .shelfPinch
            return windowClient
        }
        window?.contaminateSession()
    }

    func releaseShelfPinchIfOwned() {
        stateLock.withLock {
            if sessionOwner == .shelfPinch { sessionOwner = .undecided }
        }
    }

    func claimWindowSwipe() {
        let shelf: ShelfTrackpadSource? = stateLock.withLock {
            guard !activeDeviceContacts.isEmpty, sessionOwner == .undecided else { return nil }
            sessionOwner = .windowSwipe
            return shelfClient
        }
        shelf?.invalidateSession()
    }

    func deliver(device: UInt, contacts: [WindowTouchContact], time: Double, expectedEpoch: UInt = 0) {
        deliveryLock.lock()
        defer { deliveryLock.unlock() }

        let route = stateLock.withLock { () -> (shelf: ShelfTrackpadSource?, shelfEpoch: UInt, window: WindowTrackpadSource?, owner: SessionOwner, validEpoch: Bool) in
            let validEpoch = !useHardware || (accepting && callbackEpoch == expectedEpoch)
            if validEpoch {
                if contacts.isEmpty { activeDeviceContacts.removeValue(forKey: device) }
                else { activeDeviceContacts[device] = contacts.count }
                if activeDeviceContacts.isEmpty { sessionOwner = .undecided }
            }
            return (shelfClient, shelfClient?.currentCallbackEpoch ?? 0, windowClient, sessionOwner, validEpoch)
        }

        if !route.validEpoch {
            if contacts.isEmpty, let shelf = route.shelf {
                shelf.retireLiftAfterCancellation(device: device, time: time, expectedGeneration: route.shelfEpoch)
            }
            return
        }

        if contacts.isEmpty || route.owner != .windowSwipe, let shelf = route.shelf {
            let pinchContacts = contacts.map { ShelfPinchContact(id: $0.identifier, x: $0.position.x, y: $0.position.y) }
            shelf.receive(device: device, contacts: pinchContacts, time: time, expectedGeneration: route.shelfEpoch)
        }
        if contacts.isEmpty || route.owner != .shelfPinch, let window = route.window {
            window.receive(device: device, contacts: contacts, time: time)
        }
    }

    private func ensureHardwareStartedLocked(forceReconcile: Bool, forceRestart: Bool = false) -> Bool {
        guard useHardware else { return true }
        guard let api = ShelfMultitouchAPI.shared else { return false }
        let enumerated = Self.enumerateDevices(using: api)
        let newIDs = enumerated.devices.map { UInt(bitPattern: $0) }
        let oldIDs = devices.map { UInt(bitPattern: $0) }
        let alreadyRunning = self.api != nil
        if alreadyRunning && !forceRestart && (!forceReconcile || newIDs == oldIDs) {
            return true
        }
        if alreadyRunning {
            let (shelf, window) = deliveryLock.withLock {
                stateLock.withLock { () -> (ShelfTrackpadSource?, WindowTrackpadSource?) in
                    accepting = false
                    callbackEpoch &+= 1
                    activeDeviceContacts.removeAll()
                    sessionOwner = .undecided
                    return (shelfClient, windowClient)
                }
            }
            stopHardwareLocked()
            shelf?.invalidateSession()
            window?.resetSession()
        }
        busRoutingLock.lock()
        activeTrackpadBus = self
        busRoutingLock.unlock()
        self.api = api
        self.deviceList = enumerated.list
        self.devices = enumerated.devices
        let idsSet = Set(newIDs)
        stateLock.withLock {
            cachedDeviceCount = enumerated.devices.count
            accepting = true
            callbackEpoch &+= 1
            shelfClient?.retainDevices(idsSet)
        }
        for device in devices {
            api.register(device, busContactCallback)
            api.start(device, 0)
        }
        return true
    }

    private func stopHardwareLocked() {
        guard useHardware else { return }
        if let api {
            for device in devices {
                api.stop(device)
                api.unregister(device, busContactCallback)
            }
        }
        callbacks.wait()
        devices = []
        deviceList = nil
        api = nil
        stateLock.withLock { cachedDeviceCount = 0 }
        busRoutingLock.lock()
        if activeTrackpadBus === self { activeTrackpadBus = nil }
        busRoutingLock.unlock()
    }

    private static func enumerateDevices(using api: ShelfMultitouchAPI) -> (list: CFArray?, devices: [UnsafeMutableRawPointer]) {
        guard let list = api.createList()?.takeRetainedValue() else { return (nil, []) }
        let listDevices = (0..<CFArrayGetCount(list)).compactMap { index in
            CFArrayGetValueAtIndex(list, index).map { UnsafeMutableRawPointer(mutating: $0) }
        }
        return (list, listDevices)
    }

    deinit {
        lifecycleLock.lock()
        stopHardwareLocked()
        lifecycleLock.unlock()
    }
}

/// Device lifetime and contact routing run on the shared TrackpadMultitouchBus;
/// radial recognition is App Panel specific.
final class ShelfTrackpadSource: ShelfTrackpadInputProviding, @unchecked Sendable {
    private let bus: TrackpadMultitouchBus
    private let lock = NSLock()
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
    private var sessionDesktopChecked = false
    private var sessionDesktopAllowed = true
    var update: (@Sendable (ShelfPinchSnapshot) -> Void)?
    var desktopAllowsInterception: (@Sendable () -> Bool)?
    init(acceptingFrames: Bool = false, bus: TrackpadMultitouchBus = .shared) {
        accepting = acceptingFrames
        self.bus = bus
    }
    var deviceCount: Int { bus.deviceCount }
    var currentCallbackEpoch: UInt { lock.withLock { callbackEpoch } }
    func start() -> Bool {
        guard let deviceIDs = bus.registerShelf(self) else { return false }
        lock.lock()
        recognizer.retainDevices(deviceIDs)
        accepting = true
        callbackEpoch &+= 1
        generation &+= 1
        completedSnapshot = nil
        presentationTerminal = nil
        sessionDesktopChecked = false
        sessionDesktopAllowed = true
        lock.unlock()
        return true
    }
    func stop() {
        lock.lock()
        accepting = false
        callbackEpoch &+= 1
        generation &+= 1
        recognizer.cancelUntilLift()
        completedSnapshot = nil
        presentationTerminal = nil
        sessionDesktopChecked = false
        sessionDesktopAllowed = true
        lock.unlock()
        bus.unregisterShelf(self)
    }
    func retainDevices(_ available: Set<UInt>) {
        lock.lock()
        recognizer.retainDevices(available)
        lock.unlock()
    }
    func updateVisible(_ value: Bool) { lock.lock(); visible = value; lock.unlock() }
    func updateEligibility(inward: Bool, outward: Bool) {
        lock.lock(); defer { lock.unlock() }
        if (inwardAllowed && !inward) || (outwardAllowed && !outward) {
            callbackEpoch &+= 1; generation &+= 1; recognizer.cancelUntilLift(); completedSnapshot = nil; presentationTerminal = nil
            sessionDesktopChecked = false; sessionDesktopAllowed = true
        }
        inwardAllowed = inward; outwardAllowed = outward
    }
    func invalidateSession() {
        lock.lock()
        callbackEpoch &+= 1; generation &+= 1; recognizer.cancelUntilLift(); completedSnapshot = nil; presentationTerminal = nil
        sessionDesktopChecked = false; sessionDesktopAllowed = true
        lock.unlock()
    }
    func cancelSession(_ token: UInt) {
        lock.lock(); defer { lock.unlock() }
        guard generation == token else { return }
        callbackEpoch &+= 1; generation &+= 1; recognizer.cancelUntilLift(); completedSnapshot = nil; presentationTerminal = nil
        sessionDesktopChecked = false; sessionDesktopAllowed = true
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
        if let completedSnapshot, ProcessInfo.processInfo.systemUptime-completedAt < 1 {
            return completedSnapshot
        }
        if value.phase == .ended { return .init(token:generation) }
        value.receivedTime = inputReceivedAt
        value.token = generation; return value
    }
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
    func retireLiftAfterCancellation(device: UInt, time: Double, expectedGeneration: UInt) {
        lock.lock()
        defer { lock.unlock() }
        if lastFrameEpoch[device] == expectedGeneration {
            _ = recognizer.receive(device: device, contacts: [], time: time, visible: visible)
            lastFrameEpoch[device] = callbackEpoch
        }
    }
    func receive(device: UInt, contacts: [ShelfPinchContact], time: Double, expectedGeneration: UInt) {
        lock.lock()
        guard accepting else { lock.unlock(); return }
        guard callbackEpoch == expectedGeneration else {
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
            sessionDesktopChecked = false; sessionDesktopAllowed = true
        }
        if !recognizer.isBlocked && !sessionDesktopChecked && contacts.count >= 4 {
            let probe = desktopAllowsInterception
            lock.unlock()
            let allowed = probe?() ?? true
            lock.lock()
            guard accepting else { lock.unlock(); return }
            guard callbackEpoch == expectedGeneration else {
                if contacts.isEmpty, lastFrameEpoch[device] == expectedGeneration {
                    _ = recognizer.receive(device:device,contacts:[],time:time,visible:visible)
                    lastFrameEpoch[device] = callbackEpoch
                }
                lock.unlock(); return
            }
            sessionDesktopChecked = true
            sessionDesktopAllowed = allowed
        }
        let sessionInward = inwardAllowed && sessionDesktopAllowed
        let sessionOutward = outwardAllowed && sessionDesktopAllowed
        var state = recognizer.receive(device:device,contacts:contacts,time:time,visible:visible,inwardAllowed:sessionInward,outwardAllowed:sessionOutward)
        if !sessionDesktopAllowed {
            recognizer.cancelUntilLift()
            if !recognizer.hasContacts {
                sessionDesktopChecked = false; sessionDesktopAllowed = true
            }
            lock.unlock()
            return
        }
        if !recognizer.hasContacts {
            sessionDesktopChecked = false; sessionDesktopAllowed = true
        }
        if (4...5).contains(contacts.count), state.direction != nil, state.phase == .tracking {
            inputReceivedAt = ProcessInfo.processInfo.systemUptime
        }
        if deviceOverlap || (!wasBlocked && recognizer.isBlocked && previous.phase == .tracking) {
            generation &+= 1; completedSnapshot = nil; presentationTerminal = nil
        }
        let token = generation; state.token = token
        var progress = state
        if !recognizer.hasContacts, previous.direction != nil {
            progress = previous; progress.token = token; progress.phase = .ended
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
        let confirmedPinch = progress.direction != nil && progress.ownsGesture
            && ((progress.phase == .tracking && progress.amount >= 0.35) || progress.phase == .ended)
        let releasePinch = !wasBlocked && recognizer.isBlocked || progress.phase == .cancelled
        progress.awaitingSwipeArbitration = !confirmedPinch && !bus.isShelfSessionClaimed
        let update = self.update
        lock.unlock()
        if confirmedPinch { bus.claimShelfPinch() }
        else if releasePinch { bus.releaseShelfPinchIfOwned() }
        if progress.direction != nil { update?(progress) }
    }
    deinit { stop() }
}

final class WindowTrackpadSource: @unchecked Sendable {
    private let bus: TrackpadMultitouchBus
    private let lock = NSLock()
    private var accepting = false
    private var session = TrackpadDeviceSession()

    var onContactFrame: ((WindowTouchFrame) -> Void)?
    var onDeviceOverlap: (() -> Void)?
    var onContactCount: ((Int) -> Void)?
    var onContaminate: (() -> Void)?
    var onReset: (() -> Void)?

    init(bus: TrackpadMultitouchBus = .shared) {
        self.bus = bus
    }

    var available: Bool { bus.available }
    var deviceCount: Int { bus.deviceCount }

    func start() -> Bool {
        lock.withLock {
            accepting = true
            session = TrackpadDeviceSession()
        }
        guard bus.registerWindow(self) else {
            lock.withLock { accepting = false }
            return false
        }
        return true
    }

    func stop() {
        lock.withLock {
            accepting = false
            session = TrackpadDeviceSession()
        }
        bus.unregisterWindow(self)
    }

    func refreshDevices() {
        bus.refreshDevices()
    }

    func claimSwipeOwnership() {
        bus.claimWindowSwipe()
    }

    func contaminateSession() {
        onContaminate?()
    }

    func resetSession() {
        lock.withLock { session = TrackpadDeviceSession() }
        onReset?()
    }

    func receive(device: UInt, contacts: [WindowTouchContact], time: Double) {
        let accepted = lock.withLock { () -> Bool? in
            guard accepting else { return nil }
            return session.accepts(device: device, contacts: contacts.count)
        }
        guard let accepted else { return }
        guard accepted else {
            if !contacts.isEmpty { onDeviceOverlap?() }
            return
        }
        onContactCount?(contacts.count)
        onContactFrame?(WindowTouchFrame(timestamp: time, touches: contacts))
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
