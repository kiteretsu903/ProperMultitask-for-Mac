import AppKit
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
    private var hotkey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let lease: ShelfSystemHotKeyLease
    private let allowSystemOverride: Bool
    private(set) var shortcut: ShelfShortcut?
    private(set) var status = "Off"
    private(set) var registered = false
    private var pressed = false
    private var recording = false
    var restorationRequired: Bool { lease.pending && !registered && !recording }
    var trigger: (() -> Void)?
    var changed: (() -> Void)?
    init(directory: URL, allowSystemOverride: Bool, control: any ShelfSystemHotKeyControlling = ShelfSystemHotKey.shared) {
        lease = .init(directory:directory,control:control); self.allowSystemOverride = allowSystemOverride
        if !lease.release() { status = "Restore the original Launchpad shortcut before enabling." }
    }
    func configure(enabled: Bool, shortcut value: ShelfShortcut?) {
        if enabled, registered, shortcut == value { return }
        stop()
        guard enabled else { changed?(); return }
        guard !lease.pending else { changed?(); return }
        guard let value, value.valid else { status = "Choose a valid shortcut."; changed?(); return }
        do { try lease.acquire(value,allowed:allowSystemOverride) }
        catch { status = error.localizedDescription; changed?(); return }
        let types = [EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyReleased))]
        let context = Unmanaged.passUnretained(self).toOpaque()
        var result = InstallEventHandler(GetApplicationEventTarget(),shelfHotKeyHandler,types.count,types,context,&handler)
        if result == noErr {
            result = RegisterEventHotKey(value.keyCode,value.carbonModifiers,.init(signature:shelfHotKeySignature,id:1),GetApplicationEventTarget(),UInt32(kEventHotKeyExclusive),&hotkey)
        }
        guard result == noErr else {
            stop(); status = "Shortcut unavailable (\(result)). Choose another combination or change the conflicting shortcut."
            changed?(); return
        }
        shortcut = value; registered = true; status = "Ready — \(value.title)"; changed?()
    }
    func receive(kind: UInt32) {
        guard registered else { return }
        if kind == UInt32(kEventHotKeyReleased) { pressed = false }
        else if kind == UInt32(kEventHotKeyPressed), !pressed { pressed = true; trigger?() }
    }
    func stop() {
        recording = false
        unregister()
        status = lease.release() ? "Off" : "The original Launchpad shortcut still needs restoration."
    }
    private func unregister() {
        if let hotkey { UnregisterEventHotKey(hotkey) }; hotkey = nil
        if let handler { RemoveEventHandler(handler) }; handler = nil
        shortcut = nil; registered = false; pressed = false
    }
    func pause() { stop(); if !lease.pending { status = "Paused" }; changed?() }
    func pauseForRecording() { recording = true; unregister(); status = "Recording shortcut…"; changed?() }
    deinit {
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let handler { RemoveEventHandler(handler) }
        _ = lease.release()
    }
}
