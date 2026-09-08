import Foundation

public struct ShelfConfiguration: Equatable, Sendable {
    public var columns: Int
    public var rows: Int
    public var width: Double
    public var height: Double
    // Read existing rectangular preferences without rewriting them on launch.
    public var side: Double { min(width,height) }
    public init(columns: Int = 8, rows: Int = 5, width: Double = 1000, height: Double = 720) {
        self.columns = min(12,max(6,columns)); self.rows = min(7,max(4,rows))
        self.width = width.isFinite ? min(1440,max(760,width)) : 1000
        self.height = height.isFinite ? min(1000,max(570,height)) : 720
    }
}

/// Analytic critically damped motion: preserves velocity when the target changes.
public struct ShelfPageMotion: Sendable {
    public var position: Double
    public var velocity: Double
    public var target: Double
    public init(position: Double, velocity: Double = 0, target: Double) {
        self.position = position; self.velocity = velocity; self.target = target
    }
    public mutating func advance(seconds: Double) {
        let time = min(0.05,max(0,seconds)), omega = 20.0
        let displacement = position-target, coefficient = velocity+omega*displacement
        let decay = exp(-omega*time)
        position = target+(displacement+coefficient*time)*decay
        velocity = (velocity-omega*coefficient*time)*decay
    }
    public var settled: Bool { abs(position-target) < 0.0005 && abs(velocity) < 0.01 }
}
