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
    private var lastEnabled = false
    private var generation = 0
    private var stopped = false
    private(set) var adjustmentCount = 0
    private(set) var lastAdjustment: [String: Any] = [:]
    var pausedCount: Int { attempts.paused.count }

    func cancel() {
        pending?.cancel(); pending = nil; permit.cancel()
    }
    func reset() { cancel(); generation += 1; attempts = WorkAreaAttempts(); actions = WorkAreaActions() }
    func stop() { stopped = true; reset() }
    func configure(enabled: Bool) {
        cancel()
        if enabled != lastEnabled { reset(); lastEnabled = enabled }
    }

    @discardableResult func pointerChanged(down: Bool) -> Bool {
        if down { cancel() }
        return actions.pointerChanged(down: down)
    }

    func schedule(_ controller: TaskbarController, freshWindows: [TrackedWindow]) {
        cancel()
        guard !stopped else { return }
        let enabled = controller.settings.keepTaskbarSpaceClear && !controller.settings.autoHideTaskbar
        configure(enabled: enabled)
        guard enabled else { return }
        let ids = Set(controller.windows.map(\.identity))
        attempts.retain(ids); actions.retain(ids)
        actions.pointerChanged(down: NSEvent.pressedMouseButtons != 0)
        for w in freshWindows {
            guard let owner = Geometry.owner(of: w.frame,displays: controller.displays.map(\.geometry)),
                  let display = controller.displays.first(where: { $0.geometry.id == owner.id }) else { continue }
            let visible = Geometry.appKitRect(display.screen.visibleFrame,primaryHeight: DisplayState.primaryHeight)
            actions.observe(w.identity,frame: w.frame,visible: visible,now: ProcessInfo.processInfo.systemUptime)
        }
        let work = DispatchWorkItem { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.apply(controller, windows: freshWindows)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now()+0.35, execute: work)
    }

    private func apply(_ c: TaskbarController, windows: [TrackedWindow]) {
        guard c.settings.keepTaskbarSpaceClear, !c.settings.autoHideTaskbar,
              !c.busy, !c.trackingMenu, NSEvent.pressedMouseButtons == 0 else { return }
        let ticket = WorkAreaPermit(); permit = ticket
        let currentGeneration = generation
        for w in windows {
            guard actions.shouldCorrect(w.identity,frame: w.frame,now: ProcessInfo.processInfo.systemUptime),
                  w.standardWindow, w.nativeFullscreen == false, !w.fullScreen,
                  w.customFullscreenStructure == false, !w.minimized, !w.appHidden,
                  c.parked[w.identity] == nil,
                  let owner = Geometry.owner(of: w.frame,displays: c.displays.map(\.geometry)),
                  let display = c.displays.first(where: { $0.geometry.id == owner.id }),
                  !c.fullscreenHiddenDisplays.contains(owner.id),
                  let space = c.activeSpace(for: display), w.spaces.contains(space) else { continue }
            let visible = Geometry.appKitRect(display.screen.visibleFrame,primaryHeight: DisplayState.primaryHeight)
            let area = WorkArea.available(display: owner.frame,systemVisible: visible,
                                          barHeight: c.settings.style.metrics.barHeight)
            guard let target = WorkArea.correction(frame: w.frame,display: owner.frame,available: area),
                  attempts.begin(w.identity,now: ProcessInfo.processInfo.systemUptime) else { continue }
            c.service.clearWorkArea(w.identity,expected: w.frame,target: target,displayUUID: display.uuid,
                                    mainDisplay: owner.id == CGMainDisplayID(),activeSpace: space,permit: ticket) { [weak self, weak c] result in
                guard let self, let c, currentGeneration == self.generation else { return }
                self.actions.completeCorrection(w.identity,expected: w.frame,result: result)
                self.lastAdjustment = ["windowID":w.identity.windowID,"expected":NSStringFromRect(w.frame),
                    "target":NSStringFromRect(target),"result":result.map { $0 ? "applied" : "refused" } ?? "stale"]
                if result == true { self.adjustmentCount += 1 }
                if result == false { self.attempts.rejected(w.identity) }
                if result == nil { self.attempts.abandoned(w.identity) }
                c.writeStatus(); c.settingsWindow?.updateStatus()
                if result != nil { c.scheduleRefresh() }
            }
        }
        c.writeStatus(); c.settingsWindow?.updateStatus()
    }
}
