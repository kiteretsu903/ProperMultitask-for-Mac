import Foundation
import TaskbarCore

/// Main-thread deadlines do not wait behind synchronous AX work. Logical
/// completion and physical completion are distinct: a timed-out SDK call keeps
/// its slot until it actually returns, and waiting jobs cannot grow unbounded.
@MainActor final class ContentCaptureBroker {
    private struct Job {
        var id: WindowIdentity
        var completion: (WindowContentEvidence) -> Void
        var delivered = false
    }
    private var jobs: [UUID:Job] = [:]
    private var waiting: [UUID] = []
    private var tasks: [UUID:Task<Void,Never>] = [:]
    private let capture: @MainActor (WindowIdentity) async -> WindowContentEvidence
    private let maximumWaiting: Int
    var activeCount: Int { tasks.count }
    var waitingCount: Int { waiting.count }
    init(maximumWaiting: Int = 32, capture: @escaping @MainActor (WindowIdentity) async -> WindowContentEvidence = WindowContentCapture.capture) {
        self.maximumWaiting = maximumWaiting; self.capture = capture
    }
    func enqueue(_ id: WindowIdentity, token: UUID, completion: @escaping (WindowContentEvidence) -> Void) {
        guard jobs[token] == nil else { return }
        guard waiting.count < maximumWaiting else {
            RefreshDiagnostics.shared.record("content.queue-limit")
            completion(.unavailable); return
        }
        jobs[token] = Job(id: id,completion: completion); waiting.append(token)
        DispatchQueue.main.asyncAfter(deadline: .now()+2) { [weak self] in self?.expire(token) }
        drain()
    }
    func expire(_ token: UUID) {
        guard var job = jobs[token], !job.delivered else { return }
        job.delivered = true
        RefreshDiagnostics.shared.record("content.logical-timeout",fields: ["pid":job.id.pid,"window":job.id.windowID,
            "request":token.uuidString,"physicallyRunning":tasks[token] != nil])
        if tasks[token] == nil { jobs[token] = nil; waiting.removeAll { $0 == token } }
        else { jobs[token] = job; tasks[token]?.cancel() }
        job.completion(.unavailable)
    }
    func retain(_ ids: Set<WindowIdentity>) {
        for (token,job) in jobs where !ids.contains(job.id) {
            waiting.removeAll { $0 == token }
            if tasks[token] != nil { jobs[token]?.delivered = true; tasks[token]?.cancel() }
            else { jobs[token] = nil }
        }
    }
    private func drain() {
        while tasks.count < 2 && !waiting.isEmpty {
            let token = waiting.removeFirst()
            guard let job = jobs[token] else { continue }
            let started = ProcessInfo.processInfo.systemUptime
            tasks[token] = Task { [weak self] in
                guard let self else { return }
                RefreshDiagnostics.shared.record("content.started",fields: ["pid":job.id.pid,"window":job.id.windowID,
                    "request":token.uuidString,"active":self.tasks.count])
                let evidence = await self.capture(job.id)
                self.tasks[token] = nil
                let completed = self.jobs.removeValue(forKey: token)
                RefreshDiagnostics.shared.record("content.finished",fields: ["pid":job.id.pid,"window":job.id.windowID,
                    "request":token.uuidString,"evidence":String(describing: evidence),"active":self.tasks.count],
                    elapsed: ProcessInfo.processInfo.systemUptime-started)
                if completed?.delivered == false { completed?.completion(evidence) }
                self.drain()
            }
        }
    }
}

final class LockedContentAdmission: @unchecked Sendable {
    private let lock = NSLock()
    private var state = ContentWindowAdmission()
    private func access<T>(_ body: (inout ContentWindowAdmission) -> T) -> T {
        lock.lock(); defer { lock.unlock() }; return body(&state)
    }
    func needsInspection(_ id: WindowIdentity) -> Bool { access { $0.needsInspection(id) } }
    func includes(_ id: WindowIdentity, suspect: Bool, onScreen: Bool?, hidden: Bool, minimized: Bool, now: Double) -> (include: Bool,request: UUID?) {
        access { $0.includes(id,suspect: suspect,onScreen: onScreen,hidden: hidden,minimized: minimized,now: now) }
    }
    func complete(_ id: WindowIdentity, token: UUID, evidence: WindowContentEvidence, now: Double) -> Bool {
        access { $0.complete(id,token: token,evidence: evidence,now: now) }
    }
    func isCurrent(_ id: WindowIdentity, token: UUID) -> Bool { access { $0.isCurrent(id,token: token) } }
    func retryAt(_ id: WindowIdentity) -> Double? { access { $0.retryAt(id) } }
    func invalidate(_ id: WindowIdentity) { access { $0.invalidate(id) } }
    func allow(_ id: WindowIdentity) { access { $0.allow(id) } }
    func retain(_ ids: Set<WindowIdentity>) { access { $0.retain(ids) } }
}
