import AppKit

struct ShelfDockGesture {
    enum Motion: Int64 { case horizontal = 1, vertical = 2, scale = 3 }
    let motion: Motion
    let phase: Int
    let progress: Double
}

/// macOS 27 stores Dock gestures in an IOHIDEvent payload. Older versions
/// expose DockSwipe subtype=23, motion and phase in CGEvent fields.
final class ShelfDockGestureDecoder: @unchecked Sendable {
    private typealias CopyHID = @convention(c) (CGEvent) -> Unmanaged<CFTypeRef>?
    private typealias GetType = @convention(c) (CFTypeRef) -> UInt32
    private typealias GetFlags = @convention(c) (CFTypeRef) -> UInt32
    private typealias GetInteger = @convention(c) (CFTypeRef, UInt32) -> Int64
    private typealias GetFloat = @convention(c) (CFTypeRef, UInt32) -> Double
    private var copy: CopyHID?
    private var type: GetType?
    private var flags: GetFlags?
    private var integer: GetInteger?
    private var float: GetFloat?
    private var handles: [UnsafeMutableRawPointer] = []

    init() {
        for path in ["/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", "/System/Library/Frameworks/IOKit.framework/IOKit"] {
            if let handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL) { handles.append(handle) }
        }
        func symbol<T>(_ name: String, _ type: T.Type) -> T? {
            for handle in handles { if let value = dlsym(handle, name) { return unsafeBitCast(value, to: type) } }
            return nil
        }
        copy = symbol("CGEventCopyIOHIDEvent", CopyHID.self)
        type = symbol("IOHIDEventGetType", GetType.self)
        flags = symbol("IOHIDEventGetEventFlags", GetFlags.self)
        integer = symbol("IOHIDEventGetIntegerValue", GetInteger.self)
        float = symbol("IOHIDEventGetFloatValue", GetFloat.self)
    }

    var available: Bool {
        if #available(macOS 27, *) { return copy != nil && type != nil && flags != nil && integer != nil && float != nil }
        return true
    }

    func decode(_ event: CGEvent) -> ShelfDockGesture? {
        guard [29, 30].contains(event.type.rawValue) else { return nil }
        if let copy, let type, let flags, let integer, let float, let payload = copy(event)?.takeRetainedValue() {
            guard type(payload) == 23,
                  let motion = ShelfDockGesture.Motion(rawValue: integer(payload, (23 << 16) + 1)) else { return nil }
            let value = float(payload, (23 << 16) + 2)
            guard value.isFinite else { return nil }
            return .init(motion: motion, phase: Int((flags(payload) >> 24) & 0xff), progress: value)
        }
        if #available(macOS 27, *) { return nil }
        guard event.getIntegerValueField(CGEventField(rawValue: 110)!) == 23,
              let motion = ShelfDockGesture.Motion(rawValue: event.getIntegerValueField(CGEventField(rawValue: 123)!)) else { return nil }
        let progress = event.getDoubleValueField(CGEventField(rawValue: 124)!)
        guard progress.isFinite else { return nil }
        return .init(motion: motion, phase: Int(event.getIntegerValueField(CGEventField(rawValue: 132)!)), progress: progress)
    }

    deinit { for handle in handles { dlclose(handle) } }
}

/// Decides Dock Scale gesture ownership immediately from the packet's signed
/// progress and desktop/panel state, buffering only an unsigned `progress == 0`
/// prefix when needed.
struct ShelfPinchCapture {
    enum Decision: Equatable { case pending, own, pass }
    enum ScaleDirection: Equatable { case inward, outward }

    private(set) var decision: Decision = .pass
    private(set) var active = false
    private(set) var direction: ScaleDirection?
    private var began = 0.0

    mutating func receiveScale(
        phase: Int,
        progress: Double,
        time: Double,
        desktopAllowsInterception: Bool,
        panelInterceptsOutward: Bool,
        fallbackDirection: ShelfPinchDirection? = nil
    ) -> Decision {
        if phase & 1 != 0 || !active {
            active = true
            began = time
            direction = nil
            decision = desktopAllowsInterception ? .pending : .pass
        }
        if decision == .pending {
            let resolved: ScaleDirection?
            if progress < 0 {
                resolved = .inward
            } else if progress > 0 {
                resolved = .outward
            } else if let fallbackDirection {
                resolved = fallbackDirection == .inward ? .inward : .outward
            } else {
                resolved = nil
            }
            if let resolved {
                direction = resolved
                switch resolved {
                case .inward:
                    decision = .own
                case .outward:
                    decision = panelInterceptsOutward ? .own : .pass
                }
            } else if time - began >= 0.12 || phase & (4 | 8) != 0 {
                decision = .pass
            }
        }
        let result = decision
        if phase & (4 | 8) != 0 { active = false }
        return result
    }

    mutating func abandon() {
        decision = .pass
        active = false
        direction = nil
    }
}

private final class ShelfPinchTapBox: @unchecked Sendable {
    private let lock = NSLock()
    private weak var owner: ShelfPinchEventTap?

    init(owner: ShelfPinchEventTap) {
        self.owner = owner
    }

    func receive(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let target = lock.withLock { owner }
        guard let target else { return Unmanaged.passUnretained(event) }
        return target.receive(proxy: proxy, type: type, event: event)
    }

    func clear() {
        lock.withLock { owner = nil }
    }
}

private let shelfPinchTapCallback: CGEventTapCallBack = { proxy, type, event, context in
    guard let context else { return Unmanaged.passUnretained(event) }
    return Unmanaged<ShelfPinchTapBox>.fromOpaque(context).takeUnretainedValue()
        .receive(proxy: proxy, type: type, event: event)
}

protocol ShelfGestureCapture: AnyObject {
    var failed: (@MainActor () -> Void)? { get set }
    var active: Bool { get }
    var decisionChanged: (@MainActor (ShelfPinchCapture.Decision, UInt) -> Void)? { get set }
    func updatePanelActive(_ active: Bool)
    func start() -> Bool
    func recover() -> Bool
    func stop()
    func invalidateSession()
}

final class ShelfPinchEventTap: ShelfGestureCapture, @unchecked Sendable {
    private static let outwardSuppressionCooldown = 0.30

    private let lifecycleLock = NSLock()
    private let stateLock = NSLock()
    private let source: any ShelfTrackpadInputProviding
    private let desktopAllowsInterception: @Sendable () -> Bool

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?
    private var tapExitGroup: DispatchGroup?
    private var tapBox: ShelfPinchTapBox?
    private var decoder: ShelfDockGestureDecoder?
    private var generation: UInt = 0

    private var capture = ShelfPinchCapture()
    private var prefix: [CGEvent] = []
    private var captureToken: UInt?
    private var ownedToken: UInt?
    private var sessionCaptureAllowed = true
    private var panelActive = false
    private var outwardSuppressUntil = 0.0

    private var failedCallback: (@MainActor () -> Void)?
    private var decisionChangedCallback: (@MainActor (ShelfPinchCapture.Decision, UInt) -> Void)?

    var failed: (@MainActor () -> Void)? {
        get { stateLock.withLock { failedCallback } }
        set { stateLock.withLock { failedCallback = newValue } }
    }

    var decisionChanged: (@MainActor (ShelfPinchCapture.Decision, UInt) -> Void)? {
        get { stateLock.withLock { decisionChangedCallback } }
        set { stateLock.withLock { decisionChangedCallback = newValue } }
    }

    var active: Bool {
        stateLock.withLock {
            guard let tap else { return false }
            return CGEvent.tapIsEnabled(tap: tap)
        }
    }

    init(
        source: any ShelfTrackpadInputProviding,
        desktopAllowsInterception: @escaping @Sendable () -> Bool = { ShelfDesktopProbe.shared.probe(maxAge: 0) != .displaced }
    ) {
        self.source = source
        self.desktopAllowsInterception = desktopAllowsInterception
    }

    func updatePanelActive(_ active: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        stateLock.withLock {
            if panelActive && !active {
                outwardSuppressUntil = max(outwardSuppressUntil, now + Self.outwardSuppressionCooldown)
            }
            panelActive = active
        }
    }

    func start() -> Bool {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        return startLocked()
    }

    private func startLocked() -> Bool {
        let alreadyActive: Bool? = stateLock.withLock {
            guard let tap else { return nil }
            return CGEvent.tapIsEnabled(tap: tap)
        }
        if let alreadyActive { return alreadyActive }

        let decoder = ShelfDockGestureDecoder()
        guard decoder.available else { return false }

        let box = ShelfPinchTapBox(owner: self)
        let retainedBox = Unmanaged.passRetained(box)
        let startGeneration = stateLock.withLock { () -> UInt in
            generation &+= 1
            self.decoder = decoder
            self.tapBox = box
            return generation
        }

        let ready = DispatchSemaphore(value: 0)
        let exitGroup = DispatchGroup()
        exitGroup.enter()
        let thread = Thread { [weak self] in
            defer {
                box.clear()
                retainedBox.release()
                exitGroup.leave()
            }
            guard let self else {
                ready.signal()
                return
            }
            Thread.current.name = "app.mactaskbar.shelf-pinch-tap"
            let mask: CGEventMask = (1 << 29) | (1 << 30)
            guard let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: shelfPinchTapCallback,
                userInfo: retainedBox.toOpaque()
            ), let runLoopSource = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
                ready.signal()
                return
            }
            let runLoop = CFRunLoopGetCurrent()

            let installed = self.stateLock.withLock { () -> Bool in
                guard self.generation == startGeneration, self.tap == nil else { return false }
                CFRunLoopAddSource(runLoop, runLoopSource, .commonModes)
                CGEvent.tapEnable(tap: tap, enable: true)
                self.tap = tap
                self.runLoopSource = runLoopSource
                self.tapRunLoop = runLoop
                return true
            }
            guard installed else {
                CFMachPortInvalidate(tap)
                ready.signal()
                return
            }

            ready.signal()
            CFRunLoopRun()

            CGEvent.tapEnable(tap: tap, enable: false)
            CFRunLoopRemoveSource(runLoop, runLoopSource, .commonModes)
            CFMachPortInvalidate(tap)
            self.stateLock.withLock {
                if self.tap === tap {
                    self.tap = nil
                    self.runLoopSource = nil
                    self.tapRunLoop = nil
                    self.tapThread = nil
                    self.tapExitGroup = nil
                    self.tapBox = nil
                }
            }
        }
        stateLock.withLock {
            tapThread = thread
            tapExitGroup = exitGroup
        }
        thread.qualityOfService = .userInteractive
        thread.start()

        guard ready.wait(timeout: .now() + 2) == .success else {
            teardownTapLocked()
            return false
        }
        return active
    }

    private func teardownTapLocked() {
        let state = stateLock.withLock { () -> (tap: CFMachPort?, source: CFRunLoopSource?, runLoop: CFRunLoop?, thread: Thread?, group: DispatchGroup?, box: ShelfPinchTapBox?) in
            generation &+= 1
            let state = (tap, runLoopSource, tapRunLoop, tapThread, tapExitGroup, tapBox)
            tap = nil
            runLoopSource = nil
            tapRunLoop = nil
            tapThread = nil
            tapExitGroup = nil
            tapBox = nil
            decoder = nil
            return state
        }
        state.box?.clear()
        if let tap = state.tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source = state.source, let runLoop = state.runLoop {
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
        }
        if let runLoop = state.runLoop { CFRunLoopStop(runLoop) }
        if let group = state.group, state.thread !== Thread.current {
            _ = group.wait(timeout: .now() + 0.05)
        }
    }

    private func resetInterruptedSession(expectedGeneration: UInt? = nil) -> [(ShelfPinchCapture.Decision, UInt)] {
        let snap = source.snapshot()
        let tokens = stateLock.withLock { () -> (stale: Bool, activeCapture: UInt?, raw: UInt?) in
            if let expectedGeneration, generation != expectedGeneration {
                return (true, nil, nil)
            }
            let activeCaptureToken = capture.active ? (ownedToken ?? captureToken) : nil
            let rawToken = snap.direction != nil ? snap.token : nil
            capture.abandon()
            prefix = []
            captureToken = nil
            ownedToken = nil
            sessionCaptureAllowed = true
            return (false, activeCaptureToken, rawToken)
        }
        guard !tokens.stale else { return [] }
        if snap.token != 0 { source.cancelSession(snap.token) }
        var notifications: [(ShelfPinchCapture.Decision, UInt)] = []
        if let activeCaptureToken = tokens.activeCapture {
            notifications.append((.pass, activeCaptureToken))
        }
        if let rawToken = tokens.raw, rawToken != tokens.activeCapture {
            notifications.append((.pass, rawToken))
        }
        return notifications
    }

    func recover() -> Bool {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        if active { return true }
        let notifications = resetInterruptedSession()
        deliverDecisions(notifications, expectedGeneration: stateLock.withLock { generation })
        return reenableOrRecreateLocked()
    }

    private func reenableOrRecreateLocked() -> Bool {
        let enabled = stateLock.withLock { () -> Bool in
            guard let tap else { return false }
            if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
            return CGEvent.tapIsEnabled(tap: tap)
        }
        if enabled { return true }
        teardownTapLocked()
        return startLocked()
    }

    func stop() {
        lifecycleLock.lock()
        stopLocked()
        lifecycleLock.unlock()
    }

    private func stopLocked() {
        teardownTapLocked()
        stateLock.withLock {
            capture.abandon()
            prefix = []
            captureToken = nil
            ownedToken = nil
            sessionCaptureAllowed = true
            panelActive = false
            outwardSuppressUntil = 0
        }
    }

    func invalidateSession() {
        source.invalidateSession()
    }

    func receive(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout {
            let (eventGeneration, pendingPrefix) = stateLock.withLock { () -> (UInt, [CGEvent]) in
                guard capture.decision == .pending else { return (generation, []) }
                let copy = prefix
                prefix = []
                return (generation, copy)
            }
            for item in pendingPrefix { item.tapPostEvent(proxy) }
            let notifications = resetInterruptedSession(expectedGeneration: eventGeneration)
            deliverDecisions(notifications, expectedGeneration: eventGeneration)

            let reenabled = stateLock.withLock { () -> Bool in
                guard generation == eventGeneration, let tap else { return false }
                CGEvent.tapEnable(tap: tap, enable: true)
                return CGEvent.tapIsEnabled(tap: tap)
            }
            if !reenabled {
                if Thread.isMainThread {
                    let recovered = lifecycleLock.withLock { () -> Bool in
                        guard stateLock.withLock({ self.generation == eventGeneration }) else { return true }
                        return reenableOrRecreateLocked()
                    }
                    if !recovered {
                        stop()
                        deliverFailed(expectedGeneration: nil)
                    }
                } else {
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        let outcome: (stale: Bool, recovered: Bool) = self.lifecycleLock.withLock {
                            guard self.stateLock.withLock({ self.generation == eventGeneration }) else { return (true, true) }
                            if self.reenableOrRecreateLocked() { return (false, true) }
                            self.stopLocked()
                            return (false, false)
                        }
                        if !outcome.stale, !outcome.recovered {
                            self.deliverFailed(expectedGeneration: nil)
                        }
                    }
                }
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .tapDisabledByUserInput {
            let (eventGeneration, pendingPrefix) = stateLock.withLock { () -> (UInt, [CGEvent]) in
                guard capture.decision == .pending else { return (generation, []) }
                let copy = prefix
                prefix = []
                return (generation, copy)
            }
            for item in pendingPrefix { item.tapPostEvent(proxy) }
            let notifications = resetInterruptedSession(expectedGeneration: eventGeneration)
            deliverDecisions(notifications, expectedGeneration: eventGeneration)
            if Thread.isMainThread {
                stop()
                deliverFailed(expectedGeneration: nil)
            } else {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let shouldFail = self.lifecycleLock.withLock { () -> Bool in
                        guard self.stateLock.withLock({ self.generation == eventGeneration }) else { return false }
                        self.stopLocked()
                        return true
                    }
                    if shouldFail { self.deliverFailed(expectedGeneration: nil) }
                }
            }
            return Unmanaged.passUnretained(event)
        }

        let (currentDecoder, eventGeneration) = stateLock.withLock { (decoder, generation) }
        guard let gesture = currentDecoder?.decode(event) else { return Unmanaged.passUnretained(event) }

        if gesture.motion == .horizontal || gesture.motion == .vertical {
            if gesture.phase & 1 != 0 {
                let notifications = resetInterruptedSession(expectedGeneration: eventGeneration)
                deliverDecisions(notifications, expectedGeneration: eventGeneration)
            }
            return Unmanaged.passUnretained(event)
        }

        let ended = gesture.phase & (4 | 8) != 0
        let shouldCheckNewSession = stateLock.withLock { () -> Bool? in
            // Ignore an orphan terminal packet: it must not cancel a later raw session.
            guard generation == eventGeneration else { return nil }
            if ended && !capture.active { return nil }
            return (gesture.phase & 1 != 0) || !capture.active
        }
        guard let likelyNewSession = shouldCheckNewSession else {
            return Unmanaged.passUnretained(event)
        }

        let probedCaptureAllowed = likelyNewSession ? (desktopAllowsInterception() && source.deviceCount > 0) : true
        let snapshot = source.snapshot()
        let now = ProcessInfo.processInfo.systemUptime

        enum Action {
            case stale
            case consume
            case passThrough(replay: [CGEvent], notifyToken: UInt?, finishToken: UInt?)
            case own(token: UInt?, finish: Bool)
        }

        let action: Action = stateLock.withLock {
            guard generation == eventGeneration else { return .stale }
            let newSession = (gesture.phase & 1 != 0) || !capture.active
            let wasPending = capture.decision == .pending
            if newSession {
                captureToken = snapshot.token
                ownedToken = nil
                sessionCaptureAllowed = probedCaptureAllowed
            }
            let panelInterceptsOutward = panelActive || now < outwardSuppressUntil
            let decision = capture.receiveScale(
                phase: gesture.phase,
                progress: gesture.progress,
                time: now,
                desktopAllowsInterception: sessionCaptureAllowed,
                panelInterceptsOutward: panelInterceptsOutward,
                fallbackDirection: snapshot.direction
            )
            switch decision {
            case .pending:
                if prefix.count < 64, let copy = event.copy() {
                    prefix.append(copy)
                    return .consume
                }
                let replay = prefix
                prefix = []
                let token = captureToken ?? snapshot.token
                capture.abandon()
                return .passThrough(replay: replay, notifyToken: token, finishToken: nil)
            case .own:
                if ownedToken == nil {
                    ownedToken = snapshot.token
                    captureToken = snapshot.token
                }
                prefix = []
                if ended, capture.direction == .outward {
                    outwardSuppressUntil = max(outwardSuppressUntil, now + Self.outwardSuppressionCooldown)
                }
                return .own(token: ownedToken, finish: ended)
            case .pass:
                let replay = prefix
                prefix = []
                let notifyToken: UInt?
                if newSession || wasPending {
                    notifyToken = (!ended && snapshot.direction != nil) ? snapshot.token : (captureToken ?? snapshot.token)
                } else {
                    notifyToken = nil
                }
                let finishToken = ended ? captureToken : nil
                return .passThrough(replay: replay, notifyToken: notifyToken, finishToken: finishToken)
            }
        }

        switch action {
        case .stale:
            return Unmanaged.passUnretained(event)
        case .consume:
            return nil
        case .own(let token, let finish):
            if let token {
                deliverDecisions([(.own, token)], expectedGeneration: eventGeneration)
                if finish, stateLock.withLock({ generation == eventGeneration }) { source.finishCapture(token) }
            }
            return nil
        case .passThrough(let replay, let notifyToken, let finishToken):
            for item in replay { item.tapPostEvent(proxy) }
            let stillCurrent = stateLock.withLock { generation == eventGeneration }
            if let notifyToken {
                deliverDecisions([(.pass, notifyToken)], expectedGeneration: eventGeneration)
                if stillCurrent { source.cancelSession(notifyToken) }
            }
            if stillCurrent, let finishToken {
                source.finishCapture(finishToken)
            }
            return Unmanaged.passUnretained(event)
        }
    }

    private func deliverDecisions(_ items: [(ShelfPinchCapture.Decision, UInt)], expectedGeneration: UInt) {
        guard !items.isEmpty else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                for (decision, token) in items {
                    decisionChanged?(decision, token)
                }
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.stateLock.withLock({ self.generation == expectedGeneration }) else { return }
                MainActor.assumeIsolated {
                    for (decision, token) in items {
                        self.decisionChanged?(decision, token)
                    }
                }
            }
        }
    }

    private func deliverFailed(expectedGeneration: UInt?) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { failed?() }
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let expectedGeneration, !self.stateLock.withLock({ self.generation == expectedGeneration }) { return }
                MainActor.assumeIsolated { self.failed?() }
            }
        }
    }

    deinit {
        stop()
    }
}
