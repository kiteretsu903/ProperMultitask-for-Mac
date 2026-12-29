import CoreGraphics
import Foundation
import TaskbarCore

final class QuartzScrollEventTap: @unchecked Sendable {
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var runLoop: CFRunLoop?
    private var filter: (@Sendable (WindowScrollStreamPhase) -> Bool)?
    private var disabledCallback: (@Sendable () -> Void)?
    private var unexpectedStopCallback: (@Sendable () -> Void)?
    private var generation: UInt = 0

    var onDisabled: (@Sendable () -> Void)? {
        get { lock.withLock { disabledCallback } }
        set { lock.withLock { disabledCallback = newValue } }
    }

    var onUnexpectedStop: (@Sendable () -> Void)? {
        get { lock.withLock { unexpectedStopCallback } }
        set { lock.withLock { unexpectedStopCallback = newValue } }
    }

    var isEnabled: Bool {
        lock.withLock {
            guard let tap else { return false }
            return CGEvent.tapIsEnabled(tap: tap)
        }
    }

    deinit { stop() }

    func start(filter: @escaping @Sendable (WindowScrollStreamPhase) -> Bool) -> Bool {
        lock.lock()
        if let tap {
            self.filter = filter
            let enabled = CGEvent.tapIsEnabled(tap: tap)
            lock.unlock()
            return enabled
        }
        generation &+= 1
        let startGeneration = generation
        self.filter = filter
        lock.unlock()

        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            guard let self else {
                ready.signal()
                return
            }
            Thread.current.name = "app.propermultitask.window-scroll-tap"
            let mask = CGEventMask(1) << CGEventType.scrollWheel.rawValue
            guard let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: quartzScrollTapCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
                ready.signal()
                return
            }
            let runLoop = CFRunLoopGetCurrent()

            self.lock.lock()
            guard self.generation == startGeneration, self.tap == nil else {
                self.lock.unlock()
                ready.signal()
                return
            }
            CFRunLoopAddSource(runLoop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            self.tap = tap
            self.source = source
            self.runLoop = runLoop
            self.lock.unlock()

            ready.signal()
            CFRunLoopRun()

            CGEvent.tapEnable(tap: tap, enable: false)
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
            let callback: (@Sendable () -> Void)? = self.lock.withLock {
                guard self.generation == startGeneration else { return nil }
                self.tap = nil
                self.source = nil
                self.runLoop = nil
                self.filter = nil
                return self.unexpectedStopCallback
            }
            callback?()
        }
        thread.qualityOfService = .userInteractive
        thread.start()

        guard ready.wait(timeout: .now() + 2) == .success else {
            cancelStart(generation: startGeneration)
            return false
        }
        return isEnabled
    }

    func reenable() -> Bool {
        lock.withLock {
            guard let tap else { return false }
            CGEvent.tapEnable(tap: tap, enable: true)
            return CGEvent.tapIsEnabled(tap: tap)
        }
    }

    func recreate(filter: @escaping @Sendable (WindowScrollStreamPhase) -> Bool) -> Bool {
        stop()
        return start(filter: filter)
    }

    func stop() {
        let state = lock.withLock { clearTapStateLocked() }
        tearDownTap(state.tap, source: state.source, runLoop: state.runLoop)
    }

    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let callback = lock.withLock { disabledCallback }
            callback?()
            return Unmanaged.passUnretained(event)
        }
        guard type == .scrollWheel else { return Unmanaged.passUnretained(event) }
        guard event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 else {
            return Unmanaged.passUnretained(event)
        }

        let phase = QuartzScrollPhaseDecoder.phase(
            scrollPhase: event.getIntegerValueField(.scrollWheelEventScrollPhase),
            momentumPhase: event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        )
        let currentFilter = lock.withLock { filter }
        return (currentFilter?(phase) ?? false) ? nil : Unmanaged.passUnretained(event)
    }

    private func cancelStart(generation startGeneration: UInt) {
        let state: (tap: CFMachPort?, source: CFRunLoopSource?, runLoop: CFRunLoop?)? = lock.withLock {
            guard generation == startGeneration else { return nil }
            return clearTapStateLocked()
        }
        if let state { tearDownTap(state.tap, source: state.source, runLoop: state.runLoop) }
    }

    private func clearTapStateLocked() -> (tap: CFMachPort?, source: CFRunLoopSource?, runLoop: CFRunLoop?) {
        generation &+= 1
        let state = (tap, source, runLoop)
        tap = nil
        source = nil
        runLoop = nil
        filter = nil
        return state
    }

    private func tearDownTap(_ tap: CFMachPort?, source: CFRunLoopSource?, runLoop: CFRunLoop?) {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source, let runLoop { CFRunLoopRemoveSource(runLoop, source, .commonModes) }
        if let runLoop { CFRunLoopStop(runLoop) }
    }
}

private let quartzScrollTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    return Unmanaged<QuartzScrollEventTap>.fromOpaque(userInfo).takeUnretainedValue()
        .handle(type: type, event: event)
}

final class WindowScrollCapture: @unchecked Sendable {
    private let lifecycleLock = NSLock()
    private let stateLock = NSLock()
    private let driver = QuartzScrollEventTap()
    private var gate = WindowScrollGate(outageActive: true)
    private var healthy = false
    private var accessibilityTrusted = false
    private var started = false
    private var healthChangeCallback: (@Sendable (Bool) -> Void)?

    var actionToken: UInt { stateLock.withLock { gate.revision } }
    var isHealthy: Bool { stateLock.withLock { healthy } }

    var onHealthChange: (@Sendable (Bool) -> Void)? {
        get { stateLock.withLock { healthChangeCallback } }
        set { stateLock.withLock { healthChangeCallback = newValue } }
    }

    init() {
        driver.onDisabled = { [weak self] in self?.recoverAfterDisable() }
        driver.onUnexpectedStop = { [weak self] in self?.driverStoppedUnexpectedly() }
    }

    deinit {
        driver.onDisabled = nil
        driver.onUnexpectedStop = nil
        driver.stop()
    }

    func start(allowedFingerCounts: Set<Int>, accessibilityTrusted trusted: Bool) {
        let change: (callback: @Sendable (Bool) -> Void, value: Bool)? = lifecycleLock.withLock {
            stateLock.withLock {
                started = true
                accessibilityTrusted = trusted
                gate.setAllowedFingerCounts(allowedFingerCounts)
                gate.setEnabled(true)
            }
            let didStart = driver.start { [weak self] phase in
                self?.shouldSuppressScroll(phase: phase) ?? false
            }
            return transitionHealth(to: trusted && didStart && driver.isEnabled)
        }
        notify(change)
    }

    func stop() {
        let change: (callback: @Sendable (Bool) -> Void, value: Bool)? = lifecycleLock.withLock {
            stateLock.withLock {
                started = false
                gate.setEnabled(false)
            }
            let healthChange = transitionHealth(to: false)
            stateLock.withLock { gate.reset() }
            driver.stop()
            return healthChange
        }
        notify(change)
    }

    func recheck(accessibilityTrusted trusted: Bool) {
        let change: (callback: @Sendable (Bool) -> Void, value: Bool)? = lifecycleLock.withLock {
            let canRecover = stateLock.withLock { () -> Bool in
                accessibilityTrusted = trusted
                return trusted && started
            }
            guard canRecover else { return transitionHealth(to: false) }
            if driver.reenable() && driver.isEnabled {
                return transitionHealth(to: true)
            }
            let recreated = driver.recreate { [weak self] phase in
                self?.shouldSuppressScroll(phase: phase) ?? false
            }
            return transitionHealth(to: recreated && driver.isEnabled)
        }
        notify(change)
    }

    func observeContactCount(_ count: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        stateLock.withLock { gate.observeContactCount(count, now: now) }
    }

    func observeMotion(eligible: Bool, committed: Bool) {
        stateLock.withLock { gate.observeMotion(eligible: eligible, committed: committed) }
    }

    func contaminateSession() {
        stateLock.withLock { gate.contaminateSession() }
    }

    func authorizeAction() -> UInt? {
        stateLock.withLock {
            guard healthy, accessibilityTrusted, started, gate.canAuthorizeAction else { return nil }
            return gate.revision
        }
    }

    func commitAction(token: UInt) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        return stateLock.withLock {
            guard healthy, accessibilityTrusted, started else { return false }
            return gate.commitAction(revision: token, now: now)
        }
    }

    private func shouldSuppressScroll(phase: WindowScrollStreamPhase) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        return stateLock.withLock {
            guard healthy, accessibilityTrusted, started else { return false }
            return gate.shouldSuppressScroll(phase: phase, now: now)
        }
    }

    private func recoverAfterDisable() {
        var changes: [(callback: @Sendable (Bool) -> Void, value: Bool)] = []
        lifecycleLock.withLock {
            if let change = transitionHealth(to: false) { changes.append(change) }
            let canRecover = stateLock.withLock { accessibilityTrusted && started }
            if canRecover {
                let enabled = driver.reenable() && driver.isEnabled
                if let change = transitionHealth(to: enabled) { changes.append(change) }
            }
        }
        for change in changes { change.callback(change.value) }
    }

    private func driverStoppedUnexpectedly() {
        let change = lifecycleLock.withLock { transitionHealth(to: false) }
        notify(change)
    }

    private func notify(_ change: (callback: @Sendable (Bool) -> Void, value: Bool)?) {
        if let change { change.callback(change.value) }
    }

    private func transitionHealth(to value: Bool) -> (callback: @Sendable (Bool) -> Void, value: Bool)? {
        stateLock.withLock {
            gate.setOutage(!value)
            guard healthy != value else { return nil }
            healthy = value
            gate.bumpRevision()
            return healthChangeCallback.map { ($0, value) }
        }
    }
}
