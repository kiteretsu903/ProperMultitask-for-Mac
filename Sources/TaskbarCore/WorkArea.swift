import Foundation
import CoreGraphics

/// All coordinates are global, top-left, in points (like Accessibility frames).
public enum WorkArea {
    public static func available(display: CGRect, systemVisible: CGRect, barHeight: CGFloat) -> CGRect {
        let visible = display.intersection(systemVisible)
        guard valid(visible), barHeight.isFinite, barHeight >= 0 else { return .null }
        return CGRect(x: visible.minX, y: visible.minY, width: visible.width,
                      height: max(0, min(visible.maxY, display.maxY - barHeight) - visible.minY))
    }

    /// Clip a detected tile at the reserved edge, keeping its top/left/width.
    /// Do not push a bottom tile over its neighbor above it.
    public static func correction(frame: CGRect, display: CGRect, available: CGRect) -> CGRect? {
        guard valid(frame), valid(display), valid(available), available.height >= 100,
              frame.minX >= display.minX - 2, frame.maxX <= display.maxX + 2,
              frame.minY >= available.minY - 2, frame.maxY <= display.maxY + 2,
              frame.maxY > available.maxY + 1 else { return nil }
        var result = frame
        result.size.height = min(frame.height, available.maxY-frame.minY)
        return result.height >= 100 ? result : nil
    }

    private static func valid(_ rect: CGRect) -> Bool {
        [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite)
            && rect.width > 0 && rect.height > 0 && !rect.isNull
    }
}

/// A refusing or continuously re-maximizing window is paused until the feature
/// is explicitly restarted. No endless retries against another window manager.
public struct WorkAreaAttempts {
    private var recent: [WindowIdentity: [TimeInterval]] = [:]
    public private(set) var paused: Set<WindowIdentity> = []
    public init() {}
    public mutating func begin(_ id: WindowIdentity, now: TimeInterval) -> Bool {
        guard !paused.contains(id) else { return false }
        let times = (recent[id] ?? []).filter { now - $0 < 3 }
        guard times.count < 2 else { paused.insert(id); return false }
        recent[id] = times + [now]
        return true
    }
    public mutating func rejected(_ id: WindowIdentity) { paused.insert(id) }
    public mutating func abandoned(_ id: WindowIdentity) {
        if recent[id]?.isEmpty == false { recent[id]?.removeLast() }
    }
    public mutating func retain(_ ids: Set<WindowIdentity>) {
        recent = recent.filter { ids.contains($0.key) }
        paused.formIntersection(ids)
    }
}

/// AX does not identify the command that caused a frame change. Recognize common
/// fill/zoom and grid-tile outcomes conservatively; a position-only move is never a trigger.
public enum WorkAreaAction {
    public static func resemblesTile(_ frame: CGRect, visible: CGRect) -> Bool {
        guard frame.width >= 100, frame.height >= 100, visible.width > 0, visible.height > 0,
              !frame.isNull, !visible.isNull,
              frame.minX >= visible.minX-2, frame.maxX <= visible.maxX+2,
              frame.minY >= visible.minY-2, frame.maxY <= visible.maxY+2 else { return false }
        // Allow native tiling's small outer margins. Only bottom-reaching outcomes
        // can need correction. Full-height zoom may use an app-specific width.
        let edge: CGFloat = 24
        guard abs(frame.maxY-visible.maxY) <= edge else { return false }
        if abs(frame.minY-visible.minY) <= edge { return true }
        // Bottom halves, thirds and quarters, including tilers with uniform gaps.
        for margin: CGFloat in [0,4,8,12,16,20,24] {
            let area = visible.insetBy(dx: margin,dy: margin)
            guard abs(frame.maxY-area.maxY) <= 2 else { continue }
            for rows in 2...4 {
                let height = (area.height-CGFloat(rows-1)*margin)/CGFloat(rows)
                for rowSpan in 1..<rows {
                    let targetHeight = height*CGFloat(rowSpan)+margin*CGFloat(rowSpan-1)
                    guard abs(frame.height-targetHeight) <= 2 else { continue }
                    if abs(frame.minX-area.minX) <= 2 && abs(frame.width-area.width) <= 2 { return true }
                    for columns in 2...4 {
                        let width = (area.width-CGFloat(columns-1)*margin)/CGFloat(columns)
                        for span in 1...columns {
                            let targetWidth = width*CGFloat(span)+margin*CGFloat(span-1)
                            guard abs(frame.width-targetWidth) <= 2 else { continue }
                            for column in 0...(columns-span) {
                                if abs(frame.minX-(area.minX+CGFloat(column)*(width+margin))) <= 2 { return true }
                            }
                        }
                    }
                }
            }
        }
        return false
    }
}

public struct WorkAreaActions {
    private var frames: [WindowIdentity: CGRect] = [:]
    private var gestureStart: [WindowIdentity: CGRect] = [:]
    private var mouseDown = false
    private var candidates: [WindowIdentity: (frame: CGRect, expires: TimeInterval)] = [:]
    public init() {}
    /// Freeze pre-drag dimensions so intermediate drag frames cannot look like a new action.
    @discardableResult public mutating func pointerChanged(down: Bool) -> Bool {
        guard down != mouseDown else { return false }
        mouseDown = down
        if down { gestureStart = frames; candidates.removeAll() }
        return !down
    }
    public mutating func observe(_ id: WindowIdentity, frame: CGRect, visible: CGRect, now: TimeInterval) {
        let previous = mouseDown ? nil : (gestureStart.removeValue(forKey: id) ?? frames[id])
        frames[id] = frame
        guard !mouseDown, let previous else { candidates[id] = nil; return }
        let resized = abs(previous.width-frame.width) > 1 || abs(previous.height-frame.height) > 1
        if resized {
            candidates[id] = WorkAreaAction.resemblesTile(frame,visible: visible) ? (frame,now+1.5) : nil
        } else if !Geometry.approximatelyEqual(previous,frame,tolerance: 1) {
            candidates[id] = nil // User position changes take precedence over a pending correction.
        }
    }
    public func shouldCorrect(_ id: WindowIdentity, frame: CGRect, now: TimeInterval) -> Bool {
        guard !mouseDown, let candidate = candidates[id], now <= candidate.expires else { return false }
        return Geometry.approximatelyEqual(candidate.frame,frame,tolerance: 1)
    }
    public mutating func consume(_ id: WindowIdentity) { candidates[id] = nil }
    /// A cancelled AX request did not use the candidate. A later fresh scan can
    /// retry it while it remains eligible, without losing a newer resize action.
    public mutating func completeCorrection(_ id: WindowIdentity, expected: CGRect, result: Bool?) {
        guard result != nil, let candidate = candidates[id],
              Geometry.approximatelyEqual(candidate.frame,expected,tolerance: 1) else { return }
        consume(id)
    }
    public mutating func retain(_ ids: Set<WindowIdentity>) {
        frames = frames.filter { ids.contains($0.key) }
        gestureStart = gestureStart.filter { ids.contains($0.key) }
        candidates = candidates.filter { ids.contains($0.key) }
    }
}
