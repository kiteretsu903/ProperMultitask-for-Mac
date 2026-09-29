import AppKit

/// Only actual file drags may query pasteboard providers, off the main thread.
/// Retry negative results because the first drag event can precede pasteboard setup.
@MainActor final class TaskbarFileDragProbe {
    typealias Query = (@escaping @Sendable (Bool) -> Void) -> Void
    private let query: Query
    private let now: () -> TimeInterval
    private var revision = 0
    private var inFlight = false
    private var lastQuery: TimeInterval = -.infinity
    private(set) var containsFiles = false
    var changed: (() -> Void)?

    init(query: Query? = nil, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
        self.query = query ?? { completion in
            DispatchQueue.global(qos:.utility).async {
                completion(TaskButton.containsFiles(NSPasteboard(name:.drag)))
            }
        }
    }
    func observe(event: NSEvent.EventType?,pressed: Bool,internalDrag: Bool = false) {
        if !pressed || internalDrag || event == .leftMouseDown || event == .rightMouseDown {
            reset(); return
        }
        guard event == .leftMouseDragged, !containsFiles, !inFlight,
              now()-lastQuery >= 0.15 else { return }
        inFlight = true
        lastQuery = now()
        let token = revision
        query { [weak self] value in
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
        // Keep the outstanding read bounded even across separate gestures.
    }
}
