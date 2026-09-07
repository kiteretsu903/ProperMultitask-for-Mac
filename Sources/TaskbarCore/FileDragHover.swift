/// One activation per continuous hover; leaving or ending the drag rearms it.
public struct FileDragHover {
    public static let delay: Double = 0.65
    private var enteredAt: Double?
    private var activated = false

    public init() {}
    public mutating func enter(at time: Double) {
        enteredAt = time
        activated = false
    }
    public mutating func update(at time: Double) -> Bool {
        guard let enteredAt, !activated, time - enteredAt >= Self.delay else { return false }
        activated = true
        return true
    }
    public mutating func cancel() {
        enteredAt = nil
        activated = false
    }
}
