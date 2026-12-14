import AppKit
import ApplicationServices
import Carbon

private let shelfHotKeySignature: UInt32 = 0x4d545350
private let shelfHotKeyHandler: EventHandlerUPP = { _, event, context in
    guard let event, let context else { return OSStatus(eventNotHandledErr) }
    var id = EventHotKeyID()
    guard GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),nil,MemoryLayout<EventHotKeyID>.size,nil,&id) == noErr,
          id.signature == shelfHotKeySignature, id.id == 1 else { return OSStatus(eventNotHandledErr) }
    return MainActor.assumeIsolated {
        Unmanaged<ShelfGlobalShortcut>.fromOpaque(context).takeUnretainedValue().receive(kind:GetEventKind(event))
        return noErr
    }
}

@MainActor final class ShelfGlobalShortcut {
    private enum DoubleTapState: Equatable {
        case idle
        case firstDown(at: TimeInterval)
        case firstUp(at: TimeInterval)
        case secondDown(at: TimeInterval)
    }
    private static let rightCommandKeyCode: UInt16 = 54
    private static let maxTapHold: TimeInterval = 0.35
    private static let maxDoubleTapGap: TimeInterval = 0.40
    private static let relevantModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift, .function]

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private let lease: ShelfSystemHotKeyLease
    private let allowSystemOverride: Bool
    private let permission: () -> Bool
    private let registerHotKey: (ShelfShortcut, UnsafeMutableRawPointer?) -> (OSStatus, (() -> Void)?)
    private var unregisterHotKey: (() -> Void)?
    private(set) var shortcut: ShelfShortcut?
    private(set) var activeMode: ShelfShortcutMode = .custom
    private(set) var awaitingPermission = false
    private(set) var status = "Off"
    private(set) var registered = false
    private var pressed = false
    private var recording = false
    private var paused = false
    private var doubleTapState: DoubleTapState = .idle
    var restorationRequired: Bool { !registered && !recording && !paused && lease.pending }
    var trigger: (() -> Void)?
    var changed: (() -> Void)?
    init(directory: URL, allowSystemOverride: Bool,
         control: any ShelfSystemHotKeyControlling = ShelfSystemHotKey.shared,
         permission: @escaping () -> Bool = { AXIsProcessTrusted() },
         registerHotKey: ((ShelfShortcut, UnsafeMutableRawPointer?) -> (OSStatus, (() -> Void)?))? = nil) {
        lease = .init(directory:directory,control:control); self.allowSystemOverride = allowSystemOverride
        self.permission = permission
        self.registerHotKey = registerHotKey ?? Self.registerCarbonHotKey
        if !lease.release() { status = "Restore the Launchpad shortcut first." }
    }
    private static func registerCarbonHotKey(_ value: ShelfShortcut, context: UnsafeMutableRawPointer?) -> (OSStatus, (() -> Void)?) {
        let types = [EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyReleased))]
        var handler: EventHandlerRef?
        var hotkey: EventHotKeyRef?
        var result = InstallEventHandler(GetApplicationEventTarget(),shelfHotKeyHandler,types.count,types,context,&handler)
        if result == noErr {
            result = RegisterEventHotKey(value.keyCode,value.carbonModifiers,.init(signature:shelfHotKeySignature,id:1),GetApplicationEventTarget(),UInt32(kEventHotKeyExclusive),&hotkey)
        }
        guard result == noErr else {
            if let hotkey { UnregisterEventHotKey(hotkey) }
            if let handler { RemoveEventHandler(handler) }
            return (result, nil)
        }
        return (noErr, {
            if let hotkey { UnregisterEventHotKey(hotkey) }
            if let handler { RemoveEventHandler(handler) }
        })
    }
    func configure(enabled: Bool, mode: ShelfShortcutMode = .custom, shortcut value: ShelfShortcut? = nil) {
        if enabled, registered, activeMode == mode, (mode == .doubleTapRightCommand || shortcut == value) { return }
        let keepOwnedLease = enabled && allowSystemOverride && mode == .custom && value.map { lease.reusable(for:$0,owner:getpid()) } == true
        paused = false
        recording = false
        unregister()
        if !keepOwnedLease {
            status = lease.release() ? "Off" : "Launchpad shortcut needs restoration."
        }
        guard enabled else { changed?(); return }
        guard !lease.pending || keepOwnedLease else { changed?(); return }
        if mode == .doubleTapRightCommand {
            guard permission() else {
                activeMode = .doubleTapRightCommand; shortcut = nil; registered = false; awaitingPermission = true
                status = "\(WindowControlPermission.name) permission required."
                changed?(); return
            }
            let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching:mask) { [weak self] event in
                MainActor.assumeIsolated { self?.handleDoubleTapEvent(event) }
            }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching:mask) { [weak self] event in
                MainActor.assumeIsolated { self?.handleDoubleTapEvent(event) }
                return event
            }
            guard globalMonitor != nil, localMonitor != nil else {
                stop(); status = "Shortcut monitor unavailable."; changed?(); return
            }
            activeMode = .doubleTapRightCommand; shortcut = nil; awaitingPermission = false; registered = true
            status = "Ready (Double-tap Right ⌘)"; changed?()
            return
        }
        guard let value else { status = "Choose a shortcut."; changed?(); return }
        do { try lease.acquire(value,allowed:allowSystemOverride) }
        catch { status = error.localizedDescription; changed?(); return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let (result, unregister) = registerHotKey(value,context)
        guard result == noErr else {
            stop(); status = "Shortcut unavailable (error \(result))."
            changed?(); return
        }
        unregisterHotKey = unregister
        activeMode = .custom; shortcut = value; awaitingPermission = false; registered = true; status = "Ready (\(value.title))"; changed?()
    }
    func receive(kind: UInt32) {
        guard registered, activeMode == .custom else { return }
        if kind == UInt32(kEventHotKeyReleased) { pressed = false }
        else if kind == UInt32(kEventHotKeyPressed), !pressed { pressed = true; trigger?() }
    }
    private func handleDoubleTapEvent(_ event: NSEvent) {
        let keyCode: UInt16
        switch event.type {
        case .flagsChanged, .keyDown:
            keyCode = event.keyCode
        default:
            keyCode = 0
        }
        handleDoubleTapInput(type:event.type,keyCode:keyCode,modifierFlags:event.modifierFlags,timestamp:event.timestamp)
    }
    func handleDoubleTapInput(type: NSEvent.EventType, keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags, timestamp: TimeInterval) {
        guard registered, activeMode == .doubleTapRightCommand else { return }
        switch type {
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown:
            doubleTapState = .idle
            return
        case .flagsChanged:
            break
        default:
            return
        }
        guard keyCode == Self.rightCommandKeyCode else { doubleTapState = .idle; return }
        let relevant = modifierFlags.intersection(Self.relevantModifiers)
        if relevant == [.command] {
            switch doubleTapState {
            case .idle:
                doubleTapState = .firstDown(at:timestamp)
            case .firstUp(let upTime):
                let gap = timestamp - upTime
                if gap >= 0, gap <= Self.maxDoubleTapGap {
                    doubleTapState = .secondDown(at:timestamp)
                } else {
                    doubleTapState = .firstDown(at:timestamp)
                }
            case .firstDown, .secondDown:
                doubleTapState = .idle
            }
        } else if relevant.isEmpty {
            switch doubleTapState {
            case .firstDown(let downTime):
                let hold = timestamp - downTime
                if hold >= 0, hold <= Self.maxTapHold {
                    doubleTapState = .firstUp(at:timestamp)
                } else {
                    doubleTapState = .idle
                }
            case .secondDown(let downTime):
                let hold = timestamp - downTime
                doubleTapState = .idle
                if hold >= 0, hold <= Self.maxTapHold {
                    trigger?()
                }
            case .idle, .firstUp:
                doubleTapState = .idle
            }
        } else {
            doubleTapState = .idle
        }
    }
    func stop() {
        paused = false
        recording = false
        unregister()
        status = lease.release() ? "Off" : "Launchpad shortcut needs restoration."
    }
    private func unregister() {
        unregisterHotKey?(); unregisterHotKey = nil
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }; globalMonitor = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }; localMonitor = nil
        shortcut = nil; activeMode = .custom; awaitingPermission = false; registered = false; pressed = false; doubleTapState = .idle
    }
    func pause() {
        if paused { return }
        recording = false
        unregister()
        if !lease.pending || lease.owned(by:getpid()) {
            paused = true; status = "Paused"
        } else {
            paused = false; status = "Launchpad shortcut needs restoration."
        }
        changed?()
    }
    func pauseForRecording() { paused = false; recording = true; unregister(); status = "Recording shortcut…"; changed?() }
}
