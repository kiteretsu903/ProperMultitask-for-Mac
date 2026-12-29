import AppKit
import TaskbarCore

final class WorkAreaPermit: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
}

@MainActor final class WorkAreaController {
    private var pending: DispatchWorkItem?
    private var permit = WorkAreaPermit()
    private var attempts = WorkAreaAttempts()
    private var actions = WorkAreaActions()
    private var inFlight = Set<WindowIdentity>()
    private var expediteTokens: [WindowIdentity: UInt] = [:]
    private let expediteQueue = DispatchQueue(label: "app.propermultitask.work-area-expedite", qos: .userInteractive)
    private var draggedSincePress = false
    private var lastEnabled = false
    private var generation = 0
    private(set) var adjustmentCount = 0
    private(set) var lastAdjustment: [String: Any] = [:]
    var pausedCount: Int { attempts.paused.count }

    func cancel() {
        pending?.cancel(); pending = nil
        expediteTokens.removeAll()
        permit.cancel()
        permit = WorkAreaPermit()
    }
    func reset() {
        cancel()
        generation += 1
        inFlight.removeAll()
        attempts = WorkAreaAttempts()
        actions = WorkAreaActions()
        draggedSincePress = false
    }
    func stop() { reset() }
    func configure(enabled: Bool) {
        if enabled != lastEnabled { reset(); lastEnabled = enabled }
        else { cancel() }
    }

    @discardableResult func pointerChanged(down: Bool, dragged: Bool) -> Bool {
        guard lastEnabled else { return false }
        if down {
            cancel()
            if dragged { draggedSincePress = true }
        }
        let changed = actions.pointerChanged(down: down, dragged: draggedSincePress)
        guard !down else { return false }
        defer { draggedSincePress = false }
        // A drag can finish before its geometry notification arrives.
        return changed || draggedSincePress
    }

    func expediteNativeTile(
        target: WindowGestureTargeter.Target,
        initialFrame: CGRect?,
        controller c: TaskbarController,
        isCurrent: @escaping @Sendable () -> Bool
    ) {
        guard lastEnabled, isCurrent() else { return }
        guard c.service.onlyPID == nil || c.service.onlyPID == target.pid else { return }
        guard let identity = c.windows.first(where: { $0.identity.pid == target.pid && $0.identity.windowID == target.windowID })?.identity
                ?? ProcessLaunch.kernelTime(target.pid).map({ WindowIdentity(pid: target.pid, launched: $0, windowID: target.windowID) }) else {
            return
        }
        let nextToken = (expediteTokens[identity] ?? 0) &+ 1
        expediteTokens[identity] = nextToken
        let currentGeneration = generation
        let ticket = permit
        let startTime = ProcessInfo.processInfo.systemUptime
        let deadline = startTime + 0.65
        probeNativeTileSettlement(
            queue: expediteQueue,
            ticket: ticket,
            target: target,
            initialFrame: initialFrame,
            previousSample: nil,
            startedAt: startTime,
            deadline: deadline,
            delay: 0.035,
            isCurrent: isCurrent
        ) { [weak self, weak c] settledFrame in
            guard let self, let c,
                  self.lastEnabled,
                  self.generation == currentGeneration,
                  self.expediteTokens[identity] == nextToken,
                  !ticket.cancelled,
                  isCurrent(),
                  !c.trackingMenu,
                  NSEvent.pressedMouseButtons == 0 else { return }
            self.expediteTokens.removeValue(forKey: identity)
            self.applyExpeditedCorrection(identity: identity, frame: settledFrame, ticket: ticket, controller: c)
        }
    }

    nonisolated private func probeNativeTileSettlement(
        queue: DispatchQueue,
        ticket: WorkAreaPermit,
        target: WindowGestureTargeter.Target,
        initialFrame: CGRect?,
        previousSample: CGRect?,
        startedAt: TimeInterval,
        deadline: TimeInterval,
        delay: TimeInterval,
        isCurrent: @escaping @Sendable () -> Bool,
        onSettled: @escaping @MainActor (CGRect) -> Void
    ) {
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !ticket.cancelled, isCurrent() else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now <= deadline,
                  !CGEventSource.buttonState(.combinedSessionState, button: .left),
                  !CGEventSource.buttonState(.combinedSessionState, button: .right) else { return }

            AXUIElementSetMessagingTimeout(target.window, 0.08)
            guard let frame = AX.frame(target.window) else { return }
            let movedFromInitial = initialFrame.map { !Geometry.approximatelyEqual(frame, $0, tolerance: 1) } ?? true
            let stabilized = previousSample.map { Geometry.approximatelyEqual(frame, $0, tolerance: 0.5) } ?? false

            if stabilized && (movedFromInitial || now - startedAt >= 0.22) {
                DispatchQueue.main.async {
                    onSettled(frame)
                }
                return
            }

            self.probeNativeTileSettlement(
                queue: queue,
                ticket: ticket,
                target: target,
                initialFrame: initialFrame,
                previousSample: frame,
                startedAt: startedAt,
                deadline: deadline,
                delay: 0.035,
                isCurrent: isCurrent,
                onSettled: onSettled
            )
        }
    }

    private func applyExpeditedCorrection(
        identity: WindowIdentity,
        frame: CGRect,
        ticket: WorkAreaPermit,
        controller c: TaskbarController
    ) {
        guard !inFlight.contains(identity),
              let owner = Geometry.owner(of: frame, displays: c.displays.map(\.geometry)),
              let display = c.displays.first(where: { $0.geometry.id == owner.id }),
              !c.fullscreenHiddenDisplays.contains(owner.id),
              let space = c.activeSpace(for: display) else { return }
        if let tracked = c.windows.first(where: { $0.identity == identity }) {
            guard tracked.standardWindow, tracked.nativeFullscreen == false,
                  tracked.customFullscreenStructure == false, !tracked.minimized, !tracked.appHidden else { return }
        }
        let visible = Geometry.appKitRect(display.screen.visibleFrame, primaryHeight: DisplayState.primaryHeight)
        guard WorkAreaAction.resemblesTile(frame, visible: visible) else { return }
        let area = WorkArea.available(display: owner.frame, systemVisible: visible, barHeight: c.settings.barStyle.metrics.barHeight)
        let now = ProcessInfo.processInfo.systemUptime
        guard let targetRect = WorkArea.correction(frame: frame, display: owner.frame, available: area),
              attempts.begin(identity, expected: frame, target: targetRect, now: now) else { return }
        dispatchClearWorkArea(
            identity: identity,
            expected: frame,
            target: targetRect,
            displayUUID: display.uuid,
            displayID: owner.id,
            space: space,
            ticket: ticket,
            controller: c
        )
    }

    func schedule(_ controller: TaskbarController, freshWindows: [TrackedWindow]) {
        guard lastEnabled else { cancel(); return }
        let now = ProcessInfo.processInfo.systemUptime
        let ids = Set(controller.windows.map(\.identity))
        attempts.retain(ids); actions.retain(ids, now: now); inFlight.formIntersection(ids)
        expediteTokens = expediteTokens.filter { ids.contains($0.key) || ProcessLaunch.kernelTime($0.key.pid) == $0.key.launched }
        actions.pointerChanged(down: NSEvent.pressedMouseButtons != 0, dragged: draggedSincePress)
        for w in freshWindows {
            guard let owner = Geometry.owner(of: w.frame,displays: controller.displays.map(\.geometry)),
                  let display = controller.displays.first(where: { $0.geometry.id == owner.id }) else { continue }
            let visible = Geometry.appKitRect(display.screen.visibleFrame,primaryHeight: DisplayState.primaryHeight)
            attempts.observeFrame(w.identity, frame: w.frame, visible: visible)
            actions.observe(w.identity, frame: w.frame, visible: visible, now: now)
        }
        armPending(controller, now: now)
    }

    private func armPending(_ c: TaskbarController, now: TimeInterval, futureOnly: Bool = false) {
        pending?.cancel(); pending = nil
        guard lastEnabled, let readyAt = actions.nextReadyAt(now: now, futureOnly: futureOnly, excluding: inFlight) else { return }
        let work = DispatchWorkItem { [weak self, weak c] in
            guard let self, let c else { return }
            self.pending = nil
            self.apply(c)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, readyAt - now), execute: work)
    }

    private func apply(_ c: TaskbarController) {
        guard lastEnabled, !c.trackingMenu, NSEvent.pressedMouseButtons == 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let ticket = permit
        for w in c.windows {
            guard !inFlight.contains(w.identity),
                  actions.shouldCorrect(w.identity,frame: w.frame,now: now) else { continue }
            guard w.standardWindow, w.nativeFullscreen == false,
                  w.customFullscreenStructure == false, !w.minimized, !w.appHidden,
                  let owner = Geometry.owner(of: w.frame,displays: c.displays.map(\.geometry)),
                  let display = c.displays.first(where: { $0.geometry.id == owner.id }),
                  !c.fullscreenHiddenDisplays.contains(owner.id),
                  let space = c.activeSpace(for: display), w.spaces.contains(space) else {
                actions.consume(w.identity)
                continue
            }
            let visible = Geometry.appKitRect(display.screen.visibleFrame,primaryHeight: DisplayState.primaryHeight)
            let area = WorkArea.available(display: owner.frame,systemVisible: visible,
                                          barHeight: c.settings.barStyle.metrics.barHeight)
            guard let target = WorkArea.correction(frame: w.frame,display: owner.frame,available: area),
                  attempts.begin(w.identity, expected: w.frame, target: target, now: now) else {
                actions.consume(w.identity)
                continue
            }
            dispatchClearWorkArea(
                identity: w.identity,
                expected: w.frame,
                target: target,
                displayUUID: display.uuid,
                displayID: owner.id,
                space: space,
                ticket: ticket,
                controller: c
            )
        }
        armPending(c, now: ProcessInfo.processInfo.systemUptime, futureOnly: true)
        c.writeStatus(); c.settingsWindow?.updateStatus()
    }

    private func dispatchClearWorkArea(
        identity: WindowIdentity,
        expected: CGRect,
        target: CGRect,
        displayUUID: String,
        displayID: UInt32,
        space: UInt64,
        ticket: WorkAreaPermit,
        controller c: TaskbarController
    ) {
        let currentGeneration = generation
        inFlight.insert(identity)
        c.service.clearWorkArea(identity, expected: expected, target: target, displayUUID: displayUUID,
                                mainDisplay: displayID == CGMainDisplayID(), activeSpace: space, permit: ticket) { [weak self, weak c] result in
            guard let self, let c, currentGeneration == self.generation else { return }
            self.inFlight.remove(identity)
            if result == true {
                self.actions.recordApplied(identity, frame: target)
                self.adjustmentCount += 1
            } else {
                self.actions.completeCorrection(identity, expected: expected, result: result)
            }
            self.lastAdjustment = ["windowID":identity.windowID,"expected":NSStringFromRect(expected),
                "target":NSStringFromRect(target),"result":result.map { $0 ? "applied" : "refused" } ?? "stale"]
            if result == false { self.attempts.rejected(identity) }
            if result == nil { self.attempts.abandoned(identity) }
            c.writeStatus(); c.settingsWindow?.updateStatus()
            if result != nil { c.scheduleRefresh() }
            self.armPending(c, now: ProcessInfo.processInfo.systemUptime, futureOnly: true)
        }
    }
}
