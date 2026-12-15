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
    private var lastEnabled = false
    private var generation = 0
    private(set) var adjustmentCount = 0
    private(set) var lastAdjustment: [String: Any] = [:]
    var pausedCount: Int { attempts.paused.count }

    func cancel() {
        pending?.cancel(); pending = nil
        permit.cancel()
        permit = WorkAreaPermit()
    }
    func reset() {
        cancel()
        generation += 1
        inFlight.removeAll()
        attempts = WorkAreaAttempts()
        actions = WorkAreaActions()
    }
    func stop() { reset() }
    func configure(enabled: Bool) {
        if enabled != lastEnabled { reset(); lastEnabled = enabled }
        else { cancel() }
    }

    @discardableResult func pointerChanged(down: Bool) -> Bool {
        if down { cancel() }
        return actions.pointerChanged(down: down)
    }

    func schedule(_ controller: TaskbarController, freshWindows: [TrackedWindow]) {
        guard lastEnabled else { cancel(); return }
        let now = ProcessInfo.processInfo.systemUptime
        let ids = Set(controller.windows.map(\.identity))
        attempts.retain(ids); actions.retain(ids); inFlight.formIntersection(ids)
        actions.pointerChanged(down: NSEvent.pressedMouseButtons != 0)
        for w in freshWindows {
            attempts.observeFrame(w.identity, frame: w.frame)
            guard let owner = Geometry.owner(of: w.frame,displays: controller.displays.map(\.geometry)),
                  let display = controller.displays.first(where: { $0.geometry.id == owner.id }) else { continue }
            let visible = Geometry.appKitRect(display.screen.visibleFrame,primaryHeight: DisplayState.primaryHeight)
            actions.observe(w.identity, frame: w.frame, visible: visible, now: now)
        }
        armPending(controller, now: now)
    }

    private func armPending(_ c: TaskbarController, now: TimeInterval) {
        pending?.cancel(); pending = nil
        guard lastEnabled, let readyAt = actions.nextReadyAt(now: now) else { return }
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
        let currentGeneration = generation
        for w in c.windows {
            guard !inFlight.contains(w.identity),
                  actions.shouldCorrect(w.identity,frame: w.frame,now: now),
                  w.standardWindow, w.nativeFullscreen == false,
                  w.customFullscreenStructure == false, !w.minimized, !w.appHidden,
                  let owner = Geometry.owner(of: w.frame,displays: c.displays.map(\.geometry)),
                  let display = c.displays.first(where: { $0.geometry.id == owner.id }),
                  !c.fullscreenHiddenDisplays.contains(owner.id),
                  let space = c.activeSpace(for: display), w.spaces.contains(space) else { continue }
            let visible = Geometry.appKitRect(display.screen.visibleFrame,primaryHeight: DisplayState.primaryHeight)
            let area = WorkArea.available(display: owner.frame,systemVisible: visible,
                                          barHeight: c.settings.style.metrics.barHeight)
            guard let target = WorkArea.correction(frame: w.frame,display: owner.frame,available: area),
                  attempts.begin(w.identity, expected: w.frame, target: target, now: now) else { continue }
            inFlight.insert(w.identity)
            c.service.clearWorkArea(w.identity,expected: w.frame,target: target,displayUUID: display.uuid,
                                    mainDisplay: owner.id == CGMainDisplayID(),activeSpace: space,permit: ticket) { [weak self, weak c] result in
                guard let self, let c, currentGeneration == self.generation else { return }
                self.inFlight.remove(w.identity)
                if result == true {
                    self.actions.recordApplied(w.identity, frame: target)
                    self.adjustmentCount += 1
                } else {
                    self.actions.completeCorrection(w.identity, expected: w.frame, result: result)
                }
                self.lastAdjustment = ["windowID":w.identity.windowID,"expected":NSStringFromRect(w.frame),
                    "target":NSStringFromRect(target),"result":result.map { $0 ? "applied" : "refused" } ?? "stale"]
                if result == false { self.attempts.rejected(w.identity) }
                if result == nil { self.attempts.abandoned(w.identity) }
                c.writeStatus(); c.settingsWindow?.updateStatus()
                if result != nil || !ticket.cancelled { c.scheduleRefresh() }
                self.armPending(c, now: ProcessInfo.processInfo.systemUptime)
            }
        }
        armPending(c, now: ProcessInfo.processInfo.systemUptime)
        c.writeStatus(); c.settingsWindow?.updateStatus()
    }
}
