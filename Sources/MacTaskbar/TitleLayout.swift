import AppKit
import TaskbarCore

/// Width stability belongs to one desktop panel and its current layout constraints.
@MainActor final class TitleLayoutState {
    struct Context: Equatable {
        let space: UInt64?
        let items: [LayoutItem]
        let parked: Set<String>
        let appNames: [String]
        let style: TaskbarStyle
        let panelWidth: CGFloat
        let maximumWidth: CGFloat
        let alignment: TaskbarAlignment
        let groupByApp: Bool
        let mergeMode: AppMergeMode
        let showAppNames: Bool
    }
    private var context: Context?
    private var widths = TitleWidthStabilizer()
    private var work: DispatchWorkItem?
    private var generation = 0
    func update(_ samples: [String:TitleWidthStabilizer.Sample], context next: Context,
                immediate: Bool, onReady: @escaping () -> Void) -> TitleWidthStabilizer.Resolution {
        let now = ProcessInfo.processInfo.systemUptime
        let result = widths.resolve(samples,at: now,immediate: immediate || context != next)
        context = next
        cancel()
        if let deadline = result.nextDeadline {
            let epoch = generation
            let item = DispatchWorkItem { [weak self] in
                guard let self, self.generation == epoch else { return }
                self.work = nil; onReady()
            }
            work = item
            DispatchQueue.main.asyncAfter(deadline: .now()+max(0.001,deadline-now),execute: item)
        }
        return result
    }
    func cancel() { generation += 1; work?.cancel(); work = nil }
}
