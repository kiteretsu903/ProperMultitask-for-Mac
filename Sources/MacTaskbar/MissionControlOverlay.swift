import AppKit
import TaskbarCore

struct MissionControlTarget: Equatable {
    let identity: WindowIdentity
    let frame: CGRect

    // Both controls must fit on the short axis and clear each other on the long axis.
    private var scale: CGFloat {
        min(1, min(frame.width, frame.height) / 44, max(frame.width, frame.height) / 76)
    }

    var icon: CGRect {
        let s = scale
        return CGRect(x: frame.minX + 3*s, y: frame.maxY - 43*s, width: 40*s, height: 40*s)
    }

    var button: CGRect {
        let s = scale
        return CGRect(x: frame.maxX - 32*s, y: frame.minY + 4*s, width: 28*s, height: 28*s)
    }

    func stillMatches(_ targets: [Self], at release: CGPoint, blockers: [CGRect]) -> Bool {
        !blockers.contains { $0.contains(release) } && Self.hovered(in: targets, at: release) == self
    }

    static func hovered(in targets: [Self], at point: CGPoint) -> Self? {
        let hits = targets.filter { $0.frame.contains(point) }
        return hits.count == 1 ? hits.first : nil
    }
}

struct MissionControlLayout {
    var live: [UInt32: (pid_t, CGRect)] = [:]
    var destinations: [UInt32: CGRect] = [:]
    var unidentified: [CGRect] = []

    // Only a known absence or a readable, different identifier rules out a display.
    static func excludesDisplay(_ identifier: CFTypeRef?, error: AXError) -> Bool {
        switch error {
        case .attributeUnsupported, .noValue: return true
        case .success:
            guard let name = identifier as? String else { return false }
            return name != "mc.display"
        default: return false
        }
    }

    // AX includes other Spaces. Only a currently visible window of the same
    // process may use its destination before the live thumbnail arrives.
    func tile(for id: WindowIdentity) -> MissionControlTarget? {
        guard let (pid, frame) = live[id.windowID], pid == id.pid,
              let destination = destinations[id.windowID] ?? unidentified.first(where: {
                  Geometry.approximatelyEqual(frame, $0)
              }) else { return nil }
        return MissionControlTarget(identity: id, frame: destination)
    }

    func canClose(_ tile: MissionControlTarget) -> Bool {
        guard let (pid, frame) = live[tile.identity.windowID] else { return false }
        return pid == tile.identity.pid && Geometry.approximatelyEqual(frame, tile.frame)
    }
}

@MainActor final class MissionControlOverlay {
    private unowned let controller: TaskbarController
    private var monitor: Task<Void, Never>?
    private var wake: AsyncStream<Void>.Continuation?
    private var hosts: [pid_t] = []
    private var panels: [NSPanel] = []
    private var tiles: [WindowIdentity: MissionControlTile] = [:]
    private var targets: [MissionControlTarget] = []
    private var blockers: [CGRect] = []
    private var tap: CFMachPort?
    private var hovered: MissionControlTarget?
    private var pressed: (target: MissionControlTarget, allowed: Bool)?
    private var closing: Set<WindowIdentity> = []
    private var releases: [(target: MissionControlTarget, point: CGPoint)] = []

    init(controller: TaskbarController) { self.controller = controller }

    func refreshHosts() {
        let previous = hosts
        hosts = ["com.apple.WindowManager", "com.apple.dock"].compactMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).first?.processIdentifier
        }
        if previous != hosts { wake?.yield(()) }
    }

    func configure(enabled: Bool) {
        guard enabled != (monitor != nil) else { return }
        if !enabled {
            monitor?.cancel()
            monitor = nil
            if wake != nil { PrivateWindowAPI.shared.stopSpaceSignals() }
            wake?.finish()
            wake = nil
            clear(endSession: true)
            panels.removeAll()
            hosts.removeAll()
            return
        }
        refreshHosts()
        panels = NSScreen.screens.map { Self.panel(on: $0) }
        let (events, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        if let panel = panels.first, PrivateWindowAPI.shared.startSpaceSignals(windowNumber: panel.windowNumber, wake: signal) {
            wake = signal
        }
        monitor = Task(priority: .userInitiated) { [weak self] in
            var iterator = events.makeAsyncIterator()
            while !Task.isCancelled {
                // Only act on a snapshot taken after mouse-up, never on a replacement tile.
                guard let self else { return }
                let clicks = self.releases
                self.releases.removeAll()
                let layout = await Self.thumbnailFrames(hosts: self.hosts, previous: self.targets,
                                                        idle: self.wake == nil && self.tiles.isEmpty && self.tap == nil)
                guard !Task.isCancelled else { return }
                self.render(layout)
                for click in clicks {
                    guard let tap = self.tap, CGEvent.tapIsEnabled(tap: tap),
                          click.target.stillMatches(self.targets, at: click.point, blockers: self.blockers) else { continue }
                    let id = click.target.identity
                    // Discard another release that arrived during validation. Keep
                    // swallowing this button's clicks until AX completes the action.
                    self.releases.removeAll { $0.target.identity == id }
                    if self.pressed?.target.identity == id { self.pressed?.allowed = false }
                    self.closing.insert(id)
                    if self.hovered == click.target { self.tiles[id]?.showButton(false) }
                    self.controller.service.action(id, "close") { [weak self, controller = self.controller] ok in
                        self?.closing.remove(id)
                        if !ok { NSSound.beep() }
                        controller.scheduleRefresh(.init(.destroyed, pid: id.pid))
                    }
                }
                if layout?.live.isEmpty == true {
                    if self.wake != nil { _ = await iterator.next() }
                    continue
                }
                // A Space signal alone doesn't cover a thumbnail reflow.
                if !self.releases.isEmpty { continue }
                let interval = self.tiles.isEmpty ? 24 : 70
                try? await Task.sleep(for: .milliseconds(interval), tolerance: .milliseconds(2))
            }
        }
    }

    // During desktop idle, only watch for changes to the top-level AX children.
    // Recheck identifiers periodically in case a host reuses a child in place.
    private nonisolated static func waitForChange(_ roots: [(AXUIElement, [AXUIElement])]) async {
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(24), tolerance: .milliseconds(2))
            guard !Task.isCancelled else { return }
            for (root, children) in roots {
                if children.isEmpty {
                    var count = 0
                    guard AXUIElementGetAttributeValueCount(root, kAXChildrenAttribute as CFString, &count) == .success,
                          count == 0 else { return }
                } else if AX.value(root, kAXChildrenAttribute) as? [AXUIElement] != children {
                    return
                }
            }
        }
    }

    // A failed AX read is not evidence of an exit. Keep a user-disabled tap
    // disabled until the host actually reports that Mission Control is gone.
    private nonisolated static func thumbnailFrames(hosts: [pid_t], previous: [MissionControlTarget],
                                                   idle: Bool) async -> MissionControlLayout? {
        var roots: [(AXUIElement, [AXUIElement])] = []
        var buttons: [AXUIElement] = []
        var confirmedExit = !hosts.isEmpty
        for pid in hosts {
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, AX.earlyMessagingTimeout)
            guard let children = AX.value(root, kAXChildrenAttribute) as? [AXUIElement] else {
                confirmedExit = false
                continue
            }
            if idle { roots.append((root, children)) }
            for child in children {
                AXUIElementSetMessagingTimeout(child, AX.earlyMessagingTimeout)
                let (identifier, error) = AX.valueWithError(child, kAXIdentifierAttribute)
                if MissionControlLayout.excludesDisplay(identifier, error: error) { continue }
                confirmedExit = false
                guard identifier as? String == "mc.display" else { continue }
                guard let items = AX.value(child, kAXChildrenAttribute) as? [AXUIElement] else { continue }
                // App Exposé also presents window tiles, but has no Spaces strip.
                guard let strip = items.lastIndex(where: { item in
                    AXUIElementSetMessagingTimeout(item, AX.earlyMessagingTimeout)
                    return AX.value(item, kAXIdentifierAttribute) as? String == "mc.spaces"
                }) else { continue }
                for index in items.indices where index != strip { buttons.append(items[index]) }
            }
            if !buttons.isEmpty { break }
        }
        var layout = MissionControlLayout()
        guard !buttons.isEmpty else {
            guard confirmedExit else { return nil }
            if idle { await waitForChange(roots) }
            return layout
        }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [NSDictionary] else { return nil }
        for entry in list {
            guard entry[kCGWindowLayer as String] as? Int == 0,
                  (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue != 0,
                  let id = entry[kCGWindowNumber as String] as? UInt32,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  !hosts.contains(pid),
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  !frame.isEmpty, frame.width.isFinite, frame.height.isFinite,
                  frame.origin.x.isFinite, frame.origin.y.isFinite else { continue }
            layout.live[id] = (pid, frame)
        }
        guard !layout.live.isEmpty else { return nil }
        if layout.live.count == previous.count && previous.allSatisfy(layout.canClose) {
            for target in previous { layout.destinations[target.identity.windowID] = target.frame }
            return layout
        }
        // WindowManager exposes the original CGWindowID as "wid". Read it and
        // the final rectangle together, including during an interactive gesture.
        let attributes = ["wid", "AXFrame"] as CFArray
        for item in buttons {
            AXUIElementSetMessagingTimeout(item, AX.earlyMessagingTimeout)
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(item, attributes, [], &values) == .success,
                  let pair = values as? [AnyObject], pair.count == 2 else { continue }
            let id = pair[0] as? UInt32
            if let id, layout.live[id] == nil { continue }
            var frame = CGRect.zero
            if CFGetTypeID(pair[1]) == AXValueGetTypeID(), AXValueGetValue(pair[1] as! AXValue, .cgRect, &frame) {
                guard !frame.isEmpty, frame.origin.x.isFinite, frame.origin.y.isFinite,
                      frame.width.isFinite, frame.height.isFinite else { continue }
            } else {
                guard let rect = AX.frame(item), !rect.isEmpty else { continue }
                frame = rect
            }
            if let id { layout.destinations[id] = frame.integral }
            else { layout.unidentified.append(frame.integral) }
        }
        return layout
    }

    private func render(_ layout: MissionControlLayout?) {
        guard let layout, !layout.live.isEmpty, let height = NSScreen.screens.first?.frame.height else {
            if !tiles.isEmpty || tap != nil { clear(endSession: layout != nil) }
            return
        }
        let screens = NSScreen.screens
        if panels.map(\.frame) != screens.map(\.frame) {
            for panel in panels { panel.orderOut(nil) }
            panels = screens.map { Self.panel(on: $0) }
            if let wake, let panel = panels.first {
                PrivateWindowAPI.shared.stopSpaceSignals()
                if !PrivateWindowAPI.shared.startSpaceSignals(windowNumber: panel.windowNumber, wake: wake) {
                    self.wake = nil
                }
            }
        }
        var unmatched = layout.live
        var visible: [WindowIdentity: MissionControlTile] = [:]
        targets.removeAll(keepingCapacity: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for window in controller.windows {
            let id = window.identity
            guard !window.minimized, !window.appHidden, let target = layout.tile(for: id) else { continue }
            let rect = Geometry.appKitRect(target.frame, primaryHeight: height)
            guard let panel = panels.first(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }),
                  let root = panel.contentView?.layer else { continue }
            if layout.canClose(target) {
                targets.append(target)
                unmatched.removeValue(forKey: id.windowID)
            }
            if let tile = tiles[id], tile.target == target, tile.layer.superlayer === root {
                visible[id] = tile
            } else {
                let image = controller.appIcons[TaskbarAppIdentity(id)] ?? TaskbarIconCache.fallbackApplicationIcon
                let tile = MissionControlTile(target, image: image, scale: panel.backingScaleFactor)
                tile.layer.frame = rect.offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY)
                root.addSublayer(tile.layer)
                visible[id] = tile
            }
        }
        for (id, tile) in tiles where visible[id] !== tile { tile.layer.removeFromSuperlayer() }
        for panel in panels {
            let show = panel.contentView?.layer?.sublayers?.isEmpty == false
            if show && !panel.isVisible { panel.orderFrontRegardless() }
            if !show && panel.isVisible { panel.orderOut(nil) }
        }
        CATransaction.commit()
        tiles = visible
        blockers = unmatched.values.map { $0.1 }
        if tap == nil && !targets.isEmpty { installTap() }
        let mouse = NSEvent.mouseLocation
        updateHover(at: CGPoint(x: mouse.x, y: height - mouse.y))
    }

    private func updateHover(at point: CGPoint) {
        let next: MissionControlTarget?
        if let tap, CGEvent.tapIsEnabled(tap: tap), !blockers.contains(where: { $0.contains(point) }) {
            next = MissionControlTarget.hovered(in: targets, at: point)
        } else {
            next = nil
        }
        if let hovered, hovered.identity != next?.identity { tiles[hovered.identity]?.showButton(false) }
        hovered = next
        if let next, !closing.contains(next.identity) {
            tiles[next.identity]?.showButton(true, highlighted: next.button.contains(point))
        }
    }

    private func installTap() {
        let mask = [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { _, type, event, context in
                MainActor.assumeIsolated {
                    let overlay = Unmanaged<MissionControlOverlay>.fromOpaque(context!).takeUnretainedValue()
                    return overlay.consume(type, event.location) ? nil : Unmanaged.passUnretained(event)
                }
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
    }

    private func consume(_ type: CGEventType, _ point: CGPoint) -> Bool {
        if type == .mouseMoved {
            updateHover(at: point)
            return false
        }
        if type == .leftMouseDown {
            pressed = hovered.flatMap { $0.button.contains(point) ? ($0, !closing.contains($0.identity)) : nil }
            return pressed != nil
        }
        defer { pressed = nil }
        guard type == .leftMouseUp else {
            releases.removeAll()
            if type == .tapDisabledByTimeout, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            if let hovered { tiles[hovered.identity]?.showButton(false) }
            hovered = nil
            return false
        }
        guard let pressed else { return false }
        let target = pressed.target
        if pressed.allowed, !closing.contains(target.identity), target == hovered, target.button.contains(point) {
            // Coalesce a double-click, but preserve every distinct window.
            releases.removeAll { $0.target.identity == target.identity }
            releases.append((target, point))
        }
        return true
    }

    private func clear(endSession: Bool) {
        if let tap, endSession || CGEvent.tapIsEnabled(tap: tap) {
            CFMachPortInvalidate(tap)
            self.tap = nil
        }
        pressed = nil
        releases.removeAll()
        hovered = nil
        targets.removeAll()
        blockers.removeAll()
        for panel in panels where panel.isVisible { panel.orderOut(nil) }
        for tile in tiles.values { tile.layer.removeFromSuperlayer() }
        tiles.removeAll()
    }

    // Allocate one surface per display before entry. Only the tile layers change
    // when Mission Control lays out or rearranges its thumbnails.
    private static func panel(on screen: NSScreen) -> NSPanel {
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .init(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 1)
        panel.collectionBehavior = [.stationary, .canJoinAllSpaces, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.contentView!.layer = CALayer()
        panel.contentView!.wantsLayer = true
        return panel
    }
}

@MainActor private final class MissionControlTile {
    let layer = CALayer()
    private let appIcon = CALayer()
    private let button = CALayer()
    private let cross = CAShapeLayer()
    let target: MissionControlTarget

    init(_ target: MissionControlTarget, image: NSImage, scale: CGFloat) {
        self.target = target
        // Reuse the prepared bitmap instead of having AppKit redraw every
        // NSImage at commit time, including duplicates for the same app.
        if let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            appIcon.contents = bitmap
        } else {
            appIcon.contents = image.layerContents(forContentsScale: image.recommendedLayerContentsScale(scale))
        }
        layer.addSublayer(appIcon)
        button.opacity = 0
        button.backgroundColor = NSColor.systemRed.cgColor
        cross.strokeColor = NSColor.white.cgColor
        cross.lineCap = .round
        cross.contentsScale = scale
        button.addSublayer(cross)
        layer.addSublayer(button)
        layoutControls()
    }

    private func layoutControls() {
        let r = target.frame
        appIcon.frame = CGRect(x: target.icon.minX - r.minX, y: r.maxY - target.icon.maxY, width: target.icon.width, height: target.icon.height)
        let size = target.button.width
        button.frame = CGRect(x: target.button.minX - r.minX, y: r.maxY - target.button.maxY, width: size, height: size)
        button.cornerRadius = size / 2
        let path = CGMutablePath()
        let a = size * 0.34, b = size - a
        path.move(to: CGPoint(x: a, y: a))
        path.addLine(to: CGPoint(x: b, y: b))
        path.move(to: CGPoint(x: a, y: b))
        path.addLine(to: CGPoint(x: b, y: a))
        cross.frame = button.bounds
        cross.path = path
        cross.lineWidth = size * 0.08
    }

    func showButton(_ show: Bool, highlighted: Bool = false) {
        let color = (highlighted ? NSColor(srgbRed: 0.82, green: 0.06, blue: 0.05, alpha: 1) : .systemRed).cgColor
        let opacity: Float = show ? 1 : 0
        guard button.opacity != opacity || button.backgroundColor != color else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        button.backgroundColor = color
        if button.opacity != opacity {
            fade(button, from: (button.presentation() ?? button).opacity, to: opacity, duration: show ? 0.07 : 0.09)
        }
        CATransaction.commit()
    }

    private func fade(_ layer: CALayer, from: Float, to: Float, duration: Double) {
        layer.opacity = to
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        ShelfMotionRate.configure(animation)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        layer.add(animation, forKey: "opacity")
    }
}
