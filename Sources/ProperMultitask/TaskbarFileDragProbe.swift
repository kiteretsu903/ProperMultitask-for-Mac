import AppKit

/// Only actual file drags may query pasteboard providers, off the main thread.
/// Retry negative results because the first drag event can precede pasteboard setup.
@MainActor final class TaskbarFileDragProbe {
    private var revision = 0
    private var inFlight = false
    private var lastQuery: TimeInterval = -.infinity
    private(set) var containsFiles = false
    var changed: (() -> Void)?

    func observe(event: NSEvent.EventType?,pressed: Bool,internalDrag: Bool = false) {
        if !pressed || internalDrag || event == .leftMouseDown || event == .rightMouseDown {
            reset(); return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard event == .leftMouseDragged, !containsFiles, !inFlight,
              now - lastQuery >= 0.15 else { return }
        inFlight = true
        lastQuery = now
        let token = revision
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let value = TaskButton.containsFiles(NSPasteboard(name:.drag))
            Task { @MainActor in
                guard let self else { return }
                self.inFlight = false
                guard self.revision == token else { return }
                self.containsFiles = value
                if value { self.changed?() }
            }
        }
    }
    func reset() {
        revision &+= 1
        lastQuery = -.infinity
        containsFiles = false
    }
}
