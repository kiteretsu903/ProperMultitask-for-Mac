import AppKit
import Carbon.HIToolbox

enum SwitcherCommand: Equatable {
    case step(Int), group(Int), within(Int), arrow(dx: Int, dy: Int)
    case commit, cancel, close, quit, disabled
}

struct SwitcherKeys {
    var active = false
    private var consumed = Set<Int>()

    mutating func handle(_ type: CGEventType, event: CGEvent) -> (consume: Bool, command: SwitcherCommand?) {
        let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        if type == .keyUp { return (consumed.remove(key) != nil, nil) }
        if type == .flagsChanged {
            guard active, !flags.contains(.maskCommand) else { return (false,nil) }
            active = false
            return (false,.commit)
        }
        if !active && consumed.contains(key) && event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            return (true,nil)
        }
        let modifiers = flags.intersection([.maskCommand,.maskAlternate,.maskControl,.maskShift])
        let direction = flags.contains(.maskShift) ? -1 : 1
        let command: SwitcherCommand
        if key == kVK_Tab && modifiers.subtracting(.maskShift) == .maskCommand {
            active = true
            command = .step(direction)
        } else {
            guard active else { return (false,nil) }
            switch (key, modifiers) {
            case (kVK_Escape,_): command = .cancel
            case (kVK_LeftArrow,[.maskCommand,.maskAlternate]): command = .group(-1)
            case (kVK_RightArrow,[.maskCommand,.maskAlternate]): command = .group(1)
            case (kVK_LeftArrow,.maskCommand): command = .arrow(dx:-1,dy:0)
            case (kVK_RightArrow,.maskCommand): command = .arrow(dx:1,dy:0)
            case (kVK_UpArrow,.maskCommand): command = .arrow(dx:0,dy:-1)
            case (kVK_DownArrow,.maskCommand): command = .arrow(dx:0,dy:1)
            case (kVK_ANSI_Grave,.maskCommand), (kVK_ANSI_Grave,[.maskCommand,.maskShift]): command = .within(direction)
            default:
                active = false
                guard modifiers == .maskCommand else { return (false,.cancel) }
                var character: UniChar = 0, count = 0
                event.keyboardGetUnicodeString(maxStringLength:1,actualStringLength:&count,unicodeString:&character)
                switch UnicodeScalar(character)?.properties.lowercaseMapping {
                case "w": command = .close
                case "q": command = .quit
                default: return (false,.cancel)
                }
            }
            if command == .cancel { active = false }
        }
        consumed.insert(key)
        return (true,command)
    }
}

// The keyboard filter must not wait for AppKit, AX, or thumbnail captures.
final class SwitcherInput {
    private let lock = NSLock()
    private var keys = SwitcherKeys()
    private var tap: CFMachPort?
    private let deliver: @MainActor (SwitcherCommand) -> Void

    init(deliver: @escaping @MainActor (SwitcherCommand) -> Void) {
        self.deliver = deliver
    }

    func start() -> Bool {
        let mask = [CGEventType.keyDown,.keyUp,.flagsChanged].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap:.cgSessionEventTap,place:.headInsertEventTap,options:.defaultTap,
            eventsOfInterest:mask,callback:{ _, type, event, context in
                let input = Unmanaged<SwitcherInput>.fromOpaque(context!).takeUnretainedValue()
                return input.receive(type,event) ? nil : Unmanaged.passUnretained(event)
            },userInfo:Unmanaged.passUnretained(self).toOpaque()) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(nil,port,0) else {
            CFMachPortInvalidate(port)
            return false
        }
        tap = port
        let thread = Thread { [self] in
            withExtendedLifetime(self) {
                CFRunLoopAddSource(CFRunLoopGetCurrent(),source,.commonModes)
                CFRunLoopRun()
            }
        }
        thread.name = "app.mactaskbar.switcher"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    func stop() {
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
    }

    func cancelSelection() { lock.withLock { keys.active = false } }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.withLock { keys = SwitcherKeys() }
            DispatchQueue.main.async { [self] in
                guard let tap else { return }
                if type == .tapDisabledByTimeout { CGEvent.tapEnable(tap:tap,enable:true) }
                deliver(CGEvent.tapIsEnabled(tap:tap) ? .cancel : .disabled)
            }
            return false
        }
        let result = lock.withLock { keys.handle(type,event:event) }
        if let command = result.command {
            DispatchQueue.main.async { [self] in
                if tap != nil { deliver(command) }
            }
        }
        return result.consume
    }
}
